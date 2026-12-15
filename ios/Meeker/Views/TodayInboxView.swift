import MeekerCore
import QuickLook
import SwiftUI

struct TodayInboxView: View {
    enum Bucket: String, CaseIterable, Identifiable {
        case review = "Review"
        case tasks = "Tasks"
        case events = "Schedule"
        case research = "Research"
        case done = "Done"
        var id: String { rawValue }

        var iconName: String {
            switch self {
            case .review: return "tray.full"
            case .tasks: return "checklist"
            case .events: return "calendar"
            case .research: return "sparkles"
            case .done: return "checkmark.seal"
            }
        }
    }

    enum TaskQuickFilter: String, CaseIterable, Identifiable {
        case all = "All Open"
        case priority = "Urgent & High"
        case overdue = "Overdue"
        var id: String { rawValue }
    }

    private struct WorkspaceSheetRequest: Identifiable {
        let id = UUID()
        let item: ActionItem
        let initialLaunch: ProjectWorkspaceInitialLaunch
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: MeekerAppModel
    @State private var bucket: Bucket = .review
    @State private var taskFilter: TaskQuickFilter = .all
    @State private var taskSortOrder: TaskSortOrder = .smart
    @State private var selectedTag: String? = nil
    @State private var reminderListScope: String = "today"
    @State private var editingItem: ActionItem?
    @State private var editingReminder: AppleReminderItem?
    @State private var searchQuery: String = ""
    @State private var showingQuickAdd: Bool = false
    @State private var showImportSourceSheet: Bool = false
    @State private var openImportSourceAfterQuickAdd: Bool = false
    @State private var pendingImportedResearchItem: ActionItem?
    @State private var workspaceSheetRequest: WorkspaceSheetRequest?
    @State private var isBatchApproving: Bool = false
    @State private var confirmClearCompleted: Bool = false
    @State private var refreshingBriefing: Bool = false
    @State private var showTaskTags: Bool = false
    @State private var exportedShareURL: URL?

    private var visibleActions: [ActionItem] {
        model.actionItems.filter { $0.status != .dismissed }
    }

    /// Unsorted items for a bucket — used for counts, tag extraction, and quick filters without paying sort overhead.
    private func rawItems(for target: Bucket) -> [ActionItem] {
        switch target {
        case .review:
            return visibleActions.filter { $0.status == .pending && !$0.isAnyBackgroundJobActive }
        case .tasks:
            return visibleActions.filter { $0.kind == .task && $0.status != .completed && $0.status != .undone }
        case .events:
            return visibleActions.filter { $0.kind == .calendarEvent && $0.status != .undone }
        case .research:
            return visibleActions.filter { $0.kind == .searchQuery }
        case .done:
            // Only show genuinely completed items & scheduled calendar events — never duplicate open `.created` tasks here!
            return visibleActions.filter {
                $0.status == .completed || ($0.kind == .calendarEvent && $0.status == .scheduled)
            }
        }
    }

    private func items(for target: Bucket) -> [ActionItem] {
        switch target {
        case .tasks:
            return ActionSyncMerger.sortTasks(rawItems(for: .tasks), by: taskSortOrder)
        case .events:
            return rawItems(for: .events).sorted { ($0.start ?? "9999") < ($1.start ?? "9999") }
        default:
            return rawItems(for: target)
        }
    }

    private var activeBucketTags: [TagCount] {
        ActionSyncMerger.extractActiveTags(from: rawItems(for: bucket), limit: 10)
    }

    private var filteredItems: [ActionItem] {
        var scoped = items(for: bucket)
        if bucket == .tasks {
            let todayYMD = DateFormatting.ymdString()
            switch taskFilter {
            case .all:
                break
            case .priority:
                scoped = scoped.filter { $0.effectivePriority >= .high }
            case .overdue:
                scoped = scoped.filter { item in
                    guard let due = item.dueDate, due.count >= 10 else { return false }
                    return String(due.prefix(10)) < todayYMD
                }
            }
        }
        if let selectedTag {
            scoped = scoped.filter { item in
                (item.tags ?? []).contains { $0.lowercased() == selectedTag }
            }
        }
        return ActionSyncMerger.filterActions(scoped, query: searchQuery)
    }

    private var filteredAppleReminders: [AppleReminderItem] {
        guard bucket == .tasks,
              model.preferences.syncAppleReminders,
              model.preferences.showAppleRemindersInToday,
              model.appleRemindersAuthorized else { return [] }
        let todayYMD = DateFormatting.ymdString()
        var scoped = model.unlinkedAppleReminders
        switch reminderListScope {
        case "today":
            scoped = scoped.filter { MeekerAppModel.isTodayAppleReminder($0, todayYMD: todayYMD) }
        case "all":
            break
        default:
            scoped = scoped.filter { $0.listId == reminderListScope }
        }
        switch taskFilter {
        case .all:
            break
        case .priority:
            scoped = scoped.filter { $0.priority >= .high }
        case .overdue:
            scoped = scoped.filter { r in
                guard let due = r.dueDate, due.count >= 10 else { return false }
                return String(due.prefix(10)) < todayYMD
            }
        }
        let q = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            let terms = q.split(whereSeparator: \.isWhitespace).map(String.init)
            scoped = scoped.filter { r in
                let hay = "\(r.title) \(r.notes) \(r.listName) \(r.dueDate ?? "")".lowercased()
                return terms.allSatisfy { hay.contains($0) }
            }
        }
        return scoped
    }

    private var todayAppleRemindersCount: Int {
        guard model.preferences.syncAppleReminders,
              model.preferences.showAppleRemindersInToday,
              model.appleRemindersAuthorized else { return 0 }
        let todayYMD = DateFormatting.ymdString()
        return model.unlinkedAppleReminders.filter { MeekerAppModel.isTodayAppleReminder($0, todayYMD: todayYMD) }.count
    }

    private func badgeCount(for target: Bucket) -> Int {
        if target == .tasks {
            return rawItems(for: .tasks).count + todayAppleRemindersCount
        }
        return rawItems(for: target).count
    }

    private var reminderScopeLabel: String {
        switch reminderListScope {
        case "today": return "Today"
        case "all": return "All Lists"
        default:
            return model.appleReminderLists.first(where: { $0.id == reminderListScope })?.title ?? "List"
        }
    }

    private var taskProgressStats: (completed: Int, total: Int, fraction: Double) {
        let activeTasks = visibleActions.filter { $0.kind == .task && $0.status != .undone }
        let completed = activeTasks.filter { $0.status == .completed }.count
        let total = activeTasks.count
        let frac = total > 0 ? Double(completed) / Double(total) : 0
        return (completed, total, frac)
    }

