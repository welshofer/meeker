import AppIntents
import Foundation
import MeekerCore
import WidgetKit

// Build counts and agenda rows from committed work only. Filtering after the
// snapshot is built could still leak suggestions through totals and headlines.
extension SharedStore.PersistedState {
    var agendaItems: [ActionItem] {
        actionItems.filter { item in
            switch item.kind {
            case .task: item.status == .created || item.status == .completed
            case .calendarEvent: item.status == .scheduled
            case .searchQuery: false
            }
        }
    }

    func agendaSnapshot(at date: Date = Date()) -> WidgetSnapshot {
        var agenda = self
        agenda.actionItems = agendaItems.filter { item in
            guard item.kind == .calendarEvent else { return true }
            guard let start = item.start.flatMap(DateFormatting.parseISO) else { return false }
            if item.allDay == true { return start >= Calendar.current.startOfDay(for: date) }
            return (item.end.flatMap(DateFormatting.parseISO) ?? start) >= date
        }
        agenda.dailyBriefing = nil
        return SharedStore.makeWidgetSnapshot(from: agenda, referenceDate: date)
    }
}

// MARK: - Interactive Widget Intents (Home Screen, Lock Screen, Control Center & Shortcuts)

struct ToggleTaskCompletionIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Task Completion"
    static let description = IntentDescription("Check off or reopen a Meeker task right from your Home Screen widget.")

    @Parameter(title: "Item ID")
    var itemId: String

    init() { self.itemId = "" }
    init(itemId: String) { self.itemId = itemId }

    func perform() async throws -> some IntentResult {
        guard !itemId.isEmpty else { return .result() }
        guard let updated = SharedStore.shared.toggleTaskCompletion(itemId: itemId) else { return .result() }
        let completed = updated.status == .completed
        let mut = PendingCloudMutation(itemId: updated.id, kind: completed ? .complete : .uncomplete)
        SharedStore.shared.mutate { state in
            state.pendingMutations = OfflineMutationQueue.enqueue(mut, into: state.pendingMutations)
            state.lastLocalMutationAtISO = ISO8601DateFormatter().string(from: Date())
        }
        WidgetCenter.shared.reloadAllTimelines()

        let settings = SharedStore.shared.load().cloudSettings
        let api = MeekerAPIClient(settings: settings)
        do {
            let res = try await api.completeAction(id: updated.id, completed: completed)
            SharedStore.shared.mutate { state in
                state.pendingMutations.removeAll { $0.id == mut.id }
                if let serverItem = res.item, let idx = state.actionItems.firstIndex(where: { $0.id == serverItem.id }) {
                    state.actionItems[idx] = serverItem
                }
                state.lastLocalMutationAtISO = ISO8601DateFormatter().string(from: Date())
            }
        } catch let apiErr as MeekerAPIError {
            if case .httpError(let code, _) = apiErr, (400..<500).contains(code), code != 401, code != 429 {
                SharedStore.shared.mutate { state in
                    state.pendingMutations.removeAll { $0.id == mut.id }
                }
            }
        } catch {
            // Leave queued in pendingMutations for next foreground sync.
        }
        return .result()
    }
}

struct ApproveActionIntent: AppIntent {
    static let title: LocalizedStringResource = "Approve Captured Action"
    static let description = IntentDescription("Approve a captured suggestion by its item ID.")

    @Parameter(title: "Item ID")
    var itemId: String

    init() { self.itemId = "" }
    init(itemId: String) { self.itemId = itemId }

