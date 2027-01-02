import EventKit
import MeekerCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Daily plan

private enum DayPage: Hashable {
    case brief, schedule, reminders, completed, focus
}

private enum ReminderScope: Hashable {
    case today, open, overdue, priority, list(String)

    var identifier: String {
        switch self {
        case .today: "today"
        case .open: "open"
        case .overdue: "overdue"
        case .priority: "priority"
        case .list(let id): id
        }
    }

    func title(in lists: [AppleReminderList]) -> String {
        switch self {
        case .today: "Today"
        case .open: "All open"
        case .priority: "Urgent & high"
        case .overdue: "Overdue"
        case .list(let id): lists.first { $0.id == id }?.title ?? "Apple Reminders"
        }
    }

    var icon: String {
        switch self {
        case .today: "calendar"
        case .open: "tray"
        case .overdue: "clock"
        case .priority: "flag"
        case .list: "list.bullet.circle.fill"
        }
    }

    func color(in lists: [AppleReminderList]) -> Color {
        switch self {
        case .today: MeekerTheme.amber
        case .open: MeekerTheme.cobalt
        case .overdue: .red
        case .priority: MeekerTheme.coral
        case .list(let id): lists.first { $0.id == id }?.colorHex.map(Color.init(meekerHex:)) ?? .secondary
        }
    }

    func includes(_ item: PlanReminder, today: String) -> Bool {
        switch self {
        case .today: item.isDue(on: today, includingOverdue: true)
        case .open: true
        case .priority: item.priority >= .high
        case .overdue: item.isOverdue(on: today)
        case .list(let id): item.listID == id
        }
    }
}

private struct ReminderLabel: View {
    let row: PlanReminder
    let today: Date
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Text(row.title).font(.body.weight(.medium))
                if row.pinned { Image(systemName: "pin.fill").font(.caption).foregroundStyle(MeekerTheme.amber).accessibilityLabel("Pinned") }
                if row.priority >= .high { Image(systemName: "exclamationmark.2").font(.caption.bold()).foregroundStyle(.red).accessibilityLabel("High priority") }
            }
            if !compact && !row.notes.isEmpty { Text(row.notes).font(.subheadline).lineLimit(2).foregroundStyle(.secondary) }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let date = row.date {
                    Text(deadline(date)).foregroundStyle(date < today ? Color.red : .secondary)
                    Text("·")
                }
                Text(row.listName)
            }.font(.footnote).foregroundStyle(.secondary)
            if !compact && !row.tags.isEmpty {
                Text(row.tags.map { "#\($0)" }.joined(separator: " ")).font(.caption).foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.leading)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    private func deadline(_ date: Date) -> String {
        let day: String
        if Calendar.current.isDate(date, inSameDayAs: today) { day = "Today" }
        else if Calendar.current.isDateInTomorrow(date) { day = "Tomorrow" }
        else { day = date.formatted(.dateTime.month().day()) }
        return row.timed ? day + ", " + date.formatted(date: .omitted, time: .shortened) : day
    }
}


private struct NewPlanItem: Identifiable {
    let id = UUID()
    var kind: ActionItemKind = .task
    var date: Date = .now
    var listID: String?
}

struct TodayInboxView: View {
    @Bindable var model: MeekerAppModel
    @Environment(\.scenePhase) private var phase
    @State private var path: [DayPage] = []
    @State private var today = Calendar.current.startOfDay(for: Date())
    @State private var scheduleDay = Calendar.current.startOfDay(for: Date())
    @State private var showAllDates = false
    @State private var reminderSearch = ""
    @State private var scheduleSearch = ""
    @State private var completedSearch = ""
    @State private var selectedScope: ReminderScope?
    @State private var taskSort: TaskSortOrder = .smart
    @State private var tag: String?
    @State private var selectedEvent: CalendarAgendaEvent?
    @State private var calendarRevision = 0
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var quickAdd: NewPlanItem?
    @State private var savedPlan: ActionItem?
    private struct EditRequest: Identifiable {
        let item: ActionItem
        var calendarFileItem: ActionItem?
        var id: String { item.id }
    }

    @State private var editing: EditRequest?
    @State private var editingApple: AppleReminderItem?
    @State private var afterEdit: (() -> Void)?
    @State private var conversion: ActionItem?
    @State private var deleting: ActionItem?
    @State private var deletingApple: AppleReminderItem?
    @State private var deleteAfterAppleEdit: AppleReminderItem?
    @State private var snoozing: [ActionItem] = []
    @State private var showArchive = false
    @State private var replacingFocus: ActionItem?
    @State private var sharedFile: IdentifiableURL?
    @State private var refreshingBrief = false

    private var reminders: [ActionItem] {
        model.actionItems.filter { $0.kind == .task && $0.status == .created }
    }

    private var completedCount: Int {
        model.actionItems.count { $0.kind == .task && $0.status == .completed }
    }

    private var completed: [ActionItem] {
        model.actionItems.filter { $0.kind == .task && $0.status == .completed }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    private var tomorrow: Date {
        Calendar.current.date(byAdding: .day, value: 1, to: today) ?? today
    }

    private var remindersConnected: Bool {
        model.preferences.syncAppleReminders && model.appleRemindersAuthorized
    }

    private var planReminders: [PlanReminder] {
        PlanReminder.open(actions: model.actionItems, apple: remindersConnected ? model.appleReminders : [])
    }

    private var dayPlanReminders: [PlanReminder] {
        let rows = model.preferences.showAppleRemindersInToday ? planReminders : PlanReminder.open(actions: model.actionItems, apple: [])
        return PlanReminder.sorted(rows, by: .dueDate)
    }

    private var reminderScope: ReminderScope {
        if let selectedScope {
            if case .list(let id) = selectedScope,
               !remindersConnected || !model.appleReminderLists.contains(where: { $0.id == id }) { return .today }
            return selectedScope
        }
        let value = model.defaultReminderScope
        return remindersConnected && value != ReminderDay.todayScope ? .list(value) : .today
    }

    private var openReminders: [ActionItem] {
        ActionSyncMerger.sortTasks(reminders, by: .smart)
    }

    // The stored brief may predate a change of approval state, including a pending
    // suggestion. Only use its suggestions when they refer to confirmed work.
    private func briefing(for plan: DaySchedule, due: [PlanReminder], sortedOpenReminders: [ActionItem]) -> DailyBriefing {
        let todaysEvents = plan.events.map(\.item)
        let confirmed = todaysEvents + sortedOpenReminders
        let titles = Set(confirmed.map(\.title))
        var result = model.dailyBriefing ?? DailyBriefing()
        result.pendingApprovalsCount = 0
        result.priorityTasks = Array(sortedOpenReminders.prefix(5))
        result.upcomingEvents = todaysEvents
        result.conflicts = result.conflicts.filter { titles.contains($0.proposedTitle) }
        let remaining = plan.events.filter { ($0.end ?? .distantPast) > .now }
        let connected = model.preferences.syncAppleCalendar && EventKitBridge.hasCalendarAuthorization
        result.headline = remaining.isEmpty ? (connected ? "No more events today" : "No more Meeker events today") :
            "\(remaining.count) event\(remaining.count == 1 ? "" : "s") left today"
        let suggestions = result.focusBullets.filter { text in
            titles.contains { !$0.isEmpty && text.localizedCaseInsensitiveContains($0) }
                && !text.localizedCaseInsensitiveContains("approv")
                && !text.localizedCaseInsensitiveContains("research")
        }
        let nextEvents = remaining.prefix(2).map { event in
            let time = event.isAllDay ? "All day" : event.start?.formatted(date: .omitted, time: .shortened)
            return [event.item.title, time].compactMap { $0 }.joined(separator: ", ")
        }
        let nextTasks = due.prefix(2).map(\.title)
        let highlights = nextEvents + nextTasks
        result.focusBullets = highlights + suggestions.filter { !highlights.contains($0) }.prefix(max(0, 4 - highlights.count))
        return result
    }

    var body: some View {
        let todayPlan = dayPlanReminders
        let doneCount = completedCount
        NavigationStack(path: $path) {
            DuoSplitContainer(primaryRatio: 0.50, minSplitWidth: 720) {
                homeColumn { todaySchedule(detailed: false, dayPlan: todayPlan) }
            } secondary: {
                homeColumn { todayReminders(dayPlan: todayPlan) }
            } compact: {
                homeColumn { todaySchedule(detailed: false, dayPlan: todayPlan); Divider(); todayReminders(dayPlan: todayPlan) }
            }
            .background(MeekerTheme.groupedBackground)
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: DayPage.self) { page in
                destination(page)
                    .background(MeekerTheme.groupedBackground)
                    .toolbar(.visible, for: .navigationBar)
                    .navigationBarTitleDisplayMode(.inline)
            }
        }
        .sheet(item: $quickAdd, onDismiss: finishPlanChange) { request in
            PlanComposer(model: model, request: request) { savedPlan = $0 }
        }
        .sheet(item: $editing, onDismiss: {
            let followUp = afterEdit
            afterEdit = nil
            followUp?()
        }) { request in
            let item = request.item
            EditActionSheet(item: item, onSave: { edited in
                model.saveEditedAction(edited)
                savedPlan = edited
                afterEdit = finishPlanChange
            }, onDelete: {
                afterEdit = { deleting = item }
            }, extraActions: AnyView(itemActions(item, calendarFileItem: request.calendarFileItem, inEditor: true)))
        }
        .sheet(item: $conversion, onDismiss: finishPlanChange) { item in
            ConversionSheet(item: item) { start, end in
                savedPlan = newProposal(from: item) {
                    model.convertActionKind(item, startingAt: start, endingAt: end)
                }
            }
        }
        .sheet(item: $editingApple, onDismiss: {
            deletingApple = deleteAfterAppleEdit
            deleteAfterAppleEdit = nil
        }) { reminder in
            EditAppleReminderSheet(reminder: reminder, lists: model.appleReminderLists) { title, notes, due, time, priority, list in
                try await model.updateAppleReminder(reminder, title: title, notes: notes, dueDate: due,
                                                    dueTime: .some(time), priority: priority, listId: list)
            } onDelete: {
                deleteAfterAppleEdit = reminder
            }
        }
        .sheet(item: $selectedEvent) { CalendarEventDetails(event: $0) }
        .sheet(item: $sharedFile) { PDFActivityShareSheet(url: $0.url) }
        .sheet(item: $model.activeStudyDeckPresentation) { presentation in
            StudyDeckPlayerSheet(
                reportId: presentation.reportId,
                variantId: presentation.variantId,
                initialTitle: presentation.title
            )
            .environment(model)
            .macSpaciousSheetSizing()
        }
        .confirmationDialog("Delete \(deleting?.title ?? "item")?", isPresented: isShowing($deleting), titleVisibility: .visible, presenting: deleting) { item in
            Button("Delete", role: .destructive) { model.dismissAction(item) }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            if item.appleEventId != nil {
                Text("This also removes “\(item.title)” from \(item.kind == .task ? "Apple Reminders" : "Apple Calendar").")
            }
        }
        .confirmationDialog("Delete “\(deletingApple?.title ?? "")” from Apple Reminders?", isPresented: isShowing($deletingApple), titleVisibility: .visible, presenting: deletingApple) { reminder in
            Button("Delete reminder", role: .destructive) { Task { await model.deleteAppleReminder(reminder) } }
        }
        .confirmationDialog("Archive \(doneCount) completed reminder\(doneCount == 1 ? "" : "s")?", isPresented: $showArchive, titleVisibility: .visible) {
            Button("Archive", role: .destructive) { _ = model.archiveCompletedTasks() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your calendar, projects and conversations will stay as they are.")
        }
        .confirmationDialog("Snooze \(snoozing.count) reminder\(snoozing.count == 1 ? "" : "s")?", isPresented: Binding(
            get: { !snoozing.isEmpty }, set: { if !$0 { snoozing = [] } }
        ), titleVisibility: .visible, presenting: snoozing) { selected in
            Button("By one day") { snoozeSelected(selected, days: 1) }
            Button("By 3 days") { snoozeSelected(selected, days: 3) }
            Button("Next Monday") { snoozeSelected(selected, days: nil) }
        } message: { selected in
            Text(selected.map(\.title).joined(separator: ", "))
        }
        .confirmationDialog("End the current focus session?", isPresented: isShowing($replacingFocus), titleVisibility: .visible, presenting: replacingFocus) { item in
            Button("Start a new session") { beginFocus(item) }
        }
        .onChange(of: model.requestedTodayBucket, initial: true) { _, value in
            guard let value else { return }
            model.requestedTodayBucket = nil
            navigate(value)
        }
        .onChange(of: phase) { _, newPhase in
            if newPhase == .active {
                refreshDate()
                Task { await model.refreshAppleReminders(promptIfNeeded: false) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in refreshDate() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in refreshDate() }
        .task {
            await model.refreshAppleReminders(promptIfNeeded: false)
            await model.refreshDueStudyDecksSummary()
        }
    }

    // A second conflict check runs at approval, after the server create request.
    // Use the actual saved item and finish dismissal before changing tabs.
    private func finishPlanChange() {
        guard let savedPlan else { return }
        self.savedPlan = nil
        let item = model.actionItems.first(where: { $0.id == savedPlan.id }) ?? savedPlan
        if item.status == .pending || item.status == .failed {
            model.reviewInCapture(item)
        } else if item.status == .scheduled, path.last == .schedule, !showAllDates,
                  let start = item.start.flatMap(DateFormatting.parseISO) {
            scheduleDay = Calendar.current.startOfDay(for: start)
        }
    }

    private func refreshDate() {
        let current = Calendar.current.startOfDay(for: Date())
        if Calendar.current.isDate(scheduleDay, inSameDayAs: today) { scheduleDay = current }
        today = current
        calendarRevision += 1
    }

    private func navigate(_ link: String) {
        if link.hasPrefix("apple-reminder:") {
            let id = String(link.dropFirst("apple-reminder:".count))
            path = [.reminders]
            resetFilters()
            if let found = model.appleReminders.first(where: { $0.id == id }) {
                editingApple = found
            } else {
                Task {
                    await model.refreshAppleReminders(promptIfNeeded: false, force: true)
                    if let found = model.appleReminders.first(where: { $0.id == id }) {
                        editingApple = found
                    }
                }
            }
            return
        }
        if link.hasPrefix("apple-event:") {
            let payload = String(link.dropFirst("apple-event:".count))
            let parts = payload.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            let eventId = String(parts.first ?? "")
            let targetDate: Date = parts.count > 1
                ? (TimeInterval(parts[1]).map { Date(timeIntervalSince1970: $0) } ?? today)
                : today
            let dayStart = Calendar.current.startOfDay(for: targetDate)
            scheduleDay = dayStart
            showAllDates = false
            scheduleSearch = ""
            path = [.schedule]
            if !eventId.isEmpty, model.preferences.syncAppleCalendar, EventKitBridge.hasCalendarAuthorization {
                let interval = Calendar.current.dateInterval(of: .day, for: dayStart)
                    ?? DateInterval(start: dayStart, duration: 86_400)
                Task {
                    let events = await EventKitBridge.shared.calendarEvents(in: interval)
                    let candidates = events.filter { $0.nativeEventIdentifier == eventId }
                    if let match = candidates.min(by: {
                        abs(($0.start ?? .distantPast).timeIntervalSince(targetDate))
                            < abs(($1.start ?? .distantPast).timeIntervalSince(targetDate))
                    }) {
                        selectedEvent = match
                    }
                }
            }
            return
        }
        if link.hasPrefix("item:") {
            let id = String(link.dropFirst(5))
            guard let item = model.actionItems.first(where: { $0.id == id && $0.status != .dismissed }) else {
                model.showToast("This item is no longer available.")
                return
            }
            guard item.status.isDone else { model.reviewInCapture(item); return }
            if item.kind == .calendarEvent {
                scheduleDay = Calendar.current.startOfDay(for: item.start.flatMap(DateFormatting.parseISO) ?? today)
                showAllDates = false
                scheduleSearch = ""
                path = [.schedule]
            } else {
                path = item.status == .completed ? [.reminders, .completed] : [.reminders]
                resetFilters()
            }
            editing = EditRequest(item: item)
            return
        }
        switch link {
        case "tasks", "reminders": resetFilters(); path = [.reminders]
        case "events", "schedule": scheduleDay = today; showAllDates = false; scheduleSearch = ""; path = [.schedule]
        case "done": path = [.reminders, .completed]
        case "brief", "briefing": path = [.brief]
        case "focus": path = model.activeFocusSession == nil ? [] : [.focus]
        default: path = []
        }
    }

    private func resetFilters() {
        reminderSearch = ""
        selectedScope = nil
        tag = nil
    }

    private func refresh() async {
        calendarRevision += 1
        await model.checkCloudHealthAndSync(forceIfInFlight: true)
        await model.refreshAppleReminders(promptIfNeeded: false, force: true)
    }

    private func homeColumn<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20, content: content)
                .padding(.horizontal, 18)
                // iPad's floating tab bar sits above the hidden navigation bar.
                .padding(.top, horizontalSizeClass == .regular ? 62 : 10)
                .padding(.bottom, 30)
        }
        .refreshable { await refresh() }
    }