    var body: some View {
        NavigationStack {
            DuoSplitContainer(primaryRatio: 0.40, minSplitWidth: 640) {
                // Left Pane — Executive Briefing & Bucket Rail
                ScrollView {
                    VStack(spacing: 14) {
                        GuestSyncBanner(model: model, compactContext: "tasks, schedule, and research library")
                        briefingHeroCard
                        if let focus = model.activeFocusSession {
                            focusTimerBanner(focus)
                        }
                        duoBucketRail

                        if bucket == .tasks {
                            overdueRescueBar
                        }
                        if bucket == .research && !filteredItems.isEmpty {
                            researchLibraryBar
                        }
                        if bucket == .done {
                            clearCompletedBar
                        }
                    }
                    .padding(.leading, 16)
                    .padding(.trailing, 8)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
            } secondary: {
                // Right Pane — Active Bucket Workspace
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        duoBucketHeader

                        recentArtifactsShelfSection

                        if bucket == .review && !filteredItems.isEmpty {
                            batchApproveBar
                        }

                        if bucket == .tasks {
                            taskFilterStrip
                        }

                        if !activeBucketTags.isEmpty && (bucket != .tasks || showTaskTags || selectedTag != nil) {
                            tagFilterStrip
                        }

                        bucketContentList
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 8)
                    .padding(.trailing, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
            } compact: {
                ScrollView {
                    VStack(spacing: 16) {
                        GuestSyncBanner(model: model, compactContext: "tasks, schedule, and research library")
                        briefingHeroCard
                        if let focus = model.activeFocusSession {
                            focusTimerBanner(focus)
                        }
                        bucketPicker

                        recentArtifactsShelfSection

                        if bucket == .review && !filteredItems.isEmpty {
                            batchApproveBar
                        }

                        if bucket == .tasks {
                            taskFilterStrip
                            overdueRescueBar
                        }

                        if !activeBucketTags.isEmpty && (bucket != .tasks || showTaskTags || selectedTag != nil) {
                            tagFilterStrip
                        }

                        if bucket == .done {
                            clearCompletedBar
                        }

                        if bucket == .research && !filteredItems.isEmpty {
                            researchLibraryBar
                        }

                        bucketContentList
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle("Today")
            .onChange(of: model.requestedTodayBucket, initial: true) { _, requested in
                guard let requested else { return }
                switch requested {
                case "review": bucket = .review
                case "tasks": bucket = .tasks
                case "events", "schedule": bucket = .events
                case "research": bucket = .research
                case "done": bucket = .done
                default: break
                }
                model.requestedTodayBucket = nil
            }
            .searchable(text: $searchQuery, prompt: "Search tasks, events, research")
            .refreshable {
                await model.checkCloudHealthAndSync(forceIfInFlight: true)
                await model.refreshAppleReminders(promptIfNeeded: false, force: true)
            }
            .task {
                await model.refreshAppleReminders(promptIfNeeded: false)
            }
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        MeekerHaptics.lightTap()
                        showImportSourceSheet = true
                    } label: {
                        Image(systemName: "doc.badge.plus")
                            .foregroundStyle(MeekerTheme.cobalt)
                    }
                    .accessibilityLabel("Import Source")
                    .help("Import Source")

                    Button {
                        showingQuickAdd = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .foregroundStyle(MeekerTheme.amber)
                    }
                    .accessibilityLabel("Quick add item")
                }
            }
            .confirmationDialog(
                "Archive Completed Tasks?",
                isPresented: $confirmClearCompleted,
                titleVisibility: .visible
            ) {
                Button("Archive Completed", role: .destructive) {
                    _ = model.archiveCompletedTasks()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Completed tasks will be cleared from the Done bucket. Your archived voice sessions in Memory remain untouched.")
            }
            .sheet(item: $editingItem) { item in
                EditActionSheet(item: item, onSave: { edited in
                    model.saveEditedAction(edited)
                }, onDelete: {
                    model.dismissAction(item)
                })
            }
            .sheet(item: $editingReminder) { reminder in
                EditAppleReminderSheet(
                    reminder: reminder,
                    lists: model.appleReminderLists,
                    onSave: { title, notes, dueDate, priority, listId in
                        Task {
                            await model.updateAppleReminder(
                                reminder,
                                title: title,
                                notes: notes,
                                dueDate: dueDate,
                                priority: priority,
                                listId: listId
                            )
                        }
                    },
                    onDelete: {
                        Task { await model.deleteAppleReminder(reminder) }
                    }
                )
            }
            .sheet(item: Binding(
                get: { exportedShareURL.map { IdentifiableURL(url: $0) } },
                set: { if $0 == nil { exportedShareURL = nil } }
            )) { identifiable in
                PDFActivityShareSheet(url: identifiable.url)
            }
            .sheet(isPresented: $showImportSourceSheet, onDismiss: {
                if let imported = pendingImportedResearchItem {
                    pendingImportedResearchItem = nil
                    openWorkspace(for: imported, initialLaunch: .defaultTab)
                }
            }) {
                ImportSourceSheet(
                    model: model,
                    onImportedNewItem: { newItem in
                        bucket = .research
                        pendingImportedResearchItem = newItem
                        showImportSourceSheet = false
                    }
                )
            }
            .sheet(item: $workspaceSheetRequest) { req in
                ResearchReportSheet(item: req.item, initialLaunch: req.initialLaunch) { depth in
                    await model.rerunResearch(req.item, depth: depth)
                }
                .environment(model)
            }
            .sheet(isPresented: $showingQuickAdd, onDismiss: {
                if openImportSourceAfterQuickAdd {
                    openImportSourceAfterQuickAdd = false
                    showImportSourceSheet = true
                }
            }) {
                QuickAddActionSheet(
                    initialKind: bucket == .research ? .searchQuery : (bucket == .events ? .calendarEvent : .task),
                    reminderLists: model.appleRemindersAuthorized ? model.appleReminderLists : [],
                    defaultReminderListId: (reminderListScope != "today" && reminderListScope != "all") ? reminderListScope : nil,
                    defaultInfographicOrientation: model.preferences.defaultInfographicOrientation,
                    defaultVideoMode: model.preferences.defaultVideoMode ?? .explainer,
                    defaultVideoAspectRatio: model.preferences.defaultVideoAspectRatio ?? .landscape,
                    onOpenImportSource: {
                        openImportSourceAfterQuickAdd = true
                    }
                ) { kind, title, notes, dueDate, start, end, allDay, approveNow, priority, tags, directAppleListId, researchOutput, infographicOrientation, videoMode, videoAspectRatio in
                    Task {
                        if kind == .searchQuery && researchOutput == .video {
                            bucket = .research
                            do {
                                let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
                                _ = try await model.startStandaloneVideo(
                                    query: title,
                                    mode: videoMode,
                                    aspectRatio: videoAspectRatio,
                                    burnCaptions: model.preferences.defaultVideoBurnCaptions ?? false,
                                    visualTheme: model.preferences.defaultVideoThemeId,
                                    instructions: (trimmedNotes?.isEmpty == false) ? trimmedNotes : nil
                                )
                            } catch {
                                model.showToast("Video Overview failed: \(error.localizedDescription)")
                            }
                        } else if kind == .searchQuery && researchOutput == .infographic {
                            bucket = .research
                            do {
                                let trimmedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines)
                                _ = try await model.startStandaloneInfographic(
                                    query: title,
                                    orientation: infographicOrientation,
                                    instructions: (trimmedNotes?.isEmpty == false) ? trimmedNotes : nil
                                )
                            } catch {
                                model.showToast("Infographic failed: \(error.localizedDescription)")
                            }
                        } else if kind == .searchQuery && researchOutput == .sheet {
                            bucket = .research
                            do {
                                _ = try await model.startStandaloneGoogleSheet(query: title)
                            } catch {
                                model.showToast("Google Sheet failed: \(error.localizedDescription)")
                            }
                        } else if kind == .task, let directAppleListId, !directAppleListId.isEmpty {
                            await model.createAppleReminder(
                                title: title,
                                notes: notes ?? "",
                                dueDate: dueDate,
                                priority: priority ?? .normal,
                                listId: directAppleListId
                            )
                        } else {
                            await model.addManualAction(
                                kind: kind,
                                title: title,
                                notes: notes,
                                dueDate: dueDate,
                                start: start,
                                end: end,
                                allDay: allDay,
                                approveImmediately: approveNow,
                                priority: priority,
                                tags: tags
                            )
                        }
                    }
                }
            }
        }
    }

    private func openWorkspace(for item: ActionItem, initialLaunch: ProjectWorkspaceInitialLaunch) {
        if case .openArtifact(let artifact) = initialLaunch {
            model.recordArtifactOpened(artifact)
        }
        workspaceSheetRequest = WorkspaceSheetRequest(item: item, initialLaunch: initialLaunch)
    }

    @ViewBuilder
    private var recentArtifactsShelfSection: some View {
        let recentArtifacts = model.recentUnifiedArtifacts(limit: 8)
        if !recentArtifacts.isEmpty && searchQuery.isEmpty {
            RecentArtifactsShelfView(
                artifacts: recentArtifacts,
                onTapArtifact: { artifact in
                    model.recordArtifactOpened(artifact)
                    if let item = model.actionItem(
                        forReportId: artifact.reportId,
                        fallbackActionItemId: artifact.actionItemId
                    ) {
                        workspaceSheetRequest = WorkspaceSheetRequest(
                            item: item,
                            initialLaunch: .openArtifact(artifact)
                        )
                    }
                },
                loadThumbnail: { reportId, assetId in
                    await model.loadUnifiedArtifactThumbnail(
                        reportId: reportId,
                        assetId: assetId,
                        inferredFrom: recentArtifacts
                    )
                }
            )
        }
    }

    @ViewBuilder
    private var bucketContentList: some View {
        let displayedReminders = filteredAppleReminders
        if filteredItems.isEmpty && displayedReminders.isEmpty {
            ContentUnavailableView(
                searchQuery.isEmpty ? emptyTitle : "No matching items",
                systemImage: searchQuery.isEmpty ? emptyIcon : "magnifyingglass",
                description: Text(searchQuery.isEmpty ? "Captured thoughts from your Voice Studio, Siri, or Widgets appear here." : "Try a different keyword or switch buckets.")
            )
            .frame(maxWidth: .infinity)
            .padding(.top, 24)
        } else if bucket == .events {
            let sections = ScheduleConflictEngine.groupAgendaByDay(events: filteredItems)
            HStack {
                Label("\(filteredItems.count) scheduled event\(filteredItems.count == 1 ? "" : "s")", systemImage: "calendar")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    MeekerHaptics.lightTap()
                    if let url = try? ICSExporter.writeTemporaryICSFile(events: filteredItems, filenameStem: "Meeker-Schedule") {
                        exportedShareURL = url
                    }
                } label: {
                    Label("Export .ics", systemImage: "square.and.arrow.up")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(MeekerTheme.cobalt.opacity(0.14), in: Capsule())
                        .foregroundStyle(MeekerTheme.cobalt)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Export full schedule as .ics calendar file")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            LazyVStack(alignment: .leading, spacing: 16) {
                ForEach(sections) { section in
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text(section.title)
                                .font(.subheadline.weight(.bold))
                            Spacer()
                            Text("\(section.events.count) event\(section.events.count == 1 ? "" : "s")")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }

                        if !section.freeGaps.isEmpty {
                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 6) {
                                    ForEach(section.freeGaps.prefix(4)) { gap in
                                        PillBadge(gap.label, systemImage: "sparkles", color: MeekerTheme.sage)
                                    }
                                }
                            }
                        }

                        ForEach(section.events) { item in
                            ActionItemCard(
                                item: item,
                                onApprove: { Task { await model.approveAction(item) } },
                                onToggleComplete: { Task { await model.toggleTaskCompleted(item) } },
                                onUndo: { Task { await model.undoAction(item) } },
                                onEdit: { editingItem = item },
                                onPin: { model.togglePinAction(item) },
                                onDismiss: { model.dismissAction(item) },
                                onResolveConflict: { model.moveEventToNextFreeSlot(item) },
                                onRerunResearch: { depth in await model.rerunResearch(item, depth: depth) },
                                onSnooze: { model.snoozeTask(item) },
                                onSnoozeDays: { days in model.snoozeTask(item, byDays: days) },
                                onSnoozeNextMonday: { model.snoozeTaskToNextMonday(item) },
                                onDuplicate: { model.duplicateAction(item) },
                                onConvertKind: { model.convertActionKind(item) },
                                onStartFocus: { model.startFocusSession(for: item) },
                                onInspectResearch: { target in
                                    openWorkspace(for: target, initialLaunch: .defaultTab)
                                },
                                onOpenWorkspace: { launch in
                                    openWorkspace(for: item, initialLaunch: launch)
                                }
                            )
                        }
                    }
                }
            }
        } else {
            LazyVStack(spacing: 12) {
                ForEach(filteredItems) { item in
                    ActionItemCard(
                        item: item,
                        onApprove: { Task { await model.approveAction(item) } },
                        onToggleComplete: { Task { await model.toggleTaskCompleted(item) } },
                        onUndo: { Task { await model.undoAction(item) } },
                        onEdit: { editingItem = item },
                        onPin: { model.togglePinAction(item) },
                        onDismiss: { model.dismissAction(item) },
                        onResolveConflict: { model.moveEventToNextFreeSlot(item) },
                        onRerunResearch: { depth in await model.rerunResearch(item, depth: depth) },
                        onSnooze: { model.snoozeTask(item) },
                        onSnoozeDays: { days in model.snoozeTask(item, byDays: days) },
                        onSnoozeNextMonday: { model.snoozeTaskToNextMonday(item) },
                        onDuplicate: { model.duplicateAction(item) },
                        onConvertKind: { model.convertActionKind(item) },
                        onStartFocus: { model.startFocusSession(for: item) },
                        onInspectResearch: { target in
                            openWorkspace(for: target, initialLaunch: .defaultTab)
                        },
                        onOpenWorkspace: { launch in
                            openWorkspace(for: item, initialLaunch: launch)
                        }
                    )
                }

                if bucket == .tasks && !displayedReminders.isEmpty {
                    HStack(spacing: 6) {
                        Image(systemName: "apple.logo")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                        Text("APPLE REMINDERS · \(reminderScopeLabel.uppercased())")
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.9)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(displayedReminders.count)")
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.top, filteredItems.isEmpty ? 2 : 8)
                    .padding(.horizontal, 4)

                    ForEach(displayedReminders) { reminder in
                        AppleReminderRowCard(
                            reminder: reminder,
                            availableLists: model.appleReminderLists,
                            onToggleComplete: { Task { await model.toggleAppleReminderCompleted(reminder) } },
                            onEdit: { editingReminder = reminder },
                            onSnoozeDays: { days in Task { await model.snoozeAppleReminder(reminder, byDays: days) } },
                            onSnoozeNextMonday: { Task { await model.snoozeAppleReminderToNextMonday(reminder) } },
                            onMoveToList: { targetList in
                                Task {
                                    await model.updateAppleReminder(
                                        reminder,
                                        title: reminder.title,
                                        notes: reminder.notes,
                                        dueDate: reminder.dueDate,
                                        priority: reminder.priority,
                                        listId: targetList.id
                                    )
                                }
                            },
                            onDelete: { Task { await model.deleteAppleReminder(reminder) } }
                        )
                    }
                }
            }
        }
    }

    private var duoBucketRail: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("WORKSPACES")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(1.0)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(visibleActions.count) total")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 4)

            VStack(spacing: 6) {
                ForEach(Bucket.allCases) { b in
                    let isSelected = bucket == b
                    let count = badgeCount(for: b)
                    Button {
                        MeekerHaptics.lightTap()
                        withAnimation(reduceMotion ? nil : .snappy) {
                            bucket = b
                            if let tag = selectedTag,
                               !ActionSyncMerger.extractActiveTags(from: rawItems(for: b)).contains(where: { $0.tag == tag }) {
                                selectedTag = nil
                            }
                        }
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: b.iconName)
                                .font(.subheadline.weight(.semibold))
                                .frame(width: 20)
                                .foregroundStyle(isSelected ? .white : MeekerTheme.amber)
                            Text(b.rawValue)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(isSelected ? .white : .primary)
                                .lineLimit(1)
                            Spacer(minLength: 6)
                            Text("\(count)")
                                .font(.caption.monospacedDigit().weight(.bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    isSelected ? .white.opacity(0.24) : Color.primary.opacity(0.07),
                                    in: Capsule()
                                )
                                .foregroundStyle(isSelected ? .white : (count > 0 ? .primary : .secondary))
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            isSelected ? MeekerTheme.amber : Color.primary.opacity(0.035),
                            in: Capsule()
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(b.rawValue), \(count) item\(count == 1 ? "" : "s")")
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var duoBucketHeader: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: bucket.iconName)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(MeekerTheme.amber)
                .frame(width: 28, height: 28)
                .background(MeekerTheme.amber.opacity(0.14), in: Circle())

            Text(bucket.rawValue)
                .font(.title3.weight(.bold))
                .foregroundStyle(.primary)

            let displayedTotal = filteredItems.count + filteredAppleReminders.count
            Text("\(displayedTotal) item\(displayedTotal == 1 ? "" : "s")")
                .font(.caption.monospacedDigit().weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.07), in: Capsule())
                .foregroundStyle(.secondary)

            Spacer()

            if !searchQuery.isEmpty || selectedTag != nil || (bucket == .tasks && taskFilter != .all) {
                Label("Filtered", systemImage: "line.3.horizontal.decrease.circle.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(MeekerTheme.cobalt)
            }
        }
        .padding(.horizontal, 2)
        .padding(.top, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(bucket.rawValue), \(filteredItems.count) item\(filteredItems.count == 1 ? "" : "s")")
    }

    private var briefingHeroCard: some View {
        let briefing = model.dailyBriefing ?? DailyBriefing()
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(briefing.greeting.uppercased())
                    .font(.caption2.weight(.bold))
                    .tracking(1.1)
                    .foregroundStyle(MeekerTheme.warmGold)
                    .lineLimit(1)
                    .minimumScaleFactor(0.78)
                Spacer()
                let reviewCount = rawItems(for: .review).count
                if reviewCount > 0 {
                    Text("\(reviewCount) to review")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.white.opacity(0.14), in: Capsule())
                        .foregroundStyle(.white)
                }
                let audioPlayer = AudioBriefPlayer.shared
                let speakingBrief = audioPlayer.isActive(id: "daily-briefing")
                Button {
                    MeekerHaptics.lightTap()
                    model.toggleSpeakBriefing(briefing)
                } label: {
                    HStack(spacing: 4) {
                        if speakingBrief && audioPlayer.isLoading {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.white)
                        } else {
                            Image(systemName: speakingBrief ? "stop.fill" : "speaker.wave.2.fill")
                                .font(.caption2.weight(.bold))
                        }
                        Text(speakingBrief ? "Stop" : "Listen")
                            .font(.caption2.weight(.bold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(speakingBrief ? MeekerTheme.amber : .white.opacity(0.16), in: Capsule())
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(speakingBrief ? "Stop reading daily briefing" : "Listen to daily briefing with Gemini TTS")
                Button {
                    guard !refreshingBriefing else { return }
                    MeekerHaptics.lightTap()
                    refreshingBriefing = true
                    Task {
                        await model.refreshBriefing()
                        refreshingBriefing = false
                    }
                } label: {
                    if refreshingBriefing {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.white)
                            .frame(width: 24, height: 24)
                    } else {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 24, height: 24)
                            .background(.white.opacity(0.12), in: Circle())
                    }
                }
                .buttonStyle(.plain)
                .disabled(refreshingBriefing)
                .accessibilityLabel("Refresh daily briefing")
            }

            Text(briefing.headline)
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)

            if !briefing.focusBullets.isEmpty {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(briefing.focusBullets.prefix(4), id: \.self) { bullet in
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "sparkle")
                                .font(.caption2)
                                .foregroundStyle(MeekerTheme.warmGold)
                                .padding(.top, 2)
                            Text(bullet)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.88))
                        }
                    }
                }
            }

            if !briefing.conflicts.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(briefing.conflicts) { conflict in
                        Label("Conflict: \(conflict.proposedTitle) overlaps \(conflict.conflictingTitle)", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(MeekerTheme.warmGold)
                    }
                }
                .padding(.top, 4)
            }

            let progress = taskProgressStats
            if progress.total > 0 {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("\(progress.completed) of \(progress.total) tasks done")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.84))
                        Spacer()
                        Text("\(Int((progress.fraction * 100).rounded()))%")
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(MeekerTheme.warmGold)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule()
                                .fill(.white.opacity(0.18))
                                .frame(height: 6)
                            Capsule()
                                .fill(progress.fraction >= 1.0 ? MeekerTheme.sage : MeekerTheme.warmGold)
                                .frame(width: max(progress.completed > 0 ? 10 : 0, geo.size.width * progress.fraction), height: 6)
                        }
                    }
                    .frame(height: 6)
                }
                .padding(.top, 4)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.heroGradient, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func focusTimerBanner(_ focus: FocusSessionState) -> some View {
        TimelineView(.periodic(from: .now, by: 1)) { ctx in
            let remaining = focus.formattedRemaining(at: ctx.date)
            let progress = focus.progress(at: ctx.date)
            let finished = focus.isFinished(at: ctx.date)

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: finished ? "checkmark.seal.fill" : "timer")
                        .foregroundStyle(finished ? MeekerTheme.sage : MeekerTheme.amber)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(finished ? "FOCUS COMPLETE" : (focus.isPaused ? "FOCUS PAUSED" : "FOCUS SPRINT"))
                            .font(.system(size: 10, weight: .bold))
                            .tracking(0.9)
                            .foregroundStyle(finished ? MeekerTheme.sage : MeekerTheme.amber)
                        Text(focus.itemTitle)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    Spacer()
                    Text(remaining)
                        .font(.title3.monospacedDigit().weight(.bold))
                        .foregroundStyle(finished ? MeekerTheme.sage : .primary)
                }

                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                            .frame(height: 6)
                        Capsule()
                            .fill(finished ? MeekerTheme.sage : MeekerTheme.amber)
                            .frame(width: max(8, geo.size.width * progress), height: 6)
                    }
                }
                .frame(height: 6)

                HStack(spacing: 8) {
                    if !finished {
                        Button {
                            model.toggleFocusPause()
                        } label: {
                            Label(focus.isPaused ? "Resume" : "Pause", systemImage: focus.isPaused ? "play.fill" : "pause.fill")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                        .buttonStyle(.plain)

                        Button {
                            model.extendFocusSession(minutes: 5)
                        } label: {
                            Text("+5m")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.primary.opacity(0.08), in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        Task { await model.completeFocusedTask() }
                    } label: {
                        Label("Complete Task", systemImage: "checkmark.circle.fill")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(MeekerTheme.sage, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        model.endFocusSession()
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.secondary)
                            .padding(6)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("End focus timer")
                }
            }
            .padding(14)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke((finished ? MeekerTheme.sage : MeekerTheme.amber).opacity(0.35), lineWidth: 1)
            )
        }
    }

    private var bucketPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Bucket.allCases) { b in
                    let isSelected = bucket == b
                    let count = badgeCount(for: b)
                    Button {
                        MeekerHaptics.lightTap()
                        withAnimation(reduceMotion ? nil : .snappy) {
                            bucket = b
                            if let tag = selectedTag,
                               !ActionSyncMerger.extractActiveTags(from: rawItems(for: b)).contains(where: { $0.tag == tag }) {
                                selectedTag = nil
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(b.rawValue)
                            if count > 0 {
                                Text("\(count)")
                                    .font(.caption2.monospacedDigit().weight(.bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 1)
                                    .background(isSelected ? .white.opacity(0.24) : Color.primary.opacity(0.08), in: Capsule())
                            }
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(isSelected ? MeekerTheme.amber : MeekerTheme.cardBackground, in: Capsule())
                        .foregroundStyle(isSelected ? .white : .primary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(b.rawValue), \(count) item\(count == 1 ? "" : "s")")
                }
            }
        }
    }

    private var taskFilterStrip: some View {
        let todayYMD = DateFormatting.ymdString()
        let openTasks = rawItems(for: .tasks)
        let overdueCount = openTasks.filter { ($0.dueDate.map { String($0.prefix(10)) < todayYMD }) ?? false }.count
        let priorityCount = openTasks.filter { $0.effectivePriority >= .high }.count

        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(TaskQuickFilter.allCases) { f in
                    let active = taskFilter == f
                    let badgeCount: Int = {
                        switch f {
                        case .all: return openTasks.count
                        case .priority: return priorityCount
                        case .overdue: return overdueCount
                        }
                    }()
                    let tint: Color = f == .overdue ? MeekerTheme.coral : f == .priority ? MeekerTheme.amber : MeekerTheme.cobalt
                    Button {
                        MeekerHaptics.lightTap()
                        withAnimation(reduceMotion ? nil : .snappy) { taskFilter = f }
                    } label: {
                        HStack(spacing: 5) {
                            Text(f.rawValue)
                            if badgeCount > 0 {
                                Text("\(badgeCount)")
                                    .font(.system(size: 10, weight: .bold).monospacedDigit())
                            }
                        }
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(active ? tint : tint.opacity(0.12), in: Capsule())
                        .foregroundStyle(active ? .white : tint)
                    }
                    .buttonStyle(.plain)
                }

                Menu {
                    ForEach(TaskSortOrder.allCases) { order in
                        Button {
                            MeekerHaptics.lightTap()
                            taskSortOrder = order
                        } label: {
                            Label(
                                order.rawValue,
                                systemImage: taskSortOrder == order ? "checkmark" : order.iconName
                            )
                        }
                    }
                } label: {
                    Label(taskSortOrder.rawValue, systemImage: "arrow.up.arrow.down")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                        .foregroundStyle(.primary)
                }
                .accessibilityLabel("Sort tasks, currently \(taskSortOrder.rawValue)")

                if model.preferences.syncAppleReminders {
                    if !model.appleRemindersAuthorized {
                        Button {
                            MeekerHaptics.lightTap()
                            Task { await model.requestAppleRemindersAccess() }
                        } label: {
                            Label("Connect Reminders", systemImage: "apple.logo")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(MeekerTheme.amber.opacity(0.14), in: Capsule())
                                .foregroundStyle(MeekerTheme.amber)
                        }
                        .buttonStyle(.plain)
                    } else if model.preferences.showAppleRemindersInToday {
                        Menu {
                            Button {
                                MeekerHaptics.lightTap()
                                reminderListScope = "today"
                            } label: {
                                Label(
                                    "Today · Default (\(todayAppleRemindersCount))",
                                    systemImage: reminderListScope == "today" ? "checkmark" : "sun.max"
                                )
                            }
                            Button {
                                MeekerHaptics.lightTap()
                                reminderListScope = "all"
                            } label: {
                                Label(
                                    "All Lists (\(model.unlinkedAppleReminders.count))",
                                    systemImage: reminderListScope == "all" ? "checkmark" : "tray.2"
                                )
                            }
                            if !model.appleReminderLists.isEmpty {
                                Divider()
                                ForEach(model.appleReminderLists) { list in
                                    Button {
                                        MeekerHaptics.lightTap()
                                        reminderListScope = list.id
                                    } label: {
                                        Label(
                                            "\(list.title) (\(list.openCount))",
                                            systemImage: reminderListScope == list.id ? "checkmark" : "list.bullet"
                                        )
                                    }
                                }
                            }
                            Divider()
                            Button {
                                model.updatePreferences { $0.showAppleRemindersInToday = false }
                            } label: {
                                Label("Hide Apple Reminders", systemImage: "eye.slash")
                            }
                        } label: {
                            let isCustomList = reminderListScope != "today"
                            HStack(spacing: 4) {
                                Image(systemName: "apple.logo")
                                Text(reminderScopeLabel)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 9, weight: .bold))
                            }
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                isCustomList ? MeekerTheme.amber : MeekerTheme.sage.opacity(0.14),
                                in: Capsule()
                            )
                            .foregroundStyle(isCustomList ? .white : MeekerTheme.sage)
                        }
                        .accessibilityLabel("Apple Reminders list filter, currently \(reminderScopeLabel)")
                    } else {
                        Button {
                            MeekerHaptics.lightTap()
                            model.updatePreferences { $0.showAppleRemindersInToday = true }
                        } label: {
                            Label("Show Reminders", systemImage: "apple.logo")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(Color.primary.opacity(0.07), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                if !activeBucketTags.isEmpty {
                    let tagsOpen = showTaskTags || selectedTag != nil
                    Button {
                        MeekerHaptics.lightTap()
                        withAnimation(reduceMotion ? nil : .snappy) {
                            showTaskTags.toggle()
                        }
                    } label: {
                        Label(selectedTag.map { "#\($0)" } ?? "Tags", systemImage: "number")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(tagsOpen ? MeekerTheme.cobalt : MeekerTheme.cobalt.opacity(0.12), in: Capsule())
                            .foregroundStyle(tagsOpen ? .white : MeekerTheme.cobalt)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tagsOpen ? "Hide task tag filters" : "Show task tag filters")
                }
            }
        }
    }

    private var tagFilterStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                if selectedTag != nil {
                    Button {
                        MeekerHaptics.lightTap()
                        selectedTag = nil
                    } label: {
                        Label("Clear tag", systemImage: "xmark.circle.fill")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.secondary.opacity(0.14), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                }
                ForEach(activeBucketTags) { entry in
                    let active = selectedTag == entry.tag
                    Button {
                        MeekerHaptics.lightTap()
                        selectedTag = active ? nil : entry.tag
                    } label: {
                        HStack(spacing: 4) {
                            Text("#\(entry.tag)")
                            Text("\(entry.count)")
                                .font(.system(size: 10, weight: .bold).monospacedDigit())
                                .opacity(0.75)
                        }
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(active ? MeekerTheme.cobalt : MeekerTheme.cobalt.opacity(0.11), in: Capsule())
                        .foregroundStyle(active ? .white : MeekerTheme.cobalt)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Filter by tag \(entry.tag), \(entry.count) item\(entry.count == 1 ? "" : "s")")
                }
            }
        }
    }

    @ViewBuilder
    private var overdueRescueBar: some View {
        let todayYMD = DateFormatting.ymdString()
        let overdueCount = rawItems(for: .tasks).filter { ($0.dueDate.map { String($0.prefix(10)) < todayYMD }) ?? false }.count
        if overdueCount > 0 {
            HStack(spacing: 10) {
                Label("\(overdueCount) overdue task\(overdueCount == 1 ? "" : "s")", systemImage: "exclamationmark.circle.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MeekerTheme.coral)
                Spacer()
                Button {
                    _ = model.snoozeAllOverdueTasks()
                } label: {
                    Label("Move to Tomorrow", systemImage: "arrow.uturn.right")
                        .font(.caption2.weight(.bold))
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(MeekerTheme.coral, in: Capsule())
                        .foregroundStyle(.white)
                }
                .fixedSize(horizontal: true, vertical: false)
                .buttonStyle(.plain)
                .accessibilityLabel("Reschedule all \(overdueCount) overdue tasks to tomorrow")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(MeekerTheme.coral.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(MeekerTheme.coral.opacity(0.25), lineWidth: 1)
            )
        }
    }

    private var researchLibraryBar: some View {
        let itemsSnapshot = filteredItems
        let answeredCount = itemsSnapshot.filter {
            !($0.condensedAnswer ?? "").isEmpty || !($0.detailedAnswer ?? "").isEmpty
        }.count
        let uniqueSourcesCount = Set(itemsSnapshot.flatMap { ($0.sources ?? []).map(\.uri) }).count

        return HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Label("Research Library", systemImage: "books.vertical.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.amber)
                Text("\(answeredCount)/\(itemsSnapshot.count) answered · \(uniqueSourcesCount) source\(uniqueSourcesCount == 1 ? "" : "s")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button {
                MeekerHaptics.lightTap()
                let compendium = ResearchMarkdownHTMLConverter.formatResearchCompendium(items: itemsSnapshot)
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("Meeker-Research-Library.md")
                if (try? compendium.write(to: url, atomically: true, encoding: .utf8)) != nil {
                    exportedShareURL = url
                }
            } label: {
                Label("Export All (MD)", systemImage: "square.and.arrow.up")
                    .font(.caption2.weight(.bold))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(MeekerTheme.amber.opacity(0.16), in: Capsule())
                    .foregroundStyle(MeekerTheme.amber)
            }
            .fixedSize(horizontal: true, vertical: false)
            .buttonStyle(.plain)
            .accessibilityLabel("Export all \(itemsSnapshot.count) research reports as Markdown")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(MeekerTheme.amber.opacity(0.24), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var clearCompletedBar: some View {
        let completedCount = model.actionItems.filter { $0.kind == .task && $0.status == .completed }.count
        if completedCount > 0 {
            HStack(spacing: 10) {
                Label("\(completedCount) completed task\(completedCount == 1 ? "" : "s")", systemImage: "checkmark.seal.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MeekerTheme.sage)
                Spacer()
                Button {
                    confirmClearCompleted = true
                } label: {
                    Label("Archive Done", systemImage: "archivebox")
                        .font(.caption2.weight(.bold))
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.08), in: Capsule())
                        .foregroundStyle(.primary)
                }
                .fixedSize(horizontal: true, vertical: false)
                .buttonStyle(.plain)
                .accessibilityLabel("Archive all \(completedCount) completed tasks")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }

    private var emptyTitle: String {
        switch bucket {
        case .review: return "Nothing waiting for review"
        case .tasks: return "No open tasks"
        case .events: return "No upcoming events"
        case .research: return "No research queries"
        case .done: return "Nothing completed yet"
        }
    }

    private var batchApproveBar: some View {
        HStack {
            Label("\(filteredItems.count) pending approval", systemImage: "tray.full.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Spacer()
            Button {
                guard !isBatchApproving else { return }
                isBatchApproving = true
                Task {
                    _ = await model.approveAllPending()
                    isBatchApproving = false
                }
            } label: {
                if isBatchApproving {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Label("Approve All", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.bold))
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(MeekerTheme.amber)
            .controlSize(.small)
            .disabled(isBatchApproving)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var emptyIcon: String {
        switch bucket {
        case .review: return "checkmark.seal"
        case .tasks: return "checklist"
        case .events: return "calendar"
        case .research: return "magnifyingglass"
        case .done: return "sparkles"
        }
    }
}

private enum QuickResearchOutput: String, CaseIterable, Identifiable {
    case brief = "Brief"
    case sheet = "Sheet"
    case infographic = "Infographic"
    case video = "Video"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .brief: return "Research Brief"
        case .sheet: return "Google Sheet"
        case .infographic: return "Infographic"
        case .video: return "Video Overview"
        }
    }
}

private struct QuickAddActionSheet: View {
    @Environment(\.dismiss) private var dismiss
    let reminderLists: [AppleReminderList]
    @State private var kind: ActionItemKind
    @State private var title: String = ""
    @State private var notes: String = ""
    @State private var includeDueDate: Bool = true
    @State private var dueDate: Date = Date()
    @State private var eventStart: Date = Calendar.current.date(byAdding: .hour, value: 1, to: Date()) ?? Date()
    @State private var durationMinutes: Int = 30
    @State private var allDay: Bool = false
    @State private var approveImmediately: Bool = true
    @State private var researchOutput: QuickResearchOutput = .brief
    @State private var infographicOrientation: InfographicOrientation
    @State private var videoMode: VideoProductionMode
    @State private var videoAspectRatio: VideoAspectRatio
    @State private var directAppleListId: String

    let onOpenImportSource: (() -> Void)?
    let onSave: (ActionItemKind, String, String?, String?, String?, String?, Bool, Bool, ActionPriority?, [String]?, String?, QuickResearchOutput, InfographicOrientation, VideoProductionMode, VideoAspectRatio) -> Void

    init(
        initialKind: ActionItemKind = .task,
        reminderLists: [AppleReminderList] = [],
        defaultReminderListId: String? = nil,
        defaultInfographicOrientation: InfographicOrientation = .portrait,
        defaultVideoMode: VideoProductionMode = .explainer,
        defaultVideoAspectRatio: VideoAspectRatio = .landscape,
        onOpenImportSource: (() -> Void)? = nil,
        onSave: @escaping (ActionItemKind, String, String?, String?, String?, String?, Bool, Bool, ActionPriority?, [String]?, String?, QuickResearchOutput, InfographicOrientation, VideoProductionMode, VideoAspectRatio) -> Void
    ) {
        self.reminderLists = reminderLists
        self.onOpenImportSource = onOpenImportSource
        self.onSave = onSave
        _kind = State(initialValue: initialKind)
        _directAppleListId = State(initialValue: defaultReminderListId ?? "")
        _infographicOrientation = State(initialValue: defaultInfographicOrientation)
        _videoMode = State(initialValue: defaultVideoMode)
        _videoAspectRatio = State(initialValue: defaultVideoAspectRatio)
    }

    private var smartParsed: ParsedQuickAdd {
        NaturalDateQuickParser.parse(title)
    }

    private var titlePlaceholder: String {
        guard kind == .searchQuery else {
            return "e.g. Pay rent tomorrow #home !urgent"
        }
        switch researchOutput {
        case .brief: return "Question to research"
        case .sheet: return "Topic or dataset for Google Sheet"
        case .infographic: return "Topic for grounded infographic"
        case .video: return "Topic for narrated Video Overview"
        }
    }

    private var notesPlaceholder: String {
        if kind == .searchQuery && researchOutput == .infographic {
            return "Visual direction or focus (optional)"
        }
        if kind == .searchQuery && researchOutput == .video {
            return "Script direction, tone, or focus (optional)"
        }
        return "Notes (optional)"
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Type") {
                    Picker("Action Kind", selection: $kind) {
                        Text("Task").tag(ActionItemKind.task)
                        Text("Event").tag(ActionItemKind.calendarEvent)
                        Text("Research").tag(ActionItemKind.searchQuery)
                    }
                    .pickerStyle(.segmented)

                    if kind == .searchQuery, let onOpenImportSource {
                        Button {
                            MeekerHaptics.lightTap()
                            onOpenImportSource()
                            dismiss()
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "doc.badge.plus")
                                    .foregroundStyle(MeekerTheme.cobalt)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Import Source Instead")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text("URL, YouTube, PDF, photo, or pasted notes")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                        .buttonStyle(.plain)
                    }
                }

                Section {
                    TextField(titlePlaceholder, text: $title)
                    if kind != .searchQuery && smartParsed.hasDetectedTokens {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                if let prio = smartParsed.priority {
                                    PillBadge(prio.displayName, systemImage: prio == .urgent ? "flame.fill" : "exclamationmark", color: prio == .urgent ? MeekerTheme.coral : MeekerTheme.amber)
                                }
                                if let start = smartParsed.eventStart {
                                    PillBadge(DateFormatting.shortEventString(start), systemImage: "clock.fill", color: MeekerTheme.cobalt)
                                } else if let due = smartParsed.dueDate {
                                    PillBadge(DateFormatting.ymdString(due), systemImage: "calendar", color: MeekerTheme.sage)
                                }
                                if let mins = smartParsed.durationMinutes {
                                    PillBadge("\(mins)m", systemImage: "hourglass", color: MeekerTheme.cobalt)
                                }
                                ForEach(smartParsed.tags, id: \.self) { tag in
                                    PillBadge("#\(tag)", color: MeekerTheme.cobalt)
                                }
                            }
                        }
                    }
                    TextField(notesPlaceholder, text: $notes, axis: .vertical)
                        .lineLimit(2...4)
                } header: {
                    Text("Details")
                } footer: {
                    if kind != .searchQuery {
                        Text("Tip: type shorthand like \"tomorrow\", \"Friday 3pm 45m\", \"#tag\", or \"!urgent\".")
                    }
                }

                if kind == .task {
                    Section("Due Date") {
                        Toggle("Set Due Date", isOn: $includeDueDate)
                        if includeDueDate {
                            DatePicker("Due", selection: $dueDate, displayedComponents: .date)
                        }
                    }

                    if !reminderLists.isEmpty {
                        Section {
                            Picker("Save To", selection: $directAppleListId) {
                                Text("Meeker + Default List").tag("")
                                ForEach(reminderLists) { list in
                                    Text("Apple Reminders · \(list.title)").tag(list.id)
                                }
                            }
                        } footer: {
                            Text("Pick any Apple Reminders list (like a grocery list) to save directly there without cluttering Today.")
                        }
                    }
                } else if kind == .calendarEvent {
                    Section("Schedule") {
                        Toggle("All-day event", isOn: $allDay)
                        DatePicker("Starts", selection: $eventStart, displayedComponents: allDay ? .date : [.date, .hourAndMinute])
                        if !allDay {
                            Picker("Duration", selection: $durationMinutes) {
                                Text("15 min").tag(15)
                                Text("30 min").tag(30)
                                Text("45 min").tag(45)
                                Text("60 min").tag(60)
                                Text("90 min").tag(90)
                            }
                        }
                    }
                } else if kind == .searchQuery {
                    Section {
                        Picker("Deliverable", selection: $researchOutput) {
                            ForEach(QuickResearchOutput.allCases) { output in
                                Text(output.rawValue).tag(output)
                            }
                        }
                        .pickerStyle(.segmented)

                        if researchOutput == .infographic {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("Create Infographic", systemImage: infographicOrientation.iconName)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color(red: 0.42, green: 0.30, blue: 0.84))
                                Picker("Orientation", selection: $infographicOrientation) {
                                    ForEach(InfographicOrientation.allCases) { orient in
                                        Text(orient.displayName).tag(orient)
                                    }
                                }
                                .pickerStyle(.segmented)
                            }
                            .padding(.vertical, 2)
                        } else if researchOutput == .video {
                            VStack(alignment: .leading, spacing: 8) {
                                Label("Video Overview", systemImage: "film.stack")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(Color(red: 0.78, green: 0.22, blue: 0.44))
                                Picker("Mode", selection: $videoMode) {
                                    ForEach(VideoProductionMode.allCases) { mode in
                                        Text(mode.shortName).tag(mode)
                                    }
                                }
                                .pickerStyle(.segmented)
                                Picker("Aspect Ratio", selection: $videoAspectRatio) {
                                    ForEach(VideoAspectRatio.allCases) { ratio in
                                        Text(ratio.displayName).tag(ratio)
                                    }
                                }
                                .pickerStyle(.segmented)
                            }
                            .padding(.vertical, 2)
                        } else if researchOutput == .sheet {
                            Label("Build multi-tab Google Sheet from grounded data", systemImage: "tablecells.fill")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(MeekerTheme.sheetsGreen)
                        }
                    } header: {
                        Text("Studio Deliverable")
                    } footer: {
                        switch researchOutput {
                        case .brief:
                            Text("Runs a grounded Gemini Search brief that you can upgrade to a White Paper, Slides, Sheet, Infographic, or Video Overview.")
                        case .sheet:
                            Text("Researches live facts with Google Search and builds a multi-tab Google Sheet with live formulas.")
                        case .infographic:
                            Text("Researches verified facts with Google Search and renders a publication-grade \(infographicOrientation.displayName) visual.")
                        case .video:
                            Text("Researches verified facts with Google Search and produces a narrated \(videoMode.displayName) \(videoAspectRatio.shortName) MP4 video overview.")
                        }
                    }
                }

                if !(kind == .searchQuery && researchOutput != .brief) {
                    Section {
                        Toggle("Approve & Sync Now", isOn: $approveImmediately)
                    } footer: {
                        Text("Turn off to place this item into your Review queue first.")
                    }
                }
            }
            .navigationTitle("Quick Add")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(kind == .searchQuery && researchOutput != .brief ? "Create" : "Add") {
                        let parsed = kind == .searchQuery ? ParsedQuickAdd(cleanTitle: title) : smartParsed
                        let finalTitle = parsed.cleanTitle
                        let effectiveDue = parsed.dueDate ?? dueDate
                        let dueStr = (includeDueDate || parsed.dueDate != nil) ? DateFormatting.ymdString(effectiveDue) : nil
                        let effectiveStart = parsed.eventStart ?? parsed.dueDate ?? eventStart
                        let effectiveDuration = parsed.durationMinutes ?? durationMinutes
                        let startStr = DateFormatting.localISOString(effectiveStart)
                        let endDate = Calendar.current.date(byAdding: .minute, value: effectiveDuration, to: effectiveStart) ?? effectiveStart
                        let endStr = DateFormatting.localISOString(endDate)
                        onSave(
                            kind,
                            finalTitle,
                            notes,
                            dueStr,
                            startStr,
                            endStr,
                            allDay,
                            approveImmediately,
                            parsed.priority,
                            parsed.tags.isEmpty ? nil : parsed.tags,
                            directAppleListId.isEmpty ? nil : directAppleListId,
                            researchOutput,
                            infographicOrientation,
                            videoMode,
                            videoAspectRatio
                        )
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .fontWeight(.semibold)
                }
            }
        }
    }
}