    func perform() async throws -> some IntentResult {
        guard !itemId.isEmpty else { return .result() }
        let state = SharedStore.shared.load()
        let settings = state.cloudSettings
        let api = MeekerAPIClient(settings: settings)
        let localItem = state.actionItems.first(where: { $0.id == itemId })

        if let res = try? await api.approveAction(id: itemId), let serverItem = res.item {
            SharedStore.shared.mutate { persisted in
                if let idx = persisted.actionItems.firstIndex(where: { $0.id == serverItem.id }) {
                    persisted.actionItems[idx] = serverItem
                }
            }
        } else if let localItem, localItem.kind == .searchQuery,
                  let searchRes = try? await api.searchGrounded(query: localItem.title) {
            SharedStore.shared.mutate { persisted in
                if let idx = persisted.actionItems.firstIndex(where: { $0.id == itemId }) {
                    persisted.actionItems[idx].status = .completed
                    persisted.actionItems[idx].condensedAnswer = searchRes.condensed
                    persisted.actionItems[idx].detailedAnswer = searchRes.inDepth
                    persisted.actionItems[idx].sources = searchRes.sources
                    persisted.actionItems[idx].error = nil
                    persisted.actionItems[idx].updatedAt = ISO8601DateFormatter().string(from: Date())
                }
            }
        } else {
            if localItem?.kind != .searchQuery {
                SharedStore.shared.approveActionLocally(itemId: itemId)
            }
            SharedStore.shared.mutate { persisted in
                persisted.pendingMutations = OfflineMutationQueue.enqueue(
                    PendingCloudMutation(itemId: itemId, kind: .approve),
                    into: persisted.pendingMutations
                )
            }
        }
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

struct DismissActionIntent: AppIntent {
    static let title: LocalizedStringResource = "Dismiss Captured Action"
    static let description = IntentDescription("Dismiss a captured suggestion by its item ID.")

    @Parameter(title: "Item ID")
    var itemId: String

    init() { self.itemId = "" }
    init(itemId: String) { self.itemId = itemId }

    func perform() async throws -> some IntentResult {
        guard !itemId.isEmpty else { return .result() }
        let mut = PendingCloudMutation(itemId: itemId, kind: .dismiss)
        SharedStore.shared.dismissActionLocally(itemId: itemId)
        SharedStore.shared.mutate { state in
            state.pendingMutations = OfflineMutationQueue.enqueue(mut, into: state.pendingMutations)
            state.lastLocalMutationAtISO = ISO8601DateFormatter().string(from: Date())
        }
        WidgetCenter.shared.reloadAllTimelines()
        let settings = SharedStore.shared.load().cloudSettings
        do {
            _ = try await MeekerAPIClient(settings: settings).patchAction(id: itemId, patch: ActionItemPatch(status: .dismissed))
            SharedStore.shared.mutate { state in
                state.pendingMutations.removeAll { $0.id == mut.id }
                state.lastLocalMutationAtISO = ISO8601DateFormatter().string(from: Date())
            }
        } catch let apiErr as MeekerAPIError {
            if case .httpError(let code, _) = apiErr, (400..<500).contains(code), code != 401, code != 429 {
                SharedStore.shared.mutate { state in
                    state.pendingMutations.removeAll { $0.id == mut.id }
                    state.actionItems.removeAll { $0.id == itemId }
                }
            }
        } catch {
            // Leave queued in pendingMutations for next foreground sync.
        }
        return .result()
    }
}

struct SnoozeTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Snooze Task by 1 Day"
    static let description = IntentDescription("Defer a Meeker task to tomorrow directly from your Home Screen widget.")

    @Parameter(title: "Item ID")
    var itemId: String

    init() { self.itemId = "" }
    init(itemId: String) { self.itemId = itemId }

    func perform() async throws -> some IntentResult {
        guard !itemId.isEmpty else { return .result() }
        let updated = SharedStore.shared.snoozeTask(itemId: itemId, byDays: 1)
        let mut = PendingCloudMutation(itemId: itemId, kind: .update)
        SharedStore.shared.mutate { state in
            state.pendingMutations = OfflineMutationQueue.enqueue(mut, into: state.pendingMutations)
            state.lastLocalMutationAtISO = ISO8601DateFormatter().string(from: Date())
        }
        WidgetCenter.shared.reloadAllTimelines()
        if let dueDate = updated?.dueDate {
            let settings = SharedStore.shared.load().cloudSettings
            do {
                _ = try await MeekerAPIClient(settings: settings).patchAction(id: itemId, patch: ActionItemPatch(dueDate: dueDate))
                SharedStore.shared.mutate { state in
                    state.pendingMutations.removeAll { $0.id == mut.id }
                    state.lastLocalMutationAtISO = ISO8601DateFormatter().string(from: Date())
                }
            } catch {
                // Leave queued in pendingMutations for next foreground sync.
            }
        }
        return .result()
    }
}

struct TogglePinActionIntent: AppIntent {
    static let title: LocalizedStringResource = "Pin or Unpin Action"
    static let description = IntentDescription("Pin an important Meeker task to the top of your widget.")

    @Parameter(title: "Item ID")
    var itemId: String

    init() { self.itemId = "" }
    init(itemId: String) { self.itemId = itemId }