    private func todaySchedule(detailed: Bool, dayPlan: [PlanReminder]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if !detailed { PlanHeading("Today", date: today) { quickAdd = NewPlanItem() } }
            ScheduleWindow(model: model, day: today, revision: calendarRevision) { rows, loading, notice in
                let plan = DaySchedule(day: today, events: rows)
                let key = DateFormatting.ymdString(today)
                let due = dayPlan.filter { $0.isDue(on: key, includingOverdue: true) }
                let sortedOpen = openReminders
                let brief = briefing(for: plan, due: due, sortedOpenReminders: sortedOpen)
                let local = plan.events.contains { $0.isNative || $0.calendarName != nil } || due.contains { $0.listID != nil }
                BriefPlayback(model: model, brief: brief, deviceOnly: local, open: detailed ? nil : { path.append(.brief) })
                    .disabled(loading)
                if detailed && !loading { briefHighlights(brief, firstOpenReminder: sortedOpen.first) }
                activeFocus
                Divider()
                sectionLink("Schedule", .schedule)
                notice
                DayTimeline(plan: plan)
                if loading { ProgressView("Loading calendar…") }
                else if plan.events.isEmpty { emptyAgenda(day: today) }
                else {
                    TimelineView(.everyMinute) { context in
                        if let next = plan.events.first(where: { event in
                            guard !event.isAllDay, let start = event.start else { return false }
                            return start > context.date && start.timeIntervalSince(context.date) <= 3600
                        }), let date = next.start {
                            Button { openEvent(next) } label: {
                                Label("\(next.item.title) starts in \(date, style: .relative)", systemImage: "clock")
                                    .font(.subheadline.weight(.medium)).monospacedDigit()
                                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                                    .padding(.horizontal, 14).background(MeekerTheme.sage.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                            }.buttonStyle(.plain)
                        }
                    }
                    ForEach(plan.events) { event in
                        eventRow(event, day: today, compact: true)
                        Divider()
                    }
                }
            }
        }
    }

    private func todayReminders(dayPlan: [PlanReminder]) -> some View {
        let key = DateFormatting.ymdString(today)
        let due = dayPlan.filter { $0.isDue(on: key, includingOverdue: true) }
        let tomorrowKey = DateFormatting.ymdString(tomorrow)
        let next = dayPlan.filter { $0.dueDay == tomorrowKey }
        return VStack(alignment: .leading, spacing: 8) {
            if let topNudge = model.studyReviewNudges.first {
                TodayStudySprintCard(model: model, nudge: topNudge)
                    .padding(.bottom, 6)
            }
            if model.dueStudyDecksSummary.totalDueCards > 0,
               !model.dueStudyDecksSummary.topDecks.isEmpty {
                TodayDueStudyDeckCard(summary: model.dueStudyDecksSummary) { deck in
                    MeekerHaptics.lightTap()
                    model.activeStudyDeckPresentation = StudyDeckPresentation(
                        reportId: deck.reportId,
                        variantId: deck.variantId,
                        title: deck.title
                    )
                }
                .padding(.bottom, 6)
            }
            sectionLink("Reminders", .reminders)
            dueRows(due, key: key)
            if !next.isEmpty {
                Text("Tomorrow").font(.headline).padding(.top, 12)
                reminderRows(Array(next.prefix(3)), compact: true)
            }
            if due.isEmpty && next.isEmpty { Text("Nothing due today.").foregroundStyle(.secondary) }
            remindersAccess
            if dayPlan.count > due.count {
                Button("See all reminders") { resetFilters(); selectedScope = .open; path.append(.reminders) }
                    .frame(minHeight: 44)
            }
            Button { quickAdd = NewPlanItem() } label: {
                Label("Add reminder", systemImage: "plus").frame(minHeight: 44)
            }
        }
    }