// MARK: - Native Apple Reminder Row & Edit Sheet

private struct AppleReminderRowCard: View {
    let reminder: AppleReminderItem
    let availableLists: [AppleReminderList]
    let onToggleComplete: () -> Void
    let onEdit: () -> Void
    let onSnoozeDays: (Int) -> Void
    let onSnoozeNextMonday: () -> Void
    let onMoveToList: (AppleReminderList) -> Void
    let onDelete: () -> Void

    private var isOverdue: Bool {
        guard let due = reminder.dueDate, due.count >= 10 else { return false }
        return String(due.prefix(10)) < DateFormatting.ymdString()
    }

    private var listAccent: Color {
        Color(meekerHex: reminder.listColorHex) ?? MeekerTheme.sage
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Button(action: onToggleComplete) {
                    Image(systemName: reminder.isCompleted ? "checkmark.circle.fill" : "circle")
                        .font(.title3)
                        .foregroundStyle(reminder.isCompleted ? MeekerTheme.sage : listAccent)
                }
                .buttonStyle(.plain)
                .padding(.top, 1)
                .accessibilityLabel("Complete \(reminder.title) in Apple Reminders")

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(reminder.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(3)
                        Spacer(minLength: 4)
                        HStack(spacing: 4) {
                            Circle()
                                .fill(listAccent)
                                .frame(width: 6, height: 6)
                            Text(reminder.listName)
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(listAccent.opacity(0.14), in: Capsule())
                        .foregroundStyle(listAccent)
                    }

                    if let dueLabel = reminder.formattedDueLabel {
                        Label(isOverdue ? "Overdue · \(dueLabel)" : dueLabel, systemImage: "calendar")
                            .font(.caption)
                            .foregroundStyle(isOverdue ? MeekerTheme.coral : MeekerTheme.sage)
                    }

                    if !reminder.notes.isEmpty {
                        Text(reminder.notes)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }

                    if reminder.priority >= .high {
                        PillBadge(
                            reminder.priority == .urgent ? "Urgent" : "High",
                            systemImage: reminder.priority == .urgent ? "flame.fill" : "exclamationmark",
                            color: reminder.priority == .urgent ? MeekerTheme.coral : MeekerTheme.amber
                        )
                        .padding(.top, 2)
                    }
                }
            }