    func perform() async throws -> some IntentResult {
        guard !itemId.isEmpty else { return .result() }
        let updated = SharedStore.shared.togglePin(itemId: itemId)
        WidgetCenter.shared.reloadAllTimelines()
        if let pinned = updated?.pinned {
            let settings = SharedStore.shared.load().cloudSettings
            do {
                _ = try await MeekerAPIClient(settings: settings).patchAction(id: itemId, patch: ActionItemPatch(pinned: pinned))
            } catch {
                SharedStore.shared.mutate { state in
                    state.pendingMutations = OfflineMutationQueue.enqueue(
                        PendingCloudMutation(itemId: itemId, kind: .update),
                        into: state.pendingMutations
                    )
                }
            }
        }
        return .result()
    }
}

struct CycleAutonomyModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Cycle Autonomy Mode"
    static let description = IntentDescription("Switch Meeker between Manual, Consent, and Auto modes directly from your widget.")

    func perform() async throws -> some IntentResult {
        let next = SharedStore.shared.cycleAutonomyMode()
        WidgetCenter.shared.reloadAllTimelines()
        let state = SharedStore.shared.load()
        _ = try? await MeekerAPIClient(settings: state.cloudSettings).updatePreferences(state.preferences)
        _ = next
        return .result()
    }
}

struct CycleWidgetFilterIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch Widget Filter"
    static let description = IntentDescription("Switch the Today widget between today’s tasks and all open tasks.")

    func perform() async throws -> some IntentResult {
        SharedStore.shared.mutate { state in
            state.widgetFilter = state.widgetFilter == .all ? .today : .all
        }
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}

struct OpenCaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Meeker"
    static let description = IntentDescription("Launch Meeker. Choose Capture to start recording.")
    static let openAppWhenRun: Bool = true

    func perform() async throws -> some IntentResult {
        return .result()
    }
}

// MARK: - Siri & Shortcuts Voice Intents

struct CaptureThoughtIntent: AppIntent {
    static let title: LocalizedStringResource = "Capture Thought in Meeker"
    static let description = IntentDescription("Speak or pass a thought to Meeker to extract calendar events, tasks, and memories.")

    @Parameter(title: "Thought", requestValueDialog: IntentDialog("What's on your mind?"))
    var thought: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let trimmed = thought.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .result(dialog: "Tell me what you'd like Meeker to capture.")
        }

        let state = SharedStore.shared.load()
        let api = MeekerAPIClient(settings: state.cloudSettings)

        let startedAt = ISO8601DateFormatter().string(from: Date())
        if let cloud = try? await api.quickCapture(text: trimmed, source: "siri") {
            SharedStore.shared.mutate { s in
                guard s.cloudSettings.userId == state.cloudSettings.userId else { return }
                let existingIds = Set(cloud.actionItems.map(\.id))
                s.actionItems.removeAll { existingIds.contains($0.id) }
                s.actionItems.insert(contentsOf: cloud.actionItems, at: 0)
                // Keep the capture available to Siri if the device goes
                // offline before the app has fetched its next session list.
                if !s.sessions.contains(where: { $0.id == cloud.sessionId }) {
                    s.sessions.insert(MeekerSession(
                        id: cloud.sessionId, userId: state.cloudSettings.userId,
                        title: String(trimmed.prefix(48)), rawText: trimmed,
                        actionItemIds: cloud.actionItems.map(\.id),
                        createdAt: startedAt, updatedAt: startedAt
                    ), at: 0)
                }
            }
            WidgetCenter.shared.reloadAllTimelines()
            return .result(dialog: IntentDialog(stringLiteral: cloud.spokenSummary))
        }

        // Offline local fallback so Siri Shortcuts still work without connectivity.
        let sessionId = "siri_\(UUID().uuidString.lowercased())"
        let parsed = LocalFallbackParser.analyze(text: trimmed, sessionId: sessionId, userId: state.cloudSettings.userId)
        SharedStore.shared.mutate { s in
            guard s.cloudSettings.userId == state.cloudSettings.userId else { return }
            s.actionItems.insert(contentsOf: parsed.items, at: 0)
            var session = MeekerSession(
                id: sessionId,
                userId: state.cloudSettings.userId,
                title: String(trimmed.prefix(48)),
                rawText: trimmed,
                liveSummary: parsed.liveSummary,
                ideasSummary: parsed.ideasSummary,
                actionItemIds: parsed.items.map(\.id)
            )
            session.pendingMemorySync = true
            s.sessions.insert(session, at: 0)
        }
        WidgetCenter.shared.reloadAllTimelines()
        let count = parsed.items.count
        let reply = count == 0
            ? "Saved your thought to Meeker."
            : "Captured \(count) action item\(count == 1 ? "" : "s") in Meeker."
        return .result(dialog: IntentDialog(stringLiteral: reply))
    }
}

struct AskMemoryIntent: AppIntent {
    static let title: LocalizedStringResource = "Ask Meeker Memory"
    static let description = IntentDescription("Ask about your past conversations.")