    private func dayReminders(_ day: Date) -> some View {
        let key = DateFormatting.ymdString(day)
        let current = Calendar.current.isDate(day, inSameDayAs: today)
        let due = dayPlanReminders.filter { $0.isDue(on: key, includingOverdue: current) }
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("Reminders").font(.title2.bold())
                Text("\(due.count)").foregroundStyle(.secondary).font(.title3)
                Spacer()
                Button { quickAdd = NewPlanItem(date: day) } label: {
                    Image(systemName: "plus").frame(width: 44, height: 44).contentShape(Rectangle())
                }.accessibilityLabel("Add reminder for this day")
            }
            if due.isEmpty { Text("No reminders due.").foregroundStyle(.secondary) }
            else { dueRows(due, key: key) }
            remindersAccess
        }
    }

    @ViewBuilder
    private func dueRows(_ rows: [PlanReminder], key: String) -> some View {
        let overdue = rows.filter { $0.isOverdue(on: key) }
        if !overdue.isEmpty {
            Text("Overdue").font(.subheadline.bold()).foregroundStyle(.red)
            reminderRows(overdue, compact: true)
            if rows.count > overdue.count { Text("Due today").font(.subheadline.bold()).padding(.top, 8) }
        }
        reminderRows(rows.filter { $0.dueDay == key }, compact: true)
    }


    private func sectionLink(_ title: String, _ destination: DayPage) -> some View {
        Button {
            if destination == .reminders { resetFilters() }
            if destination == .schedule { scheduleDay = today; showAllDates = false; scheduleSearch = "" }
            path.append(destination)
        } label: {
            HStack {
                Text(title).font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder
    private func destination(_ page: DayPage) -> some View {
        switch page {
        case .focus: FocusSessionView(model: model)
        case .brief: briefDetails
        case .schedule: schedule
        case .reminders: reminderList
        case .completed: completedList
        }
    }


    @ViewBuilder
    private func briefHighlights(_ brief: DailyBriefing, firstOpenReminder: ActionItem?) -> some View {
        Text(brief.headline).font(.title2.bold())
        ForEach(Array(brief.focusBullets.enumerated()), id: \.offset) { _, suggestion in
            Text(suggestion).frame(maxWidth: .infinity, alignment: .leading)
        }
        ForEach(brief.conflicts) { conflict in
            Label("\(conflict.proposedTitle) overlaps \(conflict.conflictingTitle).", systemImage: "calendar.badge.exclamationmark")
                .foregroundStyle(.orange)
        }
        if model.activeFocusSession == nil, let first = firstOpenReminder {
            Button { startFocus(first) } label: {
                Label("Focus on \(first.title) for 25 minutes", systemImage: "timer")
                    .frame(maxWidth: .infinity).padding(.vertical, 6)
            }.buttonStyle(.borderedProminent)
        }
    }

    private var briefDetails: some View {
        let todayPlan = dayPlanReminders
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text(today, format: .dateTime.weekday(.wide).month(.wide).day()).foregroundStyle(.secondary)
                todaySchedule(detailed: true, dayPlan: todayPlan)
                Divider()
                todayReminders(dayPlan: todayPlan)
            }.padding(18)
        }
        .navigationTitle("Morning brief")
        .toolbar {
            Button {
                refreshingBrief = true
                Task {
                    await model.refreshBriefing()
                    refreshingBrief = false
                }
            } label: {
                if refreshingBrief { ProgressView() }
                else { Label("Refresh brief", systemImage: "arrow.clockwise") }
            }.disabled(refreshingBrief)
        }
    }

    private var reminderDayOverview: some View {
        ScheduleWindow(model: model, day: today, revision: calendarRevision) { events, _, _ in
            Button {
                path = []
            } label: {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Label("Today’s schedule", systemImage: "calendar")
                            .font(.headline)
                        Spacer()
                        Image(systemName: "chevron.right").foregroundStyle(.secondary)
                    }
                    DayTimeline(plan: DaySchedule(day: today, events: events))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Show Today overview")
            .accessibilityIdentifier("reminders.todayOverview")
        }
    }

    private var reminderList: some View {
        let all = planReminders
        let scope = reminderScope
        let key = DateFormatting.ymdString(today)
        let visible = PlanReminder.sorted(all.filter {
            scope.includes($0, today: key) && $0.matches(reminderSearch, tag: tag)
        }, by: taskSort)
        let overdue = visible.filter { $0.isOverdue(on: key) }
        let overdueTasks = overdue.compactMap { row -> ActionItem? in
            if case .meeker(let item) = row.source { return item }
            return nil
        }
        let tags = ActionSyncMerger.extractActiveTags(from: reminders)
        return GeometryReader { geo in
            let wide = geo.size.width >= 760 && !typeSize.isAccessibilitySize
            let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 28)) : AnyLayout(VStackLayout(spacing: 12))
            ScrollView {
                layout {
                    if wide {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Lists").font(.title2.bold()).padding(.bottom, 8)
                            reminderChoices(all, wide: true, today: key)
                            Divider().padding(.vertical, 8)
                            completedLink
                            remindersAccess
                        }.frame(width: min(310, geo.size.width * 0.32), alignment: .leading)
                        Divider()
                    }
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            if wide {
                                Text(scope.title(in: model.appleReminderLists)).font(.title.bold())
                            } else {
                                Menu { reminderChoices(all, wide: false, today: key) } label: {
                                    HStack(spacing: 6) {
                                        Text(scope.title(in: model.appleReminderLists)).font(.title2.bold())
                                        Image(systemName: "chevron.down").font(.caption.bold())
                                    }.frame(minHeight: 44)
                                }.accessibilityIdentifier("reminders.scope")
                            }
                            Text("\(visible.count)").font(.title3).foregroundStyle(.secondary)
                            Spacer()
                            Menu {
                                Picker("Sort", selection: $taskSort) {
                                    ForEach(TaskSortOrder.allCases) { Label($0.rawValue, systemImage: $0.iconName).tag($0) }
                                }
                                if !tags.isEmpty || tag != nil {
                                    Menu("Tags", systemImage: "tag") {
                                        Button("All tags") { tag = nil }
                                        ForEach(tags) { info in
                                            Button("#\(info.tag) (\(info.count))") { tag = info.tag.lowercased() }
                                        }
                                    }
                                }
                            } label: {
                                Image(systemName: "arrow.up.arrow.down").frame(width: 44, height: 44).contentShape(Rectangle())
                            }.accessibilityLabel("Sort and filter reminders")
                        }
                        if scope == .today { reminderDayOverview }
                        SearchBox(query: $reminderSearch, hint: "Search reminders")
                        if let tag { Button("Clear #\(tag)", systemImage: "xmark.circle") { self.tag = nil } }
                        activeFocus
                        if visible.isEmpty {
                            if !reminderSearch.isEmpty || tag != nil {
                                Button("No matches. Clear filters") { resetFilters() }.padding(.vertical)
                            } else {
                                ContentUnavailableView(scope == .today ? "Nothing due today" : "No open reminders",
                                                       systemImage: "checkmark.circle")
                                if scope == .today && !all.isEmpty {
                                    Button("See all open reminders") { selectedScope = .open }.frame(maxWidth: .infinity)
                                }
                            }
                        } else {
                            if !overdue.isEmpty {
                                HStack {
                                    Text("\(overdue.count) overdue").font(.headline).foregroundStyle(.red)
                                    Spacer()
                                    if !overdueTasks.isEmpty {
                                        Button(overdueTasks.count == overdue.count ? "Snooze overdue" : "Snooze \(overdueTasks.count) in Meeker") {
                                            snoozing = overdueTasks
                                        }.font(.subheadline)
                                    }
                                }
                            }
                            if scope == .today {
                                reminderRows(overdue)
                                let due = visible.filter { !$0.isOverdue(on: key) }
                                if !overdue.isEmpty && !due.isEmpty { Text("Due today").font(.headline).padding(.top, 8) }
                                reminderRows(due)
                            } else {
                                reminderRows(visible)
                            }
                        }
                        if !wide {
                            remindersAccess
                            completedLink
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(wide ? 28 : 18).frame(maxWidth: 1160).frame(maxWidth: .infinity)
            }.refreshable { await refresh() }
        }
        .navigationTitle("Reminders")
        .toolbar {
            Button {
                if case .list(let id) = scope { quickAdd = NewPlanItem(listID: id) }
                else { quickAdd = NewPlanItem() }
            } label: { Label("Add reminder", systemImage: "plus") }
        }
    }

    private var completedLink: some View {
        Button { path.append(.completed) } label: {
            HStack {
                Label("Completed (\(completedCount))", systemImage: "checkmark.circle")
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }

    @ViewBuilder
    private var remindersAccess: some View {
        if !remindersConnected {
            if EKEventStore.authorizationStatus(for: .reminder) == .denied, let url = URL(string: UIApplication.openSettingsURLString) {
                Link("Allow Reminders in Settings", destination: url)
            } else {
                Button("Connect Apple Reminders") {
                    Task {
                        await model.requestAppleRemindersAccess()
                        if model.appleRemindersAuthorized { model.updatePreferences { $0.syncAppleReminders = true } }
                    }
                }.frame(minHeight: 44)
            }
        }
    }

    @ViewBuilder
    private func reminderChoices(_ all: [PlanReminder], wide: Bool, today: String) -> some View {
        let lists = remindersConnected ? model.appleReminderLists : []
        let scopes: [ReminderScope] = [.today, .open, .overdue, .priority] + lists.map { .list($0.id) }
        let counts = PlanReminder.scopeCounts(in: all, today: today)
        let activeScope = reminderScope
        ForEach(scopes, id: \.self) { scope in
            let selected = scope == activeScope
            let count: Int = {
                switch scope {
                case .today: counts.today
                case .open: counts.open
                case .overdue: counts.overdue
                case .priority: counts.priority
                case .list(let id): counts.count(forListID: id)
                }
            }()
            let title = scope.title(in: lists)
            if scope == scopes.dropFirst(4).first {
                if wide { Text("Apple Reminders").font(.headline).padding(.top, 16) }
                else { Divider() }
            }
            Button {
                resetFilters()
                selectedScope = scope
            } label: {
                if wide {
                    HStack(spacing: 12) {
                        Image(systemName: scope.icon).frame(width: 22)
                            .foregroundStyle(scope.color(in: lists))
                        Text(title).fontWeight(selected ? .semibold : .regular)
                        Spacer()
                        Text("\(count)").monospacedDigit().foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 12).frame(minHeight: 46).contentShape(Rectangle())
                    .background(selected ? MeekerTheme.amber.opacity(0.10) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
                } else {
                    Label("\(title) (\(count))", systemImage: selected ? "checkmark" : scope.icon)
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("reminders.\(scope.identifier)")
        }
    }

    private func reminderRows(_ rows: [PlanReminder], compact: Bool = false) -> some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                HStack(spacing: 0) {
                    Button {
                        switch row.source {
                        case .meeker(let item): toggleCompletion(item)
                        case .apple(let item): Task { await model.toggleAppleReminderCompleted(item) }
                        }
                    } label: {
                        Image(systemName: "circle").font(.title2).foregroundStyle(row.colorHex.map(Color.init(meekerHex:)) ?? MeekerTheme.amber)
                            .frame(width: 44, height: 44)
                    }.accessibilityLabel("Complete \(row.title)")
                    Button {
                        switch row.source {
                        case .meeker(let item): editing = EditRequest(item: item)
                        case .apple(let item): editingApple = item
                        }
                    } label: {
                        ReminderLabel(row: row, today: today, compact: compact)
                    }
                    if !compact {
                        if case .meeker(let item) = row.source {
                            Button { startFocus(item) } label: {
                                Image(systemName: "timer").frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .accessibilityLabel("Focus on \(row.title)")
                        }
                        Menu { reminderActions(row) } label: {
                            Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
                        }.accessibilityLabel("More actions for \(row.title)")
                    }
                }
                .buttonStyle(.plain)
                .contextMenu { reminderActions(row) }
                .padding(.vertical, compact ? 7 : 12)
                Divider().padding(.leading, 44)
            }
        }
    }

    @ViewBuilder
    private func reminderActions(_ row: PlanReminder) -> some View {
        switch row.source {
        case .meeker(let item): itemActions(item)
        case .apple(let item):
            Button("Edit", systemImage: "pencil") { editingApple = item }
            Menu("Move", systemImage: "folder") {
                ForEach(model.appleReminderLists) { list in
                    Button(list.title) {
                        Task {
                            do {
                                try await model.updateAppleReminder(item, title: item.title, notes: item.notes,
                                                                    dueDate: item.dueDate, priority: item.priority, listId: list.id)
                            } catch {
                                model.showToast("Could not update reminder: \(error.localizedDescription)")
                            }
                        }
                    }.disabled(list.id == item.listId)
                }
            }
            Menu("Snooze", systemImage: "clock") {
                Button("By one day") { Task { await model.snoozeAppleReminder(item, byDays: 1) } }
                Button("By 3 days") { Task { await model.snoozeAppleReminder(item, byDays: 3) } }
                Button("Next Monday") { Task { await model.snoozeAppleReminderToNextMonday(item) } }
            }
            Button("Delete", systemImage: "trash", role: .destructive) { deletingApple = item }
        }
    }


    private var completedList: some View {
        let items = completed
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if items.isEmpty {
                    ContentUnavailableView("Nothing completed yet", systemImage: "checkmark.square")
                } else {
                    Text("Tap a checkmark to reopen a reminder.").font(.subheadline).foregroundStyle(.secondary).padding(.bottom, 10)
                    SearchBox(query: $completedSearch, hint: "Search completed").padding(.bottom, 10)
                    ForEach(ActionSyncMerger.filterActions(items, query: completedSearch)) { item in
                        reminderRow(item)
                        Divider()
                    }
                    Button("Archive all \(items.count) completed", role: .destructive) { showArchive = true }
                        .padding(.vertical)
                }
            }.padding(18)
        }.navigationTitle("Completed")
    }

    private func reminderRow(_ item: ActionItem) -> some View {
        HStack(spacing: 8) {
            Button { toggleCompletion(item) } label: {
                Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(MeekerTheme.amber)
                    .frame(width: 44, height: 44)
            }.accessibilityLabel("Reopen \(item.title)")
            Button { editing = EditRequest(item: item) } label: {
                Text(item.title).strikethrough().frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            Menu { itemActions(item) } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44).contentShape(Rectangle())
            }.accessibilityLabel("More actions for \(item.title)")
        }.buttonStyle(.plain).contextMenu { itemActions(item) }
    }

    private func toggleCompletion(_ item: ActionItem) {
        Task {
            await model.toggleTaskCompleted(item)
            if let updated = model.actionItems.first(where: { $0.id == item.id }), updated.status == .pending {
                model.reviewInCapture(updated)
            }
        }
    }

    private func snoozeSelected(_ selected: [ActionItem], days: Int?) {
        for task in selected {
            if let days { model.snoozeTask(task, byDays: days) }
            else { model.snoozeTaskToNextMonday(task) }
        }
    }

    @ViewBuilder
    private var activeFocus: some View {
        if let active = model.activeFocusSession {
            Button { path.append(.focus) } label: {
                FocusClock(session: active) { date in
                    HStack(spacing: 12) {
                        Image(systemName: active.symbol(at: date))
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(MeekerTheme.amber)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(active.phase(at: date)).font(.caption.weight(.semibold)).foregroundStyle(MeekerTheme.amber)
                            Text(active.itemTitle).font(.headline).lineLimit(2)
                        }
                        Spacer(minLength: 0)
                        Text(active.formattedRemaining(at: date))
                            .font(.title3.weight(.semibold)).monospacedDigit().layoutPriority(1)
                        Image(systemName: "chevron.right").font(.footnote.bold()).foregroundStyle(.secondary)
                    }
                    .padding(14).background(MeekerTheme.amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 18))
                }
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the focus timer.")
            .accessibilityIdentifier("focus.reopen")
        }
    }

    private func startFocus(_ item: ActionItem) {
        if let session = model.activeFocusSession {
            if session.itemId == item.id { path.append(.focus) }
            else { replacingFocus = item }
        } else { beginFocus(item) }
    }

    private func beginFocus(_ item: ActionItem) {
        Task {
            if await model.startFocusSession(for: item), path.last != .focus { path.append(.focus) }
        }
    }

    private func newProposal(from item: ActionItem, action: () -> Void) -> ActionItem? {
        let previous = Set(model.actionItems.map(\.id))
        action()
        return model.actionItems.first {
            !previous.contains($0.id) && $0.sessionId == item.sessionId && $0.status == .pending
        }
    }

    @ViewBuilder
    private func itemActions(_ item: ActionItem, calendarFileItem: ActionItem? = nil, inEditor: Bool = false) -> some View {
        let task = item.kind == .task
        let completed = item.status == .completed
        let perform: (@escaping () -> Void) -> Void = { operation in
            if inEditor { afterEdit = operation; editing = nil }
            else { operation() }
        }
        if !inEditor {
            Button("Edit", systemImage: "pencil") {
                editing = EditRequest(item: item, calendarFileItem: calendarFileItem)
            }
        }
        if task {
            Button(completed ? "Reopen" : "Complete", systemImage: "checkmark.circle") {
                perform { toggleCompletion(item) }
            }
            if !completed {
                Button("Start focus", systemImage: "timer") { perform { startFocus(item) } }
                Button("Snooze", systemImage: "clock") { perform { snoozing = [item] } }
                Button(item.pinned == true ? "Unpin from widget" : "Pin to widget", systemImage: "pin") {
                    perform { model.togglePinAction(item) }
                }
            }
        } else {
            if item.allDay != true {
                Button("Move to next free time", systemImage: "calendar.badge.clock") {
                    perform { model.moveEventToNextFreeSlot(item) }
                }
            }
            Button("Share calendar file", systemImage: "square.and.arrow.up") {
                perform { exportCalendar([calendarFileItem ?? item]) }
            }
        }
        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = [item.title, item.notes].joined(separator: "\n") }
        Button("Duplicate in Capture", systemImage: "plus.square.on.square") {
            perform {
                if let copy = newProposal(from: item, action: { model.duplicateAction(item) }) {
                    model.reviewInCapture(copy)
                }
            }
        }
        if !completed {
            Button(task ? "Turn into event" : "Turn into reminder", systemImage: "arrow.triangle.2.circlepath") {
                perform { conversion = item }
            }
            Button("Undo approval", systemImage: "arrow.uturn.backward") {
                perform {
                    Task {
                        await model.undoAction(item)
                        if let pending = model.actionItems.first(where: { $0.id == item.id }) {
                            model.reviewInCapture(pending)
                        }
                    }
                }
            }
        }
        if !inEditor { Button("Delete", systemImage: "trash", role: .destructive) { deleting = item } }
    }


    // MARK: Schedule

    private var schedule: some View {
        GeometryReader { size in
            let wide = size.size.width >= 760 && !typeSize.isAccessibilitySize
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    let inline = size.size.width >= 1120 && typeSize <= .large
                    let layout = inline ? AnyLayout(HStackLayout(spacing: 24)) : AnyLayout(VStackLayout(spacing: 10))
                    layout {
                        ScheduleDatePicker(day: $scheduleDay, today: today)
                        if inline { Spacer(minLength: 0) }
                        let tools = wide ? AnyLayout(HStackLayout(spacing: 16)) : AnyLayout(VStackLayout(spacing: 10))
                        tools {
                            SearchBox(query: $scheduleSearch, hint: "Search events")
                            Picker("Dates", selection: $showAllDates) {
                                Text("Day").tag(false)
                                Text("All events").tag(true)
                            }.pickerStyle(.segmented).frame(maxWidth: wide ? 192 : .infinity)
                        }.frame(maxWidth: inline ? 480 : .infinity)
                    }
                    ScheduleWindow(model: model, day: scheduleDay, allDates: showAllDates, revision: calendarRevision) { rows, loading, notice in
                        notice
                        let plan = DaySchedule(day: scheduleDay, events: rows)
                        let visible = (showAllDates ? rows : plan.events).filter { $0.matches(scheduleSearch) }
                        let exportable = visible.filter { !$0.isNative }
                        Group {
                            if showAllDates {
                                allEvents(visible, loading: loading)
                            } else {
                                ScheduleWeek(day: $scheduleDay, events: rows)
                                if loading { ProgressView("Loading calendar…").padding(.vertical) }
                                else {
                                    dayColumns(plan: plan, visible: visible, width: size.size.width, wide: wide)
                                }
                            }
                        }
                        .toolbar {
                            if !exportable.isEmpty {
                                Button { exportCalendar(exportable.compactMap(\.calendarFileItem)) } label: {
                                    Label("Export visible Meeker events", systemImage: "square.and.arrow.up")
                                }
                            }
                        }
                    }
                }
                .padding(.horizontal, wide ? 32 : 18).padding(.bottom, 28)
                .frame(maxWidth: 1340, alignment: .leading).frame(maxWidth: .infinity)
            }
            .refreshable { await refresh() }
        }
        .navigationTitle("Schedule")
        .toolbar {
            Button { quickAdd = NewPlanItem(kind: .calendarEvent, date: scheduleDay) } label: {
                Label("Add event", systemImage: "plus")
            }
        }
    }

    private func dayColumns(plan: DaySchedule, visible: [CalendarAgendaEvent], width: CGFloat, wide: Bool) -> some View {
        let layout = wide ? AnyLayout(HStackLayout(alignment: .top, spacing: 28)) : AnyLayout(VStackLayout(spacing: 24))
        let searching = !scheduleSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return layout {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(searching ? "Search results" : "Agenda").font(.title2.bold())
                    Text("\(visible.count)").foregroundStyle(.secondary).font(.title3)
                    Spacer()
                }.frame(minHeight: 44)
                if !searching {
                    DayTimeline(plan: plan)
                }
                if visible.isEmpty {
                    if searching {
                        Button("No matching events. Clear search") { scheduleSearch = "" }
                    } else {
                        emptyAgenda(day: scheduleDay)
                    }
                } else {
                    ForEach(visible) { row in
                        eventRow(row, day: scheduleDay)
                        Divider()
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if wide { Divider() }
            VStack(alignment: .leading, spacing: 20) {
                dayReminders(scheduleDay)
                if !searching && model.preferences.syncAppleCalendar && EventKitBridge.hasCalendarAuthorization {
                    openTime(plan)
                }
            }
            .frame(width: wide ? min(432, width * 0.35) : nil, alignment: .leading)
            .frame(maxWidth: wide ? nil : .infinity, alignment: .leading)
        }.padding(.top, 10)
    }

    private func allEvents(_ rows: [CalendarAgendaEvent], loading: Bool) -> some View {
        let grouped = Dictionary(grouping: rows) { $0.start.map(Calendar.current.startOfDay(for:)) ?? .distantFuture }
        return LazyVStack(alignment: .leading, spacing: 12) {
            if loading { ProgressView("Loading calendar…") }
            else if rows.isEmpty { Text("No matching events").foregroundStyle(.secondary) }
            ForEach(grouped.keys.sorted(), id: \.self) { key in
                if key == .distantFuture {
                    Text("Unscheduled").font(.headline)
                } else {
                    Button {
                        scheduleDay = key
                        showAllDates = false
                    } label: {
                        Text(key, format: .dateTime.weekday(.wide).month().day().year()).font(.headline)
                    }.padding(.top, 10)
                }
                ForEach(grouped[key] ?? []) { row in
                    eventRow(row)
                    Divider()
                }
            }
        }
    }

    private func openTime(_ plan: DaySchedule) -> some View {
        TimelineView(.everyMinute) { context in
            let gaps = plan.gaps(after: context.date)
            if !gaps.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Open time").font(.headline)
                    ForEach(gaps) { gap in
                        Button {
                            quickAdd = NewPlanItem(kind: .calendarEvent, date: gap.start)
                        } label: {
                            HStack(spacing: 6) {
                                Text(gap.start..<gap.end, format: .interval.hour().minute())
                                Spacer()
                                Text(Duration.seconds(gap.durationMinutes * 60).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
                                    .foregroundStyle(.secondary)
                                Image(systemName: "plus.circle").foregroundStyle(MeekerTheme.sage)
                            }.font(.subheadline).frame(minHeight: 44).padding(.horizontal, 12)
                                .background(MeekerTheme.sage.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                        }.buttonStyle(.plain).accessibilityHint("Add an event at this time")
                    }
                }
            }
        }
    }

    private func emptyAgenda(day: Date) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(model.preferences.syncAppleCalendar && EventKitBridge.hasCalendarAuthorization
                 ? "No events scheduled." : "No Meeker events scheduled.")
                .foregroundStyle(.secondary)
            Button("Add an event") { quickAdd = NewPlanItem(kind: .calendarEvent, date: day) }
                .frame(minHeight: 44)
        }
    }

    private func openEvent(_ event: CalendarAgendaEvent) {
        if event.isNative { selectedEvent = event }
        else {
            editing = EditRequest(item: event.item, calendarFileItem: event.calendarFileItem)
        }
    }

    private func eventRow(_ event: CalendarAgendaEvent, day: Date? = nil, compact: Bool = false) -> some View {
        HStack(spacing: 8) {
            Button { openEvent(event) } label: { AgendaLabel(event: event, day: day, compact: compact) }
            if !compact && !event.isNative {
                Menu { itemActions(event.item, calendarFileItem: event.calendarFileItem) } label: {
                    Image(systemName: "ellipsis").foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("More actions for \(event.item.title)")
            }
        }
        .buttonStyle(.plain)
        .contextMenu {
            if event.isNative { Button("View details", systemImage: "calendar") { openEvent(event) } }
            else { itemActions(event.item, calendarFileItem: event.calendarFileItem) }
        }
    }

    private func exportCalendar(_ items: [ActionItem]) {
        do {
            sharedFile = IdentifiableURL(url: try ICSExporter.writeTemporaryICSFile(events: items, filenameStem: "Meeker-Schedule"))
        } catch { model.showToast(error.localizedDescription) }
    }
}