            HStack(spacing: 8) {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .font(.caption.weight(.semibold))
                        .padding(7)
                        .background(Color.primary.opacity(0.06), in: Circle())
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Edit \(reminder.title)")

                Spacer()

                Menu {
                    Button(action: onToggleComplete) {
                        Label("Complete", systemImage: "checkmark.circle")
                    }

                    Menu {
                        Button("Tomorrow (+1d)") { onSnoozeDays(1) }
                        Button("In 3 Days (+3d)") { onSnoozeDays(3) }
                        Button("Next Monday") { onSnoozeNextMonday() }
                    } label: {
                        Label("Snooze", systemImage: "clock.arrow.circlepath")
                    }

                    let otherLists = availableLists.filter { $0.id != reminder.listId }
                    if !otherLists.isEmpty {
                        Menu {
                            ForEach(otherLists) { list in
                                Button(list.title) { onMoveToList(list) }
                            }
                        } label: {
                            Label("Move to List", systemImage: "folder")
                        }
                    }

                    Divider()

                    Button(role: .destructive, action: onDelete) {
                        Label("Delete Reminder", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.caption.weight(.bold))
                        .padding(7)
                        .background(Color.primary.opacity(0.06), in: Circle())
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel("More actions for \(reminder.title)")
            }
        }
        .padding(14)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(isOverdue ? MeekerTheme.coral.opacity(0.30) : Color.primary.opacity(0.06), lineWidth: 1)
        )
        .contextMenu {
            Button(action: onToggleComplete) {
                Label("Complete", systemImage: "checkmark.circle")
            }
            Button(action: onEdit) {
                Label("Edit", systemImage: "pencil")
            }
            Divider()
            Button(role: .destructive, action: onDelete) {
                Label("Delete Reminder", systemImage: "trash")
            }
        }
    }
}