    @Parameter(title: "Question", requestValueDialog: IntentDialog("What would you like to recall?"))
    var question: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let state = SharedStore.shared.load()
        let api = MeekerAPIClient(settings: state.cloudSettings)

        let sessions = state.sessions.filter { $0.userId == state.cloudSettings.userId }
        let local = MemorySearch.matches(query: question, sessions: sessions, limit: 1).first
        if let local, sessions.contains(where: { $0.id == local.sessionId && $0.pendingMemorySync == true }) {
            return .result(dialog: IntentDialog(stringLiteral: MemorySearch.excerptAnswer(local)))
        }
        let response = try? await api.retrieveMemory(query: question)
        if let answer = response?.answer, !answer.isEmpty {
            return .result(dialog: IntentDialog(stringLiteral: answer))
        }
        if let match = response?.memories.first ?? local {
            return .result(dialog: IntentDialog(stringLiteral: MemorySearch.excerptAnswer(match)))
        }

        return .result(dialog: "I couldn't find a past memory matching that yet.")
    }
}

struct TodayBriefingIntent: AppIntent {
    static let title: LocalizedStringResource = "Read Meeker Daily Briefing"
    static let description = IntentDescription("Hear your overdue tasks, next calendar event, and top focus priorities from Meeker.")

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let state = SharedStore.shared.load()
        let api = MeekerAPIClient(settings: state.cloudSettings)

        if let briefing = try? await api.fetchDailyBriefing(useAI: false) {
            var lines = ["\(briefing.greeting). \(briefing.headline)."]
            if !briefing.focusBullets.isEmpty {
                lines.append(contentsOf: briefing.focusBullets.prefix(3))
            }
            return .result(dialog: IntentDialog(stringLiteral: lines.joined(separator: " ")))
        }

        let snap = state.agendaSnapshot()
        var parts: [String] = [snap.dailyHeadline + "."]
        if let nextEvt = snap.nextEvent {
            let when = nextEvt.formattedScheduleLabel.map { " at \($0)" } ?? ""
            parts.append("Next event: \(nextEvt.title)\(when).")
        }
        if !snap.topTasks.isEmpty {
            let names = snap.topTasks.prefix(3).map(\.title).joined(separator: ", ")
            parts.append("Top tasks: \(names).")
        }
        return .result(dialog: IntentDialog(stringLiteral: parts.joined(separator: " ")))
    }
}

struct QuickAddTaskIntent: AppIntent {
    static let title: LocalizedStringResource = "Quick Add Task in Meeker"
    static let description = IntentDescription("Add a prioritized task directly to Meeker and your Home Screen widgets.")

    @Parameter(title: "Task", requestValueDialog: IntentDialog("What task should I add?"))
    var taskTitle: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let cleaned = taskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            return .result(dialog: "Tell me the task you'd like to add to Meeker.")
        }

        let state = SharedStore.shared.load()
        let priority = ActionPriority.infer(from: cleaned)
        let nowISO = ISO8601DateFormatter().string(from: Date())
        let item = ActionItem(
            id: "act_siri_\(UUID().uuidString.prefix(8))",
            userId: state.cloudSettings.userId,
            sessionId: "siri_quick_task",
            kind: .task,
            title: cleaned,
            status: .created,
            dueDate: DateFormatting.ymdString(),
            uncertain: false,
            explicitCommand: true,
            sourceText: cleaned,
            priority: priority,
            createdAt: nowISO,
            updatedAt: nowISO
        )
        let createMut = PendingCloudMutation(itemId: item.id, kind: .create)
        SharedStore.shared.mutate { s in
            s.actionItems.insert(item, at: 0)
            s.pendingMutations = OfflineMutationQueue.enqueue(createMut, into: s.pendingMutations)
            s.lastLocalMutationAtISO = nowISO
        }
        WidgetCenter.shared.reloadAllTimelines()

        let api = MeekerAPIClient(settings: state.cloudSettings)
        if let serverItem = try? await api.createAction(item) {
            SharedStore.shared.mutate { s in
                s.pendingMutations.removeAll { $0.id == createMut.id }
                if let idx = s.actionItems.firstIndex(where: { $0.id == serverItem.id }) {
                    s.actionItems[idx] = serverItem
                }
            }
            WidgetCenter.shared.reloadAllTimelines()
        }

        let prioNote = priority >= .high ? " as \(priority.displayName.lowercased()) priority" : ""
        return .result(dialog: IntentDialog(stringLiteral: "Added \"\(cleaned)\"\(prioNote) to your Meeker tasks."))
    }
}