private struct EditAppleReminderSheet: View {
    @Environment(\.dismiss) private var dismiss
    let reminder: AppleReminderItem
    let lists: [AppleReminderList]
    let onSave: (String, String, String?, String?, ActionPriority, String?) async throws -> Void
    let onDelete: () -> Void

    @State private var submission = ReminderSaveState()
    @State private var title: String
    @State private var notes: String
    @State private var hasDueDate: Bool
    @State private var hasTime: Bool
    @State private var dueDate: Date
    @State private var priority: ActionPriority
    @State private var selectedListId: String

    init(
        reminder: AppleReminderItem,
        lists: [AppleReminderList],
        onSave: @escaping (String, String, String?, String?, ActionPriority, String?) async throws -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.reminder = reminder
        self.lists = lists
        self.onSave = onSave
        self.onDelete = onDelete
        _title = State(initialValue: reminder.title)
        _notes = State(initialValue: reminder.notes)
        _hasTime = State(initialValue: reminder.dueTime != nil)
        if let due = reminder.dueDate, let parsed = DateFormatting.parseISO(due + (reminder.dueTime.map { "T\($0):00" } ?? "")) {
            _hasDueDate = State(initialValue: true)
            _dueDate = State(initialValue: parsed)
        } else {
            _hasDueDate = State(initialValue: false)
            _dueDate = State(initialValue: Date())
        }
        _priority = State(initialValue: reminder.priority)
        _selectedListId = State(initialValue: reminder.listId)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Reminder") {
                    TextField("Title", text: $title)
                        .meekerPaste()
                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(3...6)
                        .meekerPaste()
                }

                if !lists.isEmpty {
                    Section("Apple Reminders List") {
                        Picker("List", selection: $selectedListId) {
                            ForEach(lists) { list in
                                Text(list.title).tag(list.id)
                            }
                        }
                    }
                }

                Section("Priority & Deadline") {
                    Picker("Priority", selection: $priority) {
                        ForEach(ActionPriority.allCases) { p in
                            Text(p.displayName).tag(p)
                        }
                    }
                    .pickerStyle(.segmented)

                    Toggle("Has due date", isOn: $hasDueDate)
                    if hasDueDate {
                        DatePicker("Due", selection: $dueDate, displayedComponents: [.date])
                        Toggle("At a time", isOn: $hasTime)
                        if hasTime { DatePicker("Time", selection: $dueDate, displayedComponents: .hourAndMinute) }
                    }
                }

                Section {
                    Button(role: .destructive) {
                        onDelete()
                        dismiss()
                    } label: {
                        Label("Delete Reminder", systemImage: "trash")
                            .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
            }
            .disabled(submission.saving)
            .interactiveDismissDisabled(submission.saving)
            .alert("Couldn’t save reminder", isPresented: isShowing($submission.failure), presenting: submission.failure) { _ in
                Button("OK", role: .cancel) {}
            } message: { Text($0) }
            .navigationTitle("Edit Reminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(submission.saving)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            let saved = await submission.submit {
                                try await onSave(
                                    title.trimmingCharacters(in: .whitespacesAndNewlines),
                                    notes.trimmingCharacters(in: .whitespacesAndNewlines),
                                    hasDueDate ? DateFormatting.ymdString(dueDate) : nil,
                                    hasDueDate && hasTime ? String(DateFormatting.localISOString(dueDate).dropFirst(11).prefix(5)) : nil,
                                    priority,
                                    selectedListId
                                )
                            }
                            if saved { dismiss() }
                        }
                    }
                    .disabled(submission.saving || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .fontWeight(.semibold)
                }
            }
        }
    }
}


private func isShowing<T: Sendable>(_ item: Binding<T?>) -> Binding<Bool> {
    Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
}

private struct PlanHeading: View {
    let title: String
    let date: Date?
    let add: () -> Void

    init(_ title: String, date: Date? = nil, add: @escaping () -> Void) {
        self.title = title
        self.date = date
        self.add = add
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: add) {
                    Image(systemName: "plus")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                        .frame(width: 36, height: 36)
                        .background(.primary.opacity(0.08), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .tint(.primary)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
                .accessibilityLabel(date == nil ? "New project" : "Add reminder or event")
            }
            if let date { Text(date, format: .dateTime.weekday(.wide).month(.abbreviated).day()).font(.headline).foregroundStyle(.secondary) }
        }
    }
}

private struct SearchBox: View {
    @Binding var query: String
    let hint: String
    var body: some View {
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(hint, text: $query).submitLabel(.search).autocorrectionDisabled()
                .meekerPaste()
            if !query.isEmpty {
                Button("Clear", systemImage: "xmark.circle.fill") { query = "" }.labelStyle(.iconOnly).tint(.secondary)
            }
        }.padding(.horizontal, 12).frame(minHeight: 44).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct BriefPlaybackProgress: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let player: AudioBriefPlayer
    let active: Bool

    var body: some View {
        if active && player.duration > 0 {
            let clock = MediaDurationFormatter.clockString(seconds: player.currentTime)
            ProgressView(value: min(player.currentTime, player.duration), total: player.duration).tint(MeekerTheme.amber)
            Text(clock)
                .monospacedDigit()
                .numericTransition(value: clock, reduceMotion: reduceMotion)
        } else {
            Text(active ? "Playing brief" : "Listen to your brief").font(.headline)
            Spacer()
        }
    }
}

private struct BriefPlayback: View {
    private struct ScriptKey: Equatable {
        let greeting: String
        let headline: String
        let focusBullets: [String]
        let conflicts: [BriefingConflict]

        init(_ brief: DailyBriefing) {
            greeting = brief.greeting
            headline = brief.headline
            focusBullets = Array(brief.focusBullets.prefix(4))
            conflicts = Array(brief.conflicts.prefix(2))
        }
    }

    @MainActor
    private final class DurationCache {
        private var cached: (key: ScriptKey, minutes: Int)?

        func estimatedMinutes(for brief: DailyBriefing) -> Int {
            let key = ScriptKey(brief)
            if let cached, cached.key == key {
                return cached.minutes
            }
            let minutes = brief.estimatedListeningMinutes()
            cached = (key, minutes)
            return minutes
        }
    }

    let model: MeekerAppModel
    let brief: DailyBriefing
    let deviceOnly: Bool
    var open: (() -> Void)?
    private let player = AudioBriefPlayer.shared
    @State private var durationCache = DurationCache()

    var body: some View {
        let active = player.isActive(id: "daily-briefing")
        return HStack(spacing: 12) {
            Button {
                if deviceOnly {
                    player.toggleDeviceSpeech(id: "daily-briefing", script: AudioBriefPlayer.briefingScript(from: brief))
                } else { model.toggleSpeakBriefing(brief) }
            } label: {
                ZStack {
                    Circle().fill(MeekerTheme.amber).frame(width: 34, height: 34)
                    if active && player.isLoading { ProgressView().tint(MeekerTheme.onAccent) }
                    else { Image(systemName: active ? "stop.fill" : "play.fill").foregroundStyle(MeekerTheme.onAccent).font(.subheadline) }
                }.frame(width: 44, height: 44)
            }.accessibilityLabel(active ? "Stop brief" : "Listen to morning brief")
            if let open {
                let minutes = durationCache.estimatedMinutes(for: brief)
                Button(action: open) {
                    HStack {
                        Text("Morning brief").font(.headline)
                        Spacer()
                        Text("~\(minutes) min").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                    }.frame(minHeight: 44).contentShape(Rectangle())
                }
            } else {
                BriefPlaybackProgress(player: player, active: active)
            }
        }.buttonStyle(.plain).padding(.leading, 6).padding(.trailing, 14).padding(.vertical, 6)
            .background(.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 15))
    }
}

private extension FocusSessionState {
    func phase(at now: Date) -> String {
        isFinished(at: now) ? "Time’s up" : isPaused ? "Paused" : "Focusing"
    }

    func symbol(at now: Date) -> String {
        isFinished(at: now) ? "checkmark.circle" : isPaused ? "pause.circle.fill" : "timer"
    }
}

/// A paused timer has no reason to redraw every second.
private struct FocusClock<Content: View>: View {
    let session: FocusSessionState
    @ViewBuilder let content: (Date) -> Content

    var body: some View {
        if session.isPaused || session.isFinished() {
            content(.now)
        } else {
            TimelineView(.periodic(from: .now, by: 1)) { tick in content(tick.date) }
        }
    }
}

private struct FocusDial: View {
    let session: FocusSessionState
    let date: Date
    @ScaledMetric(relativeTo: .largeTitle) private var digits: CGFloat = 52