private struct EditAppleReminderSheet: View {
    @Environment(\.dismiss) private var dismiss
    let reminder: AppleReminderItem
    let lists: [AppleReminderList]
    let onSave: (String, String, String?, ActionPriority, String?) -> Void
    let onDelete: () -> Void

    @State private var title: String
    @State private var notes: String
    @State private var hasDueDate: Bool
    @State private var dueDate: Date
    @State private var priority: ActionPriority
    @State private var selectedListId: String

    init(
        reminder: AppleReminderItem,
        lists: [AppleReminderList],
        onSave: @escaping (String, String, String?, ActionPriority, String?) -> Void,
        onDelete: @escaping () -> Void
    ) {
        self.reminder = reminder
        self.lists = lists
        self.onSave = onSave
        self.onDelete = onDelete
        _title = State(initialValue: reminder.title)
        _notes = State(initialValue: reminder.notes)
        if let due = reminder.dueDate, let parsed = DateFormatting.parseISO(due) {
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
                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(3...6)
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
            .navigationTitle("Edit Reminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(
                            title.trimmingCharacters(in: .whitespacesAndNewlines),
                            notes.trimmingCharacters(in: .whitespacesAndNewlines),
                            hasDueDate ? DateFormatting.ymdString(dueDate) : nil,
                            priority,
                            selectedListId
                        )
                        dismiss()
                    }
                    .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .fontWeight(.semibold)
                }
            }
        }
    }
}

private extension Color {
    init?(meekerHex raw: String?) {
        guard let raw else { return nil }
        let hex = raw.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard hex.count == 6, let value = UInt64(hex, radix: 16) else { return nil }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}