    var body: some View {
        let remaining = 1 - session.progress(at: date)
        let accent = MeekerTheme.amber
        GeometryReader { geometry in
            let size = min(geometry.size.width, geometry.size.height)
            ZStack {
                Circle().fill(accent.opacity(0.055))
                Circle().strokeBorder(.primary.opacity(0.09), lineWidth: 12)
                Circle().inset(by: 6).trim(from: 0, to: remaining)
                    .stroke(accent.gradient, style: StrokeStyle(lineWidth: 12, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                ForEach(0..<12, id: \.self) { index in
                    Capsule().fill(.primary.opacity(index.isMultiple(of: 3) ? 0.45 : 0.2))
                        .frame(width: 2, height: index.isMultiple(of: 3) ? 9 : 5)
                        .offset(y: -size * 0.408)
                        .rotationEffect(.degrees(Double(index) * 30))
                }
                VStack(spacing: 5) {
                    Image(systemName: session.symbol(at: date)).font(.title2.weight(.semibold))
                    Text(session.formattedRemaining(at: date))
                        .font(.system(size: digits * size / 290, weight: .semibold, design: .rounded))
                        .monospacedDigit().foregroundStyle(Color.primary)
                        .accessibilityIdentifier("focus.time")
                    Text(session.phase(at: date)).font(size > 350 ? .title2.weight(.medium) : .headline)
                }
                .lineLimit(1).minimumScaleFactor(0.45)
                .foregroundStyle(accent)
                .frame(width: size * 0.70, height: size * 0.63)
            }
        }
        .aspectRatio(1, contentMode: .fit)
    }
}

private struct FocusSessionView: View {
    private struct CompletionObservation: Equatable {
        let id: String
        let totalDurationSeconds: Int
        let isFinished: Bool
    }

    let model: MeekerAppModel
    @Environment(\.dismiss) private var dismiss
    @State private var choosingDuration = false
    @State private var needsPermission = false
    @State private var completionHapticLatch = FocusCompletionHapticLatch()
    @Environment(\.openURL) private var openURL

    private func bell(_ session: FocusSessionState) -> some View {
        let enabled = session.alertEnabled
        let issue = model.focusAlertIssue
        let icon = issue != nil ? "bell.badge" : enabled ? "bell.fill" : "bell.slash"
        let title = issue != nil ? "Alert unavailable" : enabled ? "Alert on" : "Alert off"
        return Button {
            Task {
                if !(await model.toggleFinishAlert(for: session.id)) { needsPermission = true }
            }
        } label: {
            Label(title, systemImage: icon)
                .font(.subheadline.weight(.semibold))
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(enabled ? MeekerTheme.amber : Color.secondary)
        .accessibilityLabel(enabled ? "Turn off finish alert" : "Notify when timer ends")
        .accessibilityValue(title)
        .accessibilityHint("Applies to this session only. Pausing holds the alert until you resume.")
        .accessibilityIdentifier("focus.alert")
        .disabled(model.requestingFocusAlert)
    }

    @ViewBuilder private func timing(_ session: FocusSessionState, date: Date, wide: Bool) -> some View {
        let finished = session.isFinished(at: date)
        let summary = Group {
            if session.isPaused || finished {
                Text("\(session.totalDurationSeconds / 60) min total")
            } else {
                let finish = session.startedAt.addingTimeInterval(TimeInterval(session.totalDurationSeconds))
                Text("Ends at \(finish, style: .time)")
            }
        }
        .font(wide ? .title3 : .body)
        .foregroundStyle(.secondary)
        if finished {
            summary
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) {
                    summary
                    Divider().frame(height: 18)
                    bell(session)
                }
                .fixedSize()
                VStack(spacing: 0) {
                    summary
                    bell(session)
                }
            }
            if let issue = model.focusAlertIssue {
                Text(issue).font(.callout).multilineTextAlignment(.center)
            }
        }
    }

    @ViewBuilder private func controls(_ session: FocusSessionState, date: Date) -> some View {
        if !session.isFinished(at: date) {
            Button {
                Task { await model.toggleFocusPause() }
            } label: {
                Label(session.isPaused ? "Resume" : "Pause", systemImage: session.isPaused ? "play.fill" : "pause.fill")
            }
        }
        Button("+5 min") { Task { await model.extendFocusSession() } }
            .accessibilityHint("Adds five minutes to this timer.")
    }

    private func panel(_ session: FocusSessionState, wide: Bool) -> some View {
        VStack(spacing: wide ? 34 : 20) {
            Text(session.itemTitle)
                .font(wide ? .largeTitle.bold() : .title2.bold())
                .multilineTextAlignment(.center)
                .frame(maxWidth: 620)
            FocusClock(session: session) { date in
                let sample = CompletionObservation(
                    id: session.id.uuidString,
                    totalDurationSeconds: session.totalDurationSeconds,
                    isFinished: session.isFinished(at: date)
                )
                VStack(spacing: wide ? 28 : 18) {
                    FocusDial(session: session, date: date)
                        .frame(maxWidth: wide ? 430 : 290)
                    timing(session, date: date, wide: wide)
                    ViewThatFits(in: .horizontal) {
                        HStack { controls(session, date: date) }.fixedSize()
                        VStack { controls(session, date: date) }
                    }
                    .buttonStyle(.bordered).controlSize(.large)
                }
                .onChange(of: sample, initial: true) { _, next in
                    if completionHapticLatch.observe(
                        sessionId: next.id,
                        totalDurationSeconds: next.totalDurationSeconds,
                        isFinished: next.isFinished
                    ) {
                        MeekerHaptics.focusCompleted()
                    }
                }
            }
            VStack(spacing: 12) {
                Button {
                    Task { await model.completeFocusedTask() }
                } label: {
                    Label("Complete reminder", systemImage: "checkmark.circle")
                        .font(.headline).foregroundStyle(MeekerTheme.onAccent)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent).controlSize(.large)
                Button("End session", role: .destructive) { Task { await model.endFocusSession() } }
                    .frame(minHeight: 44)
            }
            .frame(maxWidth: wide ? 380 : 325)
        }
        .disabled(model.savingFocus)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                if let session = model.activeFocusSession {
                    panel(session, wide: geometry.size.width >= 620 && geometry.size.height >= 800)
                        .padding(20)
                        .frame(maxWidth: .infinity, minHeight: geometry.size.height)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
        .navigationTitle("Focus").navigationBarTitleDisplayMode(.inline)
        .alert("Allow finish alerts", isPresented: $needsPermission) {
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Allow notifications for Meeker in Settings, then turn on the bell for this timer.")
        }
        .toolbar {
            Button("Restart timer", systemImage: "timer") { choosingDuration = true }
                .disabled(model.savingFocus || model.activeFocusSession == nil)
                .accessibilityIdentifier("focus.duration")
                .confirmationDialog("Restart the timer?", isPresented: $choosingDuration, titleVisibility: .visible) {
                    ForEach([10, 15, 25, 45, 60], id: \.self) { minutes in
                        Button("\(minutes) minutes") { Task { await model.restartFocus(minutes: minutes) } }
                    }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Choose a new duration for this reminder. The countdown will start over.")
                }
        }
        .onChange(of: model.activeFocusSession == nil, initial: true) { _, ended in if ended { dismiss() } }
    }
}

private struct ConversionSheet: View {
    let item: ActionItem
    let convert: (Date?, Date?) -> Void
    @State private var start: Date
    @State private var end: Date
    @Environment(\.dismiss) private var dismiss

    init(item: ActionItem, convert: @escaping (Date?, Date?) -> Void) {
        self.item = item
        self.convert = convert
        let initial: Date
        if let due = item.dueDate.flatMap(DateFormatting.parseISO) {
            initial = item.dueDate?.contains("T") == true ? due : Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: due) ?? due
        } else {
            initial = Calendar.current.dateInterval(of: .hour, for: .now)?.end ?? .now
        }
        _start = State(initialValue: initial)
        _end = State(initialValue: initial.addingTimeInterval(1800))
    }

    var body: some View {
        let event = item.kind == .task
        NavigationStack {
            Form {
                Section {
                    Text(item.title).font(.headline)
                    if event {
                        DatePicker("Starts", selection: $start)
                        DatePicker("Ends", selection: $end, in: start.addingTimeInterval(900)...)
                    } else if let date = item.start.flatMap(DateFormatting.parseISO) {
                        LabeledContent("Due", value: date.formatted(date: .abbreviated, time: item.allDay == true ? .omitted : .shortened))
                    }
                } footer: {
                    Text("This replaces the original with a proposal in Capture." +
                         (item.appleEventId == nil ? "" : " The original will also be removed from \(event ? "Apple Reminders" : "Calendar")."))
                }
                Button(event ? "Turn into event" : "Turn into reminder") {
                    convert(event ? start : nil, event ? end : nil)
                    dismiss()
                }
            }
            .navigationTitle(event ? "New event" : "New reminder").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .onChange(of: start) { old, value in end = value.addingTimeInterval(max(900, end.timeIntervalSince(old))) }
        }
    }
}

private struct PlanComposer: View {
    let model: MeekerAppModel
    let request: NewPlanItem
    let onSave: (ActionItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var kind: ActionItemKind
    @State private var title = ""
    @State private var notes = ""
    @State private var start: Date
    @State private var end: Date
    @State private var hasDue = true
    @State private var hasTime = false
    @State private var allDay = false
    @State private var throughDay: Date?
    @State private var priority: ActionPriority = .normal
    @State private var tags = ""
    @State private var listID: String?
    @State private var submission = ReminderSaveState()
    @State private var saving = false
    @State private var conflict: ConflictAssessment?
    private var event: Bool { kind == .calendarEvent }
    private var cleanTitle: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var parsed: ParsedQuickAdd {
        NaturalDateQuickParser.parse(title, extractTags: event || listID == nil)
    }
    private var invalid: Bool { cleanTitle.isEmpty || saving || event && !allDay && end.timeIntervalSince(start) < 900 }
    private var startSelection: Binding<Date> {
        Binding(get: { start }, set: { date in
            let duration = max(900, end.timeIntervalSince(start))
            start = date
            end = date.addingTimeInterval(duration)
        })
    }

    private var unfinished: [ActionItem] {
        guard request.listID == nil, cleanTitle.isEmpty, notes.isEmpty, tags.isEmpty else { return [] }
        return model.actionItems.filter {
            $0.kind != .searchQuery && ($0.status == .pending || $0.status == .failed)
                && ($0.sessionId.hasPrefix("sess_manual_") || $0.sourceText == "Manually added")
        }.sorted { $0.updatedAt > $1.updatedAt }
    }

    init(model: MeekerAppModel, request: NewPlanItem, onSave: @escaping (ActionItem) -> Void) {
        self.model = model
        self.request = request
        self.onSave = onSave
        _kind = State(initialValue: request.kind)
        _listID = State(initialValue: request.listID)
        let calendar = Calendar.current
        var initial = request.date
        if calendar.startOfDay(for: initial) == initial || request.kind == .task {
            if calendar.isDateInToday(initial) {
                let hour = calendar.dateInterval(of: .hour, for: .now)?.end ?? .now
                initial = request.kind == .task && !calendar.isDateInToday(hour) ? .now : hour
            } else { initial = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: initial) ?? initial }
        }
        _start = State(initialValue: initial)
        _end = State(initialValue: initial.addingTimeInterval(1800))
    }

    var body: some View {
        NavigationStack {
            Form {
                if request.listID == nil {
                    Picker("Type", selection: $kind) {
                        Text("Reminder").tag(ActionItemKind.task)
                        Text("Event").tag(ActionItemKind.calendarEvent)
                    }.pickerStyle(.segmented)
                }
                Section {
                    TextField(event ? "Event title" : "Remind me to…", text: $title, axis: .vertical)
                        .meekerPaste()
                    if parsed.cleanTitle != cleanTitle && !parsed.cleanTitle.isEmpty {
                        Button("Use suggested details for “\(parsed.cleanTitle)”") { apply(parsed) }
                    }
                    TextField("Notes", text: $notes, axis: .vertical).lineLimit(2...6)
                        .meekerPaste()
                }
                if event {
                    Section {
                        Toggle("All day", isOn: $allDay)
                        DatePicker("Starts", selection: startSelection, displayedComponents: allDay ? [.date] : [.date, .hourAndMinute])
                        if allDay {
                            DatePicker("Through", selection: Binding(
                                get: { max(throughDay ?? start, start) }, set: { throughDay = $0 }
                            ), in: Calendar.current.startOfDay(for: start)..., displayedComponents: .date)
                        } else {
                            DatePicker("Ends", selection: $end, in: start.addingTimeInterval(900)...)
                        }
                    }
                } else {
                    Section {
                        Toggle("Due date", isOn: $hasDue)
                        if hasDue {
                            DatePicker("Date", selection: startSelection, displayedComponents: .date)
                            Toggle("At a time", isOn: $hasTime)
                            if hasTime { DatePicker("Time", selection: startSelection, displayedComponents: .hourAndMinute) }
                        }
                        Picker("Priority", selection: $priority) {
                            ForEach(ActionPriority.allCases) { Text($0.displayName).tag($0) }
                        }
                        if model.preferences.syncAppleReminders && model.appleRemindersAuthorized && !model.appleReminderLists.isEmpty {
                            Picker("Save to", selection: $listID) {
                                Text(model.defaultAppleReminderList.map { "Meeker + \($0.title)" } ?? "Meeker").tag(String?.none)
                                ForEach(model.appleReminderLists) { Text($0.title).tag(Optional($0.id)) }
                            }
                        }
                    }
                }
                TextField(event || listID == nil ? "Tags, separated by commas" : "Hashtags to add to title", text: $tags)
                    .meekerPaste()
                if event || listID == nil {
                    Button("Send to Capture for approval") { save(approve: false) }.disabled(invalid)
                }
                let pending = unfinished
                if !pending.isEmpty {
                    Menu {
                        ForEach(pending) { item in
                            Button(item.title, systemImage: item.kind.iconName) {
                                onSave(item)
                                dismiss()
                            }
                        }
                    } label: {
                        Label("Continue in Capture (\(pending.count))", systemImage: "waveform")
                    }
                }
            }
            .disabled(saving)
            .navigationTitle(event ? "New event" : "New reminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        if event && !allDay { checkSchedule() }
                        else { save(approve: true) }
                    } label: { if saving { ProgressView() } else { Text("Add").bold() } }
                        .disabled(invalid)
                }
            }
            .interactiveDismissDisabled(saving)
            .alert("Couldn’t save reminder", isPresented: isShowing($submission.failure), presenting: submission.failure) { _ in
                Button("OK", role: .cancel) {}
            } message: { Text($0) }
            .confirmationDialog("Schedule conflict", isPresented: isShowing($conflict), titleVisibility: .visible, presenting: conflict) { assessment in
                if let alternate = assessment.suggestedStart, let finish = assessment.suggestedEnd {
                    Button("Use \(alternate.formatted(date: .abbreviated, time: .shortened))") { start = alternate; end = finish }
                }
                Button("Resolve in Capture") { save(approve: false) }
                Button("Change time", role: .cancel) {}
            } message: { Text($0.warning) }
        }
    }

    private func apply(_ details: ParsedQuickAdd) {
        title = details.cleanTitle
        if let inferred = details.priority { priority = inferred }
        if let date = details.eventStart ?? details.dueDate {
            start = date
            hasDue = true
            hasTime = details.eventStart != nil
        }
        end = start.addingTimeInterval(Double(max(15, details.durationMinutes ?? 30)) * 60)
        tags = ([tags] + details.tags).filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func checkSchedule() {
        saving = true
        Task {
            let item = ActionItem(kind: .calendarEvent, title: cleanTitle,
                                  start: DateFormatting.localISOString(start), end: DateFormatting.localISOString(end))
            if let check = await model.scheduleConflict(for: item) {
                saving = false
                conflict = check
                MeekerHaptics.scheduleConflict()
            } else { save(approve: true) }
        }
    }

    private func save(approve: Bool) {
        saving = true
        let day = DateFormatting.ymdString(start)
        let due = hasDue ? (hasTime ? DateFormatting.localISOString(start) : day) : nil
        let first = allDay ? Calendar.current.startOfDay(for: start) : start
        let last = allDay ? Calendar.current.dateInterval(of: .day, for: max(start, throughDay ?? start))?.end ?? end : end
        let taskTags = tags.split(whereSeparator: { $0 == "," || $0.isWhitespace || $0 == "#" }).map(String.init)
        Task {
            if let listID, !event {
                let time = String(format: "%02d:%02d", Calendar.current.component(.hour, from: start), Calendar.current.component(.minute, from: start))
                let saved = await submission.submit {
                    try await model.createAppleReminder(
                        title: NaturalDateQuickParser.appleReminderTitle(cleanTitle, tags: taskTags),
                        notes: notes, dueDate: hasDue ? day : nil,
                        dueTime: hasDue && hasTime ? time : nil, priority: priority, listId: listID
                    )
                }
                guard saved else {
                    saving = false
                    return
                }
            } else {
                if let saved = await model.addManualAction(
                    kind: kind, title: cleanTitle, notes: notes, dueDate: event ? nil : due,
                    start: event ? DateFormatting.localISOString(first) : nil, end: event ? DateFormatting.localISOString(last) : nil,
                    allDay: event && allDay, approveImmediately: approve, priority: event ? nil : priority, tags: taskTags
                ) { onSave(saved) }
            }
            dismiss()
        }
    }
}


// MARK: - Projects

private struct ProjectRequest: Identifiable {
    let id = UUID()
    let item: ActionItem
    var launch: ProjectWorkspaceInitialLaunch = .defaultTab
}

private enum ProjectScope: String, CaseIterable {
    case all = "All projects"
    case running = "In progress"
    case ready = "Ready"
    case failed = "Needs attention"
}

private struct ProjectsModalSheet: Identifiable {
    enum Kind {
        case composer
        case importSource
        case importSyllabus
        case quickScanTutorial
        case workspace(ProjectRequest)
        case edit(ActionItem)
        case share(URL)
    }

    let id = UUID()
    let kind: Kind
}

private enum ProjectsModalFollowUp {
    case importSource
    case importSyllabus
    case quickScanTutorial
    case openProject(ActionItem)
    case deleteProject(ActionItem)
}

struct ProjectsView: View {
    @Bindable var model: MeekerAppModel
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var query = ""
    @State private var scope = ProjectScope.all
    @State private var activeSheet: ProjectsModalSheet?
    @State private var macWorkspace: ProjectRequest?
    @State private var pendingModalFollowUp = PendingModalTransition<ProjectsModalFollowUp>()
    @State private var deleting: ActionItem?
    @State private var exporting: String?
    @State private var selectedCollectionId: String?
    @State private var editingCollectionItem: ActionItem?
    @State private var isBuildingCourseCram = false
    @State private var isDropTargeted = false
    @AppStorage("meeker.projectsViewMode") private var projectsViewModeRaw: String = ArtifactViewLayoutMode.grid.rawValue
    @AppStorage("meeker.projectsSortOrder") private var projectsSortOrderRaw: String = ArtifactDateSortOrder.newestFirst.rawValue

    private var projectsViewMode: ArtifactViewLayoutMode {
        ArtifactViewLayoutMode(rawValue: projectsViewModeRaw) ?? .grid
    }

    private var projectsSortOrder: ArtifactDateSortOrder {
        ArtifactDateSortOrder(rawValue: projectsSortOrderRaw) ?? .newestFirst
    }

    private var projects: [ActionItem] {
        let ascending = (projectsSortOrder == .oldestFirst)
        return model.actionItems.filter { item in
            guard item.kind == .searchQuery && item.status != .dismissed && item.status != .undone else { return false }
            return item.status != .pending || item.isAnyBackgroundJobActive || item.hasCompletedWhitePaper ||
                item.hasCompletedTutorial || item.hasCompletedStudyDeck || item.isGeneratingStudyDeck ||
                item.hasCompletedInfographic || item.hasCompletedGoogleSheet ||
                item.hasCompletedGoogleSlides || item.hasCompletedVideo || item.condensedAnswer?.isEmpty == false ||
                item.detailedAnswer?.isEmpty == false
        }.sorted { lhs, rhs in
            let lDate = DateFormatting.parseISO(lhs.updatedAt)
            let rDate = DateFormatting.parseISO(rhs.updatedAt)
            switch (lDate, rDate) {
            case let (ld?, rd?) where ld != rd:
                return ascending ? (ld < rd) : (ld > rd)
            default:
                return ascending ? (lhs.updatedAt < rhs.updatedAt) : (lhs.updatedAt > rhs.updatedAt)
            }
        }
    }

    private func includes(_ item: ActionItem) -> Bool {
        switch scope {
        case .all: return true
        case .running: return item.isAnyBackgroundJobActive
        case .ready: return !item.isAnyBackgroundJobActive && item.status != .failed
        case .failed: return item.status == .failed
        }
    }

    private func presentComposer() {
        activeSheet = ProjectsModalSheet(kind: .composer)
    }

    private func presentImportSource() {
        activeSheet = ProjectsModalSheet(kind: .importSource)
    }

    private func presentImportSyllabus() {
        activeSheet = ProjectsModalSheet(kind: .importSyllabus)
    }

    private func presentQuickScanTutorial() {
        activeSheet = ProjectsModalSheet(kind: .quickScanTutorial)
    }

    private func presentWorkspace(_ request: ProjectRequest) {
        if MeekerPlatform.isMac {
            macWorkspace = request
        } else {
            activeSheet = ProjectsModalSheet(kind: .workspace(request))
        }
    }

    private func presentEdit(_ item: ActionItem) {
        activeSheet = ProjectsModalSheet(kind: .edit(item))
    }

    private func presentShare(_ url: URL) {
        activeSheet = ProjectsModalSheet(kind: .share(url))
    }

    private func handleModalDismiss() {
        guard let next = pendingModalFollowUp.consume() else { return }
        switch next {
        case .importSource:
            presentImportSource()
        case .importSyllabus:
            presentImportSyllabus()
        case .quickScanTutorial:
            presentQuickScanTutorial()
        case .openProject(let item):
            if item.status == .pending && !item.isAnyBackgroundJobActive {
                model.reviewInCapture(item)
            } else {
                presentWorkspace(ProjectRequest(item: item))
            }
        case .deleteProject(let item):
            deleting = item
        }
    }

    var body: some View {
        NavigationStack {
            GeometryReader { proxy in
                let layout = ProjectsLibraryLayout(
                    containerWidth: Double(proxy.size.width),
                    isAccessibilitySize: typeSize.isAccessibilitySize
                )
                ScrollView {
                    VStack(alignment: .leading, spacing: layout.usesWideHeader ? 22 : 18) {
                        library(layout: layout)
                    }
                    .padding(.horizontal, layout.horizontalPadding)
                    .padding(.top, 16)
                    .padding(.bottom, 32)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollDismissesKeyboard(.interactively)
                .background(MeekerTheme.groupedBackground)
                .refreshable { await model.checkCloudHealthAndSync(forceIfInFlight: true) }
                .onDrop(of: WorkspaceExternalDropSupport.acceptedUTTypes, isTargeted: $isDropTargeted) { providers in
                    WorkspaceExternalDropSupport.handleDrop(providers: providers) { urls in
                        Task { await model.importExternalFileURLs(urls, into: nil) }
                    }
                }
                .overlay {
                    if isDropTargeted {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(MeekerTheme.amber, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                            .padding(8)
                            .allowsHitTesting(false)
                    }
                }
            }
            .toolbar(.hidden, for: .navigationBar)
        }
        .sheet(item: $editingCollectionItem) { targetItem in
            ProjectCourseCollectionSheet(
                item: targetItem,
                existingCollections: model.courseCollections.map(\.name)
            ) { name, targetDate, label in
                model.updateProjectCollection(
                    itemId: targetItem.id,
                    collectionName: name,
                    targetDate: targetDate,
                    targetDateLabel: label
                )
            }
        }
        .sheet(item: $activeSheet, onDismiss: handleModalDismiss) { sheet in
            switch sheet.kind {
            case .composer:
                ProjectComposer(
                    model: model,
                    onImport: { pendingModalFollowUp.schedule(.importSource) },
                    onImportSyllabus: { pendingModalFollowUp.schedule(.importSyllabus) },
                    onQuickScanTutorial: { pendingModalFollowUp.schedule(.quickScanTutorial) },
                    onCreate: { pendingModalFollowUp.schedule(.openProject($0)) }
                )
            case .importSource:
                ImportSourceSheet(
                    model: model,
                    onImportedNewItem: { pendingModalFollowUp.schedule(.openProject($0)) }
                )
            case .importSyllabus:
                CourseSyllabusImporterSheet(onImported: { result in
                    if let itemId = result.actionItemId,
                       let created = model.actionItems.first(where: { $0.id == itemId }) {
                        pendingModalFollowUp.schedule(.openProject(created))
                    }
                })
                .environment(model)
                .macSpaciousSheetSizing()
            case .quickScanTutorial:
                TutorialQuickScanSheet(
                    model: model,
                    onCreated: { pendingModalFollowUp.schedule(.openProject($0)) }
                )
            case .workspace(let request):
                ResearchReportSheet(item: request.item, initialLaunch: request.launch) { depth in
                    await model.rerunResearch(request.item, depth: depth)
                }
                .environment(model)
                .modifier(WorkspaceStyle())
                .presentationSizing(.page)
            case .edit(let item):
                EditActionSheet(
                    item: item,
                    onSave: { model.saveEditedAction($0) },
                    onDelete: { pendingModalFollowUp.schedule(.deleteProject(item)) }
                )
            case .share(let url):
                PDFActivityShareSheet(url: url)
            }
        }
        .fullScreenCover(item: $macWorkspace) { request in
            ResearchReportSheet(item: request.item, initialLaunch: request.launch) { depth in
                await model.rerunResearch(request.item, depth: depth)
            }
            .environment(model)
            .modifier(WorkspaceStyle())
        }
        .confirmationDialog("Delete “\(deleting?.title ?? "")”?", isPresented: isShowing($deleting), titleVisibility: .visible, presenting: deleting) { item in
            Button("Delete project", role: .destructive) { model.dismissAction(item) }
            Button("Cancel", role: .cancel) {}
        }
    }

    @ViewBuilder
    private func scopeFilterMenu(wide: Bool) -> some View {
        Menu {
            Picker("Show", selection: $scope) {
                ForEach(ProjectScope.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker(
                "Sort by Date",
                selection: Binding(
                    get: { projectsSortOrder },
                    set: { projectsSortOrderRaw = $0.rawValue }
                )
            ) {
                ForEach(ArtifactDateSortOrder.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
        } label: {
            if wide {
                HStack(spacing: 6) {
                    Image(systemName: "slider.horizontal.3")
                    if scope != .all {
                        Text(scope.rawValue).lineLimit(1)
                    } else if projectsSortOrder == .oldestFirst {
                        Text("Oldest").lineLimit(1)
                    }
                }
                .font(.subheadline.weight(.medium))
                .padding(.horizontal, (scope == .all && projectsSortOrder == .newestFirst) ? 11 : 12)
                .frame(height: 40)
                .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            } else {
                Image(systemName: "slider.horizontal.3").font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
            }
        }
        .tint((scope == .all && projectsSortOrder == .newestFirst) ? .primary : MeekerTheme.amber)
        .accessibilityLabel("Filter and sort projects")
    }

    @ViewBuilder
    private func projectsViewModeToggle(wide: Bool) -> some View {
        HStack(spacing: 0) {
            ForEach(ArtifactViewLayoutMode.allCases) { option in
                let selected = projectsViewMode == option
                Button {
                    MeekerHaptics.lightTap()
                    projectsViewModeRaw = option.rawValue
                } label: {
                    Image(systemName: option.iconName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(selected ? MeekerTheme.onAccent : .secondary)
                        .frame(width: wide ? 34 : 30, height: wide ? 34 : 28)
                        .background(
                            selected ? MeekerTheme.amber : Color.clear,
                            in: RoundedRectangle(cornerRadius: wide ? 9 : 7, style: .continuous)
                        )
                        .higTouchTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(option.label) view")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background {
            RoundedRectangle(cornerRadius: wide ? 12 : 10, style: .continuous)
                .fill(.primary.opacity(0.055))
                .frame(height: wide ? 40 : 34)
        }
    }

    @ViewBuilder
    private func libraryActionsMenu(visible: [ActionItem], wide: Bool) -> some View {
        Menu {
            Button("Import Course Syllabus", systemImage: "calendar.badge.plus") { presentImportSyllabus() }
            Button("Scan assignment → Tutorial", systemImage: "doc.viewfinder.fill") { presentQuickScanTutorial() }
            Button("Import a source", systemImage: "square.and.arrow.down") { presentImportSource() }
            Button("Export projects as Markdown", systemImage: "square.and.arrow.up") { exportLibrary(visible) }
                .disabled(visible.isEmpty)
        } label: {
            if wide {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .frame(width: 40, height: 40)
                    .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            } else {
                Image(systemName: "ellipsis").font(.title3).frame(width: 44, height: 44).contentShape(Rectangle())
            }
        }
        .tint(.primary)
        .accessibilityLabel("Import and export")
    }

    @ViewBuilder
    private func library(layout: ProjectsLibraryLayout) -> some View {
        let collections = model.courseCollections
        let activeCollection = collections.first(where: { $0.id == selectedCollectionId })
        let candidates = projects.filter { item in
            guard includes(item) else { return false }
            if let colId = selectedCollectionId {
                return item.collectionName?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == colId
            }
            return true
        }
        let visible = ActionSyncMerger.filterActions(candidates, query: query)
        let showFeaturedRecent = projectsViewMode == .grid && query.isEmpty && scope == .all && selectedCollectionId == nil && projectsSortOrder == .newestFirst && !visible.isEmpty
        let featuredProject = showFeaturedRecent ? visible.first : nil
        let gridProjects = showFeaturedRecent ? Array(visible.dropFirst()) : visible
        let gridColumns = Array(
            repeating: GridItem(.flexible(), spacing: layout.cardSpacing, alignment: .top),
            count: layout.columnCount
        )

        if layout.usesWideHeader {
            HStack(spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Projects")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    if !projects.isEmpty {
                        Text("\(projects.count)")
                            .font(.title3.weight(.medium))
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                Spacer(minLength: 12)
                SearchBox(query: $query, hint: "Search projects")
                    .frame(width: layout.searchFieldWidth)
                projectsViewModeToggle(wide: true)
                scopeFilterMenu(wide: true)
                libraryActionsMenu(visible: visible, wide: true)
                Button { presentComposer() } label: {
                    Label("New project", systemImage: "plus")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 13)
                        .frame(height: 40)
                        .background(MeekerTheme.amber, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(MeekerTheme.onAccent)
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("New project")
            }
            .zIndex(10)
        } else {
            PlanHeading("Projects") { presentComposer() }
                .zIndex(10)
            SearchBox(query: $query, hint: "Search projects")
                .zIndex(10)
            HStack(spacing: 6) {
                Text(scope == .all ? (query.isEmpty ? (projectsViewMode == .list ? "All projects" : "Recent") : "Projects") : scope.rawValue)
                    .font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                projectsViewModeToggle(wide: false)
                scopeFilterMenu(wide: false)
                libraryActionsMenu(visible: visible, wide: false)
            }
            .zIndex(10)
        }

        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                Button {
                    MeekerHaptics.lightTap()
                    presentImportSyllabus()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "calendar.badge.plus")
                            .font(.caption2.weight(.bold))
                        Text("Import Syllabus")
                            .font(.caption.weight(.bold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(PeerArtifactPalette.studyDeckAccent.opacity(0.14), in: Capsule())
                    .foregroundStyle(PeerArtifactPalette.studyDeckAccent)
                    .overlay(
                        Capsule()
                            .stroke(PeerArtifactPalette.studyDeckAccent.opacity(0.32), lineWidth: 0.8)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Import course syllabus")

                if !collections.isEmpty {
                    Button {
                        MeekerHaptics.lightTap()
                        selectedCollectionId = nil
                    } label: {
                        Text("All Courses")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(selectedCollectionId == nil ? MeekerTheme.amber : Color.primary.opacity(0.06), in: Capsule())
                            .foregroundStyle(selectedCollectionId == nil ? MeekerTheme.onAccent : .primary)
                    }
                    .buttonStyle(.plain)

                    ForEach(collections) { col in
                        let selected = selectedCollectionId == col.id
                        Button {
                            MeekerHaptics.lightTap()
                            selectedCollectionId = selected ? nil : col.id
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: col.tutorialCount > 0 ? "graduationcap.fill" : "folder.fill")
                                    .font(.caption2.weight(.bold))
                                Text(col.name)
                                    .font(.caption.weight(.semibold))
                                if let badge = col.countdownBadgeText {
                                    Text("· \(badge)")
                                        .font(.caption2.weight(.medium))
                                        .opacity(selected ? 0.92 : 0.72)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(selected ? TutorialStudioPalette.teal : Color.primary.opacity(0.06), in: Capsule())
                            .foregroundStyle(selected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .zIndex(10)

        if let activeCollection {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(activeCollection.name)
                            .font(.headline)
                        Text("\(activeCollection.projectCount) \(activeCollection.projectCount == 1 ? "project" : "projects")\(activeCollection.tutorialCount > 0 ? " · \(activeCollection.mastered)/\(activeCollection.totalProblems) Got It" : "")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    if let badge = activeCollection.countdownBadgeText {
                        Text(badge)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                    if activeCollection.totalProblems > 0 {
                        Text("\(activeCollection.readinessPercent)%")
                            .font(.caption.monospacedDigit().bold())
                            .foregroundStyle(TutorialStudioPalette.teal)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 4)
                            .background(TutorialStudioPalette.teal.opacity(0.14), in: Capsule())
                    }
                }

                if activeCollection.tutorialCount > 0, let primaryReportId = activeCollection.primaryReportId {
                    let extras = Array(activeCollection.reportIds.dropFirst())
                    Button {
                        MeekerHaptics.lightTap()
                        isBuildingCourseCram = true
                        Task {
                            defer { isBuildingCourseCram = false }
                            _ = try? await model.generateTutorialExamCramSheet(
                                reportId: primaryReportId,
                                scope: "collection",
                                extraReportIds: extras,
                                collectionName: activeCollection.name,
                                learnerName: activeCollection.learnerName
                            )
                        }
                    } label: {
                        HStack(spacing: 6) {
                            if isBuildingCourseCram {
                                ProgressView().controlSize(.mini).tint(.white)
                            } else {
                                Image(systemName: "doc.plaintext.fill")
                            }
                            Text(isBuildingCourseCram ? "Building Course Exam Cram Sheet…" : "Build Course Final Cram Sheet (\(activeCollection.tutorialCount) tutorials)")
                                .font(.caption.weight(.bold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(TutorialStudioPalette.teal, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(isBuildingCourseCram)
                }
            }
            .padding(14)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(TutorialStudioPalette.teal.opacity(0.24), lineWidth: 1)
            )
        }

        if visible.isEmpty {
            if query.isEmpty && scope == .all {
                ContentUnavailableView {
                    Label("Your first project", systemImage: "folder")
                } description: {
                    Text("Research a question or bring in a source to get started.")
                } actions: {
                    Button("New project") { presentComposer() }.buttonStyle(.borderedProminent)
                    Button("Import Course Syllabus") { presentImportSyllabus() }
                    Button("Scan assignment → Tutorial") { presentQuickScanTutorial() }
                    Button("Import a source") { presentImportSource() }
                }
                .frame(maxWidth: .infinity)
                .padding(.top, layout.usesWideHeader ? 48 : 16)
            } else {
                Button("No matches. Clear filters") { query = ""; scope = .all }
            }
        } else {
            VStack(alignment: .leading, spacing: layout.usesWideHeader ? 24 : 18) {
                if let featuredProject {
                    if layout.usesWideHeader {
                        Text("Recent")
                            .font(.title3.bold())
                            .accessibilityAddTraits(.isHeader)
                    }
                    featuredProjectCard(featuredProject, layout: layout)
                }
                if !gridProjects.isEmpty {
                    if showFeaturedRecent || (layout.usesWideHeader && (scope != .all || !query.isEmpty)) {
                        HStack {
                            Text(showFeaturedRecent ? "All projects" : (scope == .all ? "Matching projects" : scope.rawValue))
                                .font(layout.usesWideHeader ? .title3.bold() : .title2.bold())
                                .accessibilityAddTraits(.isHeader)
                            Spacer()
                            Text("\(gridProjects.count)")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        .padding(.top, 2)
                    }
                    if projectsViewMode == .list {
                        LazyVStack(spacing: 10) {
                            ForEach(gridProjects) { item in
                                projectListRow(item, layout: layout)
                            }
                        }
                    } else {
                        LazyVGrid(columns: gridColumns, spacing: layout.cardSpacing) {
                            ForEach(gridProjects) { item in
                                projectThumbnailCard(item, layout: layout)
                            }
                        }
                    }
                }
            }
        }
    }

    private func projectGradientColors(for item: ActionItem, files: [UnifiedArtifactDescriptor]) -> [Color] {
        if let themeId = files.first?.visualThemeId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !themeId.isEmpty,
           let preset = VisualThemePreset.find(themeId) {
            return [
                Color(meekerHex: preset.darkBgHex),
                Color(meekerHex: preset.accentHex).opacity(0.86),
            ]
        }
        if let primaryKind = files.first?.kind {
            switch primaryKind {
            case .whitePaper:
                return [Color(red: 0.20, green: 0.14, blue: 0.09), Color(red: 0.58, green: 0.32, blue: 0.10)]
            case .tutorial:
                return [Color(red: 0.13, green: 0.22, blue: 0.26), Color(red: 0.09, green: 0.43, blue: 0.45)]
            case .studyDeck:
                return [Color(red: 0.14, green: 0.13, blue: 0.34), Color(red: 0.39, green: 0.40, blue: 0.95)]
            case .interactiveExplainer:
                return [Color(red: 0.05, green: 0.22, blue: 0.20), Color(red: 0.06, green: 0.54, blue: 0.44)]
            case .knowledgeMap:
                return [Color(red: 0.10, green: 0.11, blue: 0.30), Color(red: 0.24, green: 0.23, blue: 0.72)]
            case .practiceExam:
                return [Color(red: 0.26, green: 0.06, blue: 0.08), Color(red: 0.76, green: 0.17, blue: 0.21)]
            case .decisionMatrix:
                return [Color(red: 0.25, green: 0.15, blue: 0.05), Color(red: 0.68, green: 0.38, blue: 0.08)]
            case .video:
                return [Color(red: 0.24, green: 0.08, blue: 0.14), Color(red: 0.60, green: 0.16, blue: 0.27)]
            case .parallaxStory:
                return [Color(red: 0.13, green: 0.09, blue: 0.28), Color(red: 0.36, green: 0.23, blue: 0.68)]
            case .audio:
                return [Color(red: 0.22, green: 0.13, blue: 0.08), Color(red: 0.62, green: 0.34, blue: 0.10)]
            case .infographic:
                return [Color(red: 0.16, green: 0.10, blue: 0.28), Color(red: 0.42, green: 0.26, blue: 0.68)]
            case .slides:
                return [Color(red: 0.24, green: 0.17, blue: 0.06), Color(red: 0.58, green: 0.39, blue: 0.06)]
            case .googleDoc:
                return [Color(red: 0.08, green: 0.16, blue: 0.29), Color(red: 0.16, green: 0.36, blue: 0.64)]
            case .googleSheet:
                return [Color(red: 0.06, green: 0.21, blue: 0.13), Color(red: 0.10, green: 0.44, blue: 0.25)]
            }
        }
        // Deterministic rich theme palette for projects without generated artifacts yet
        let palettes: [[Color]] = [
            [Color(red: 0.20, green: 0.14, blue: 0.09), Color(red: 0.56, green: 0.30, blue: 0.10)],
            [Color(red: 0.12, green: 0.16, blue: 0.28), Color(red: 0.22, green: 0.38, blue: 0.64)],
            [Color(red: 0.08, green: 0.21, blue: 0.16), Color(red: 0.16, green: 0.44, blue: 0.32)],
            [Color(red: 0.18, green: 0.11, blue: 0.28), Color(red: 0.42, green: 0.24, blue: 0.64)],
            [Color(red: 0.24, green: 0.11, blue: 0.15), Color(red: 0.54, green: 0.22, blue: 0.28)],
        ]
        let hash = item.id.unicodeScalars.reduce(0) { ($0 &* 31) &+ Int($1.value) }
        return palettes[abs(hash) % palettes.count]
    }

    private func projectSourceCount(for item: ActionItem) -> Int {
        if let report = model.whitePaperReport(for: item) {
            return (report.userSources?.count ?? 0) + report.sources.count
        }
        return (item.userSourceCount ?? 0) + (item.sources?.count ?? 0)
    }

    private func projectMetadataSummary(sourceCount: Int, artifactCount: Int) -> String {
        let src = "\(sourceCount) source\(sourceCount == 1 ? "" : "s")"
        let art = "\(artifactCount) artifact\(artifactCount == 1 ? "" : "s")"
        return sourceCount > 0 ? "\(src) · \(art)" : art
    }

    private func projectSummaryExcerpt(for item: ActionItem) -> String? {
        let raw = model.whitePaperReport(for: item)?.abstract
            ?? item.condensedAnswer
            ?? (item.notes.isEmpty ? nil : item.notes)
        guard let raw else { return nil }
        let cleaned = MathMLRenderer.prettyPlainText(for: raw)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned.caseInsensitiveCompare(item.title) != .orderedSame else { return nil }
        return cleaned
    }

    private func featuredProjectCard(_ item: ActionItem, layout: ProjectsLibraryLayout) -> some View {
        let files = model.unifiedArtifacts(for: item)
        let cover = files.first { $0.thumbnailAssetId?.isEmpty == false }
        let gradient = projectGradientColors(for: item, files: files)
        let sourceCount = projectSourceCount(for: item)
        let job = model.activeResearchJobBanner(for: item)
        let uniqueKinds = Array(NSOrderedSet(array: files.map(\.kind.rawValue)).compactMap { raw in
            files.first(where: { $0.kind.rawValue == raw as? String })?.kind
        }.prefix(5))
        let summary = projectSummaryExcerpt(for: item)

        return Group {
            if layout.usesHorizontalHero {
                HStack(spacing: 0) {
                    Button { presentWorkspace(ProjectRequest(item: item)) } label: {
                        ProjectCover(
                            model: model,
                            file: cover ?? files.first,
                            gradientColors: gradient,
                            width: layout.heroCoverWidth,
                            height: layout.heroCoverHeight,
                            artifactCount: files.count,
                            isRunning: job != nil,
                            runningProgress: job?.progress,
                            formatKinds: Array(uniqueKinds.prefix(4))
                        )
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .top, spacing: 12) {
                            Button { presentWorkspace(ProjectRequest(item: item)) } label: {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(MathMLRenderer.prettyPlainText(for: item.title))
                                        .font(.title2.bold())
                                        .foregroundStyle(.primary)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)

                                    if let summary {
                                        Text(summary)
                                            .font(.subheadline)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(3)
                                            .multilineTextAlignment(.leading)
                                    }
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(item.title)

                            if exporting == item.id {
                                ProgressView()
                            } else {
                                Menu { projectMenu(item) } label: {
                                    Image(systemName: "ellipsis")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                        .frame(width: 34, height: 34)
                                        .background(.primary.opacity(0.05), in: Circle())
                                        .frame(width: 44, height: 44)
                                        .contentShape(Rectangle())
                                }
                                .accessibilityLabel("Actions for \(item.title)")
                            }
                        }

                        Spacer(minLength: 6)

                        if let job {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(job.stage)
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(MeekerTheme.amber)
                                    .lineLimit(1)
                                if let progress = job.progress {
                                    ProgressView(value: Double(progress), total: 100)
                                        .tint(MeekerTheme.amber)
                                }
                            }
                        } else {
                            HStack(spacing: 10) {
                                if item.status == .failed {
                                    Label("Needs attention", systemImage: "exclamationmark.circle")
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.orange)
                                } else {
                                    Text(projectMetadataSummary(sourceCount: sourceCount, artifactCount: files.count))
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }

                                Spacer(minLength: 8)

                                if !uniqueKinds.isEmpty, (layout.innerWidth - layout.heroCoverWidth) >= 480 {
                                    HStack(spacing: 6) {
                                        ForEach(uniqueKinds.prefix(4)) { kind in
                                            Label(kind.shortLabel, systemImage: kind.iconName)
                                                .font(.caption.weight(.medium))
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 4)
                                                .background(.primary.opacity(0.055), in: Capsule())
                                                .lineLimit(1)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(20)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .frame(height: layout.heroCoverHeight, alignment: .topLeading)
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    Button { presentWorkspace(ProjectRequest(item: item)) } label: {
                        ProjectCover(
                            model: model,
                            file: cover ?? files.first,
                            gradientColors: gradient,
                            height: layout.heroCoverHeight,
                            artifactCount: files.count,
                            isRunning: job != nil,
                            runningProgress: job?.progress,
                            formatKinds: Array(uniqueKinds.prefix(4))
                        )
                    }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .accessibilityHidden(true)

                    HStack(alignment: .center, spacing: 12) {
                        Button { presentWorkspace(ProjectRequest(item: item)) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(MathMLRenderer.prettyPlainText(for: item.title))
                                    .font(.title3.bold())
                                    .foregroundStyle(.primary)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                                if let job {
                                    Text(job.stage)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                    if let progress = job.progress {
                                        ProgressView(value: Double(progress), total: 100)
                                            .tint(MeekerTheme.amber)
                                    }
                                } else if item.status == .failed {
                                    Label("Needs attention", systemImage: "exclamationmark.circle")
                                        .font(.subheadline)
                                        .foregroundStyle(.orange)
                                } else {
                                    Text(projectMetadataSummary(sourceCount: sourceCount, artifactCount: files.count))
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(item.title)

                        if exporting == item.id {
                            ProgressView()
                        } else {
                            Menu { projectMenu(item) } label: {
                                Image(systemName: "ellipsis")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 44, height: 44)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityLabel("Actions for \(item.title)")
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
            }
        }
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contextMenu { projectMenu(item) }
    }

    private func projectThumbnailCard(_ item: ActionItem, layout: ProjectsLibraryLayout) -> some View {
        let files = model.unifiedArtifacts(for: item)
        let cover = files.first { $0.thumbnailAssetId?.isEmpty == false }
        let gradient = projectGradientColors(for: item, files: files)
        let sourceCount = projectSourceCount(for: item)
        let job = model.activeResearchJobBanner(for: item)
        let uniqueKinds = Array(NSOrderedSet(array: files.map(\.kind.rawValue)).compactMap { raw in
            files.first(where: { $0.kind.rawValue == raw as? String })?.kind
        }.prefix(3))

        return VStack(alignment: .leading, spacing: 0) {
            Button { presentWorkspace(ProjectRequest(item: item)) } label: {
                VStack(alignment: .leading, spacing: 0) {
                    ProjectCover(
                        model: model,
                        file: cover ?? files.first,
                        gradientColors: gradient,
                        height: layout.thumbnailHeight,
                        artifactCount: files.count,
                        isRunning: job != nil,
                        runningProgress: job?.progress,
                        formatKinds: uniqueKinds
                    )
                    VStack(alignment: .leading, spacing: 6) {
                        Text(MathMLRenderer.prettyPlainText(for: item.title))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        Spacer(minLength: 0)

                        if let job {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text(job.progress.map { "\($0)%" } ?? "Working…")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(MeekerTheme.amber)
                                    .lineLimit(1)
                            }
                        } else if item.status == .failed {
                            Label("Needs attention", systemImage: "exclamationmark.circle")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                        } else {
                            Text(projectMetadataSummary(sourceCount: sourceCount, artifactCount: files.count))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(.horizontal, layout.usesWideHeader ? 13 : 11)
                    .padding(.vertical, layout.usesWideHeader ? 12 : 10)
                    .frame(minHeight: layout.usesWideHeader ? 78 : 72, alignment: .topLeading)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(item.title)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .overlay(alignment: .topTrailing) {
            if exporting == item.id {
                ProgressView()
                    .tint(.white)
                    .padding(8)
            } else {
                Menu { projectMenu(item) } label: {
                    Image(systemName: "ellipsis")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(.black.opacity(0.36), in: Circle())
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Actions for \(item.title)")
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contextMenu { projectMenu(item) }
    }

    private func projectListRow(_ item: ActionItem, layout: ProjectsLibraryLayout) -> some View {
        let files = model.unifiedArtifacts(for: item)
        let cover = files.first { $0.thumbnailAssetId?.isEmpty == false }
        let gradient = projectGradientColors(for: item, files: files)
        let sourceCount = projectSourceCount(for: item)
        let job = model.activeResearchJobBanner(for: item)
        let uniqueKinds = Array(NSOrderedSet(array: files.map(\.kind.rawValue)).compactMap { raw in
            files.first(where: { $0.kind.rawValue == raw as? String })?.kind
        }.prefix(5))
        let dateText = DateFormatting.compactRelativeDate(item.updatedAt)

        return HStack(spacing: 12) {
            Button { presentWorkspace(ProjectRequest(item: item)) } label: {
                HStack(spacing: 12) {
                    ProjectCover(
                        model: model,
                        file: cover ?? files.first,
                        gradientColors: gradient,
                        width: 56,
                        height: 56,
                        artifactCount: 0,
                        isRunning: job != nil,
                        runningProgress: job?.progress,
                        formatKinds: []
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))

                    VStack(alignment: .leading, spacing: 5) {
                        Text(MathMLRenderer.prettyPlainText(for: item.title))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        if let job {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text(job.stage)
                                    .font(.caption)
                                    .foregroundStyle(MeekerTheme.amber)
                                    .lineLimit(1)
                            }
                        } else {
                            HStack(spacing: 6) {
                                if !uniqueKinds.isEmpty {
                                    HStack(spacing: 4) {
                                        ForEach(uniqueKinds) { kind in
                                            let accent = PeerArtifactPalette.accent(for: kind)
                                            Image(systemName: kind.iconName)
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(.white)
                                                .frame(width: 19, height: 19)
                                                .background(accent, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                        }
                                    }
                                }
                                Text(projectMetadataSummary(sourceCount: sourceCount, artifactCount: files.count))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if !dateText.isEmpty {
                        Text(dateText)
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(item.title), \(dateText)")

            if exporting == item.id {
                ProgressView()
            } else {
                Menu { projectMenu(item) } label: {
                    Image(systemName: "ellipsis")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .higTouchTarget()
                }
                .accessibilityLabel("Actions for \(item.title)")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
        .contextMenu { projectMenu(item) }
    }

    @ViewBuilder
    private func projectMenu(_ item: ActionItem) -> some View {
        if item.status == .failed {
            Button("Retry", systemImage: "arrow.clockwise") { Task { await model.approveAction(item) } }
        }
        Button("Open project", systemImage: "folder") { presentWorkspace(ProjectRequest(item: item)) }
        Button("Create in Studio", systemImage: "sparkles") { presentWorkspace(ProjectRequest(item: item, launch: .tab(.studio))) }
        Button(
            item.collectionName != nil ? "Course: \(item.collectionName!)" : "Course & Target Date…",
            systemImage: "folder.badge.gearshape"
        ) {
            editingCollectionItem = item
        }
        Button("Edit", systemImage: "pencil") { presentEdit(item) }
        Button("Duplicate in Capture", systemImage: "plus.square.on.square") {
            let oldIDs = Set(model.actionItems.map(\.id))
            model.duplicateAction(item)
            if let new = model.actionItems.first(where: { !oldIDs.contains($0.id) && $0.status == .pending }) { model.reviewInCapture(new) }
        }
        Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = [item.title, item.notes, item.condensedAnswer].compactMap { $0 }.joined(separator: "\n") }
        Button("Share PDF", systemImage: "square.and.arrow.up") {
            exporting = item.id
            Task {
                defer { exporting = nil }
                if let url = await model.exportQuickPDFForActionItem(item) { presentShare(url) }
            }
        }.disabled(exporting != nil)
        Button("Delete project", systemImage: "trash", role: .destructive) { deleting = item }
    }

    private func exportLibrary(_ items: [ActionItem]) {
        let content = ResearchMarkdownHTMLConverter.formatResearchCompendium(items: items)
        do {
            let url = try TemporaryExport.write(Data(content.utf8), filename: "Meeker-Research-Library.md")
            presentShare(url)
        } catch { model.showToast(error.localizedDescription) }
    }
}

private struct ProjectCover: View {
    let model: MeekerAppModel
    let file: UnifiedArtifactDescriptor?
    let gradientColors: [Color]
    var width: CGFloat? = nil
    let height: CGFloat
    let artifactCount: Int
    let isRunning: Bool
    let runningProgress: Int?
    let formatKinds: [PeerArtifactKind]
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            LinearGradient(
                colors: gradientColors,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            if let image {
                Color.clear
                    .frame(width: width, height: height)
                    .frame(maxWidth: width == nil ? .infinity : nil)
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .allowsHitTesting(false)
                    }
                    .clipped()
                LinearGradient(
                    colors: [.black.opacity(0.28), .clear, .black.opacity(0.42)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            } else {
                Image(systemName: file?.kind.iconName ?? "folder.fill")
                    .font(.system(size: height >= 150 ? 40 : 28, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.9))
            }

            VStack {
                HStack(spacing: 6) {
                    if artifactCount > 0 {
                        Label("\(artifactCount)", systemImage: "square.stack.3d.up.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(.black.opacity(0.42), in: Capsule())
                    }
                    if isRunning {
                        HStack(spacing: 4) {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 6, height: 6)
                            Text(runningProgress.map { "\($0)%" } ?? "Working")
                                .font(.caption2.weight(.bold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.48), in: Capsule())
                    }
                    Spacer()
                }

                Spacer()

                if !formatKinds.isEmpty {
                    HStack(spacing: 5) {
                        ForEach(formatKinds) { kind in
                            Image(systemName: kind.iconName)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 23, height: 23)
                                .background(
                                    PeerArtifactPalette.accent(for: kind).opacity(0.92),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                                        .stroke(Color.white.opacity(0.24), lineWidth: 0.6)
                                )
                                .shadow(color: .black.opacity(0.24), radius: 2, y: 1)
                        }
                        Spacer()
                    }
                }
            }
            .padding(10)
        }
        .frame(width: width, height: height)
        .frame(maxWidth: width == nil ? .infinity : nil)
        .clipped()
        .contentShape(Rectangle())
        .accessibilityHidden(true)
        .task(id: file?.thumbnailAssetId) {
            image = nil
            guard let file, let asset = file.thumbnailAssetId, !asset.isEmpty else { return }
            let thumbnail = await model.loadUnifiedArtifactThumbnail(reportId: file.reportId, assetId: asset, kind: file.kind)
            if !Task.isCancelled { image = thumbnail }
        }
    }
}

private struct ProjectComposer: View {
    enum Output: String, CaseIterable {
        case deepResearch = "Deep Research"
        case brief = "Quick brief"
        case sheet = "Google Sheet"
        case infographic = "Infographic"
        case video = "Video"

        var footerDescription: String {
            switch self {
            case .deepResearch:
                return "Runs Google Deep Research across primary sources with verified citations and publication visuals (typically 3–15 min). We'll notify you when ready."
            case .brief:
                return "Fast 15-second grounded web summary."
            case .sheet:
                return "Builds a structured Google Sheet from live web research."
            case .infographic:
                return "Generates a high-resolution editorial infographic from live research."
            case .video:
                return "Produces a narrated video overview with custom visuals."
            }
        }
    }

    let model: MeekerAppModel
    let onImport: () -> Void
    let onImportSyllabus: () -> Void
    let onQuickScanTutorial: () -> Void
    let onCreate: (ActionItem) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var notes = ""
    @State private var output = Output.deepResearch
    @State private var orientation = InfographicOrientation.portrait
    @State private var mode = VideoProductionMode.explainer
    @State private var ratio = VideoAspectRatio.landscape
    @State private var busy = false
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Form {
                Section("Research a question") {
                    TextField("What would you like to explore?", text: $query, axis: .vertical).lineLimit(3...8)
                        .meekerPaste()
                    if output != .sheet {
                        TextField("Optional instructions", text: $notes, axis: .vertical).lineLimit(2...6)
                            .meekerPaste()
                    }
                }
                Section {
                    Picker("Output", selection: $output) {
                        ForEach(Output.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if output == .infographic {
                        Picker("Orientation", selection: $orientation) {
                            ForEach(InfographicOrientation.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }
                    }
                    if output == .video {
                        Picker("Style", selection: $mode) {
                            ForEach(VideoProductionMode.allCases, id: \.self) { Text($0.shortName).tag($0) }
                        }
                        Picker("Aspect ratio", selection: $ratio) {
                            ForEach(VideoAspectRatio.allCases, id: \.self) { Text($0.displayName).tag($0) }
                        }
                    }
                } header: {
                    Text("Start with")
                } footer: {
                    Text(output.footerDescription)
                }
                if let failure { Text(failure).foregroundStyle(.red) }
                Section("Quick Shortcuts") {
                    Button {
                        onImportSyllabus()
                        dismiss()
                    } label: {
                        Label("Import Course Syllabus", systemImage: "calendar.badge.plus")
                            .foregroundStyle(PeerArtifactPalette.studyDeckAccent)
                    }
                    Button {
                        onQuickScanTutorial()
                        dismiss()
                    } label: {
                        Label("Scan Assignment → Tutorial", systemImage: "doc.viewfinder.fill")
                            .foregroundStyle(TutorialStudioPalette.teal)
                    }
                    Button { onImport(); dismiss() } label: { Label("Import a source", systemImage: "square.and.arrow.down") }
                }
            }.disabled(busy)
            .navigationTitle("New project").navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(busy)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) }
                ToolbarItem(placement: .confirmationAction) {
                    Button { create() } label: { if busy { ProgressView() } else { Text("Start").bold() } }
                        .disabled(busy || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
            .onAppear {
                orientation = model.preferences.defaultInfographicOrientation
                mode = model.preferences.defaultVideoMode ?? .explainer
                ratio = model.preferences.defaultVideoAspectRatio ?? .landscape
            }
        }
    }

    private func create() {
        let title = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let instructions = notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : notes.trimmingCharacters(in: .whitespacesAndNewlines)
        failure = nil
        busy = true
        Task {
            defer { busy = false }
            do {
                let item: ActionItem?
                switch output {
                case .deepResearch:
                    item = await model.addManualAction(
                        kind: .searchQuery,
                        title: title,
                        notes: instructions,
                        dueDate: nil,
                        start: nil,
                        end: nil,
                        allDay: false,
                        approveImmediately: true,
                        requestedArtifact: .whitepaper
                    )
                case .brief:
                    item = await model.addManualAction(kind: .searchQuery, title: title, notes: instructions, dueDate: nil,
                                                       start: nil, end: nil, allDay: false, approveImmediately: true)
                case .sheet: item = try await model.startStandaloneGoogleSheet(query: title)
                case .infographic: item = try await model.startStandaloneInfographic(query: title, orientation: orientation, instructions: instructions)
                case .video:
                    let result = try await model.startStandaloneVideo(query: title, mode: mode, aspectRatio: ratio,
                                                                      burnCaptions: model.preferences.defaultVideoBurnCaptions ?? false,
                                                                      visualTheme: model.preferences.defaultVideoThemeId, instructions: instructions)
                    item = result.item
                }
                if let item { onCreate(item) }
                dismiss()
            } catch { failure = error.localizedDescription }
        }
    }
}

/// Today Study Sprint card surfacing due spaced-repetition Study Deck flashcards with 1-tap drill launch.
private struct TodayDueStudyDeckCard: View {
    let summary: DueStudyDecksSummary
    let onOpenDeck: (DueStudyDeckSummaryItem) -> Void

    private static let accent = PeerArtifactPalette.studyDeckAccent

    private func estimatedMinutes(for dueCount: Int) -> Int {
        max(1, Int((Double(max(1, dueCount)) * 0.35).rounded(.up)))
    }

    private func deckLabel(for deck: DueStudyDeckSummaryItem) -> String {
        if let col = deck.collectionName?.trimmingCharacters(in: .whitespacesAndNewlines), !col.isEmpty {
            return col
        }
        return deck.title
    }

    var body: some View {
        if let primary = summary.topDecks.first {
            let mins = estimatedMinutes(for: primary.dueCount)
            let courseOrTitle = deckLabel(for: primary)
            let cardNoun = primary.dueCount == 1 ? "flashcard" : "flashcards"
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    onOpenDeck(primary)
                } label: {
                    HStack(spacing: 10) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Self.accent.opacity(0.15))
                                .frame(width: 36, height: 36)
                            Image(systemName: "rectangle.on.rectangle.angled")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(Self.accent)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(primary.dueCount) \(courseOrTitle) \(cardNoun) due")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            Text("\(mins)-min drill · \(primary.title)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 4)

                        HStack(spacing: 3) {
                            Text("Drill")
                                .font(.caption.weight(.bold))
                            Image(systemName: "arrow.right")
                                .font(.caption2.weight(.bold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Self.accent, in: Capsule())
                        .foregroundStyle(.white)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(primary.dueCount) \(courseOrTitle) \(cardNoun) due, \(mins)-minute drill")

                if summary.topDecks.count > 1 {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(Array(summary.topDecks.dropFirst().prefix(3))) { deck in
                                Button {
                                    onOpenDeck(deck)
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(deckLabel(for: deck))
                                            .lineLimit(1)
                                        Text("· \(deck.dueCount) due")
                                            .opacity(0.85)
                                    }
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(Self.accent.opacity(0.11), in: Capsule())
                                    .foregroundStyle(Self.accent)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }
            }
            .padding(13)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(Self.accent.opacity(0.28), lineWidth: 1)
            )
        }
    }
}
