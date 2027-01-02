#if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
import ActivityKit
#endif
import AppIntents
import Foundation
import MeekerCore
import WidgetKit

private func reloadWidgets(for target: WidgetReloadTarget) {
    for kind in target.widgetKinds {
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
    }
}

private func notifyWidgetsAndApp(target: WidgetReloadTarget = .actionsAndBriefing) {
    reloadWidgets(for: target)
    AppleDarwinNotifier.postStateDidChange()
}

private func reloadFocusControlCenter() {
    #if !targetEnvironment(macCatalyst)
    ControlCenter.shared.reloadControls(ofKind: FocusWidgetTimeline.controlKind)
    #endif
}

func syncFocusLiveActivities(_ session: FocusSessionState?) async {
    #if canImport(ActivityKit) && !targetEnvironment(macCatalyst)
    let activities = Activity<MeekerFocusAttributes>.activities.filter {
        $0.activityState == .active || $0.activityState == .stale
    }
    let plan = FocusActivityPlan(
        existing: activities.map { ($0.id, $0.attributes.sessionID, $0.content.state) },
        current: session,
        allowStart: false
    )
    for change in plan.changes {
        switch change {
        case .end(let id):
            await activities.first(where: { $0.id == id })?.end(nil, dismissalPolicy: .immediate)
        case .update(let id, let state):
            await activities.first(where: { $0.id == id })?.update(
                ActivityContent(state: state, staleDate: state.staleDate)
            )
        case .request:
            break
        }
    }
    #endif
}

private func syncAllFocusSurfaces(_ session: FocusSessionState?) async {
    await syncFocusLiveActivities(session)
    notifyWidgetsAndApp(target: .focusOnly)
    reloadFocusControlCenter()
}

// MARK: - Authenticated Cloud Intent Helper

/// Resolves a `MeekerAPIClient` with a proactively refreshed Firebase ID token for `expectedAccountKey`,
/// executes `work`, and retries once after a forced token refresh on HTTP 401 (`isUnauthorized`).
/// Throws `CancellationError` if the active account changes before or during token refresh.
private func runAuthedIntentCall<T>(
    expectedAccountKey: String,
    fallbackSettings: CloudSettings,
    _ work: (MeekerAPIClient) async throws -> T
) async throws -> T {
    let initialClient: MeekerAPIClient
    if let resolved = await MeekerAPIClient.clientWithFreshFirebaseToken(
        store: .shared,
        expectedAccountKey: expectedAccountKey,
        forceRefresh: false
    ) {
        initialClient = resolved.client
    } else {
        let current = SharedStore.shared.load()
        guard current.isReadOnlySnapshot else {
            throw CancellationError()
        }
        initialClient = MeekerAPIClient(settings: fallbackSettings)
    }

    do {
        return try await work(initialClient)
    } catch let apiErr as MeekerAPIError where apiErr.isUnauthorized {
        guard let refreshed = await MeekerAPIClient.clientWithFreshFirebaseToken(
            store: .shared,
            expectedAccountKey: expectedAccountKey,
            forceRefresh: true
        ) else {
            let current = SharedStore.shared.load()
            if !current.isReadOnlySnapshot {
                throw CancellationError()
            }
            throw apiErr
        }
        guard refreshed.refreshed else {
            throw apiErr
        }
        return try await work(refreshed.client)
    }
}

// MARK: - Interactive Widget Intents (Home Screen, Lock Screen, Control Center & Shortcuts)

private let meekerAppLockedDialog = "Meeker is locked. Open Meeker to unlock and continue."

private func isAppBiometricLockEnabled() -> Bool {
    BiometricLockPreferenceStore.isEnabledInAppGroup()
}

private func fullEditablePatch(for item: ActionItem) -> ActionItemPatch {
    ActionItemPatch(
        title: item.title,
        notes: item.notes,
        start: item.start,
        end: item.end,
        allDay: item.allDay,
        timeZone: item.timeZone,
        dueDate: item.dueDate,
        pinned: item.pinned,
        conflictWarning: item.conflictWarning,
        priority: item.priority,
        tags: item.tags
    )
}

struct ToggleTaskCompletionIntent: AppIntent {
    static let title: LocalizedStringResource = "Toggle Task Completion"
    static let description = IntentDescription("Check off or reopen a Meeker task right from your Home Screen widget.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Item ID")
    var itemId: String

    init() { self.itemId = "" }
    init(itemId: String) { self.itemId = itemId }

    func perform() async throws -> some IntentResult {
        guard !isAppBiometricLockEnabled(), !itemId.isEmpty else { return .result() }
        let initialState = SharedStore.shared.load()
        guard !initialState.isReadOnlySnapshot else { return .result() }
        let accountKey = AccountSession.key(for: initialState.cloudSettings)

        var toggledItem: ActionItem?
        var queuedMut: PendingCloudMutation?
        var affectsPending = false
        var affectedFocus = false
        var hasPendingCreate = false
        let enqueued = SharedStore.shared.updateIfAccountMatches(expectedAccountKey: accountKey) { state in
            guard let idx = state.actionItems.firstIndex(where: { $0.id == itemId }) else { return false }
            var item = state.actionItems[idx]
            guard item.kind == .task,
                  item.status != .dismissed,
                  item.status != .undone else {
                return false
            }
            let previousStatus = item.status
            if state.activeFocusSession?.itemId == item.id {
                affectedFocus = true
            }
            hasPendingCreate = state.pendingMutations.contains { $0.itemId == item.id && $0.kind == .create }
            if item.status == .completed {
                item.status = item.externalId != nil ? .created : .pending
            } else {
                item.status = .completed
            }
            affectsPending = previousStatus == .pending || item.status == .pending
            let nowISO = DateFormatting.isoString()
            item.updatedAt = nowISO
            state.actionItems[idx] = item
            state.lastLocalMutationAtISO = nowISO
            SharedStore.pruneDailyBriefing(in: &state, removedTitle: item.status == .completed ? item.title : nil)
            let mut = PendingCloudMutation(itemId: item.id, kind: item.status == .completed ? .complete : .uncomplete)
            state.pendingMutations = OfflineMutationQueue.enqueue(mut, into: state.pendingMutations)
            toggledItem = item
            queuedMut = mut
            return true
        }
        guard enqueued, let updated = toggledItem, let mut = queuedMut else { return .result() }
        let completed = updated.status == .completed
        if let appleId = updated.appleEventId, !appleId.isEmpty {
            _ = await WidgetEventKitBridge.shared.setReminderCompleted(identifier: appleId, completed: completed)
        }
        if affectedFocus {
            await syncFocusLiveActivities(nil)
            reloadFocusControlCenter()
        }
        notifyWidgetsAndApp(
            target: .forActionMutation(
                affectsPendingSuggestions: affectsPending,
                affectsFocusSession: affectedFocus
            )
        )
        guard !hasPendingCreate else { return .result() }

        do {
            let res = try await runAuthedIntentCall(
                expectedAccountKey: accountKey,
                fallbackSettings: initialState.cloudSettings
            ) { api in
                try await api.completeAction(id: updated.id, completed: completed)
            }
            SharedStore.shared.updateIfAccountMatches(expectedAccountKey: accountKey) { state in
                let reconciled = ActionSyncMerger.reconcileIntentServerResponse(
                    serverItem: res.item,
                    into: state.actionItems,
                    pendingMutations: state.pendingMutations,
                    expectedItemId: updated.id,
                    activeUserId: state.cloudSettings.userId,
                    expectedMutationId: mut.id
                )
                guard reconciled.didChangeState else { return false }
                state.pendingMutations = reconciled.pendingMutations
                state.actionItems = reconciled.actionItems
                if reconciled.shouldBumpLastLocalMutation {
                    state.lastLocalMutationAtISO = DateFormatting.isoString()
                }
                return true
            }
        } catch let apiErr as MeekerAPIError {
            if case .httpError(let code, _) = apiErr, OfflineMutationQueue.shouldDrop(httpStatusCode: code) {
                SharedStore.shared.mutateIfAccountMatches(expectedAccountKey: accountKey) { state in
                    if code == 404, state.pendingMutations.contains(where: { $0.itemId == updated.id && $0.kind == .create }) {
                        return
                    }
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
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Item ID")
    var itemId: String

    init() { self.itemId = "" }
    init(itemId: String) { self.itemId = itemId }

    func perform() async throws -> some IntentResult {
        guard !isAppBiometricLockEnabled(), !itemId.isEmpty else { return .result() }
        let initialState = SharedStore.shared.load()
        guard !initialState.isReadOnlySnapshot else { return .result() }
        let accountKey = AccountSession.key(for: initialState.cloudSettings)
        guard let localItem = initialState.actionItems.first(where: { $0.id == itemId }),
              localItem.status != .dismissed,
              localItem.status != .undone else {
            return .result()
        }
        let hasPendingCreate = initialState.pendingMutations.contains { $0.itemId == itemId && $0.kind == .create }
        var permanentlyRejected = false

        if !hasPendingCreate || localItem.kind == .searchQuery {
            do {
                let res = try await runAuthedIntentCall(
                    expectedAccountKey: accountKey,
                    fallbackSettings: initialState.cloudSettings
                ) { api in
                    try await api.approveAction(id: itemId)
                }
                if let serverItem = res.item {
                    let applied = SharedStore.shared.updateIfAccountMatches(expectedAccountKey: accountKey) { persisted in
                        let reconciled = ActionSyncMerger.reconcileIntentServerResponse(
                            serverItem: serverItem,
                            into: persisted.actionItems,
                            pendingMutations: persisted.pendingMutations,
                            expectedItemId: itemId,
                            activeUserId: persisted.cloudSettings.userId,
                            expectedMutationId: nil
                        )
                        guard reconciled.didUpdateItem else { return false }
                        persisted.actionItems = reconciled.actionItems
                        if reconciled.shouldBumpLastLocalMutation {
                            persisted.lastLocalMutationAtISO = DateFormatting.isoString()
                        }
                        return true
                    }
                    if applied {
                        notifyWidgetsAndApp(target: .actionsAndQuickCapture)
                    }
                    return .result()
                }
            } catch is CancellationError {
                return .result()
            } catch let apiErr as MeekerAPIError {
                if case .httpError(let code, _) = apiErr,
                   OfflineMutationQueue.shouldDrop(httpStatusCode: code),
                   !(code == 404 && localItem.kind == .searchQuery) {
                    permanentlyRejected = true
                }
            } catch {
                // Fall through to grounded search fallback or offline queue below.
            }
        }

        if permanentlyRejected {
            return .result()
        }

        if localItem.kind == .searchQuery {
            do {
                let searchRes = try await runAuthedIntentCall(
                    expectedAccountKey: accountKey,
                    fallbackSettings: initialState.cloudSettings
                ) { api in
                    try await api.searchGrounded(query: localItem.title)
                }
                let applied = SharedStore.shared.updateIfAccountMatches(expectedAccountKey: accountKey) { persisted in
                    guard let idx = persisted.actionItems.firstIndex(where: { $0.id == itemId }),
                          persisted.actionItems[idx].status != .dismissed,
                          persisted.actionItems[idx].status != .undone else {
                        return false
                    }
                    let nowISO = DateFormatting.isoString()
                    persisted.actionItems[idx].status = .completed
                    persisted.actionItems[idx].condensedAnswer = searchRes.condensed
                    persisted.actionItems[idx].detailedAnswer = searchRes.inDepth
                    persisted.actionItems[idx].sources = searchRes.sources
                    persisted.actionItems[idx].error = nil
                    persisted.actionItems[idx].updatedAt = nowISO
                    persisted.lastLocalMutationAtISO = nowISO
                    return true
                }
                if applied {
                    notifyWidgetsAndApp(target: .actionsAndQuickCapture)
                }
                return .result()
            } catch is CancellationError {
                return .result()
            } catch let apiErr as MeekerAPIError {
                if case .httpError(let code, _) = apiErr, OfflineMutationQueue.shouldDrop(httpStatusCode: code) {
                    return .result()
                }
            } catch {
                // Fall through to offline queue below.
            }
        }

        let enqueued = SharedStore.shared.updateIfAccountMatches(expectedAccountKey: accountKey) { persisted in
            guard let idx = persisted.actionItems.firstIndex(where: { $0.id == itemId }),
                  persisted.actionItems[idx].status != .dismissed,
                  persisted.actionItems[idx].status != .undone else {
                return false
            }
            let nowISO = DateFormatting.isoString()
            if persisted.actionItems[idx].kind != .searchQuery {
                var item = persisted.actionItems[idx]
                switch item.kind {
                case .calendarEvent: item.status = .scheduled
                case .task: item.status = .created
                case .searchQuery: item.status = .completed
                }
                item.error = nil
                item.updatedAt = nowISO
                persisted.actionItems[idx] = item
                SharedStore.pruneDailyBriefing(in: &persisted)
            }
            persisted.lastLocalMutationAtISO = nowISO
            persisted.pendingMutations = OfflineMutationQueue.enqueue(
                PendingCloudMutation(itemId: itemId, kind: .approve),
                into: persisted.pendingMutations
            )
            return true
        }
        if enqueued {
            notifyWidgetsAndApp(target: .actionsAndQuickCapture)
        }
        return .result()
    }
}

struct DismissActionIntent: AppIntent {
    static let title: LocalizedStringResource = "Dismiss Captured Action"
    static let description = IntentDescription("Dismiss a captured suggestion by its item ID.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Item ID")
    var itemId: String

    init() { self.itemId = "" }
    init(itemId: String) { self.itemId = itemId }

    func perform() async throws -> some IntentResult {
        guard !isAppBiometricLockEnabled(), !itemId.isEmpty else { return .result() }
        let initialState = SharedStore.shared.load()
        guard !initialState.isReadOnlySnapshot else { return .result() }
        let accountKey = AccountSession.key(for: initialState.cloudSettings)

        let mut = PendingCloudMutation(itemId: itemId, kind: .dismiss)
        var affectsPending = false
        var affectedFocus = false
        let enqueued = SharedStore.shared.updateIfAccountMatches(expectedAccountKey: accountKey) { state in
            guard let idx = state.actionItems.firstIndex(where: { $0.id == itemId }),
                  state.actionItems[idx].status != .dismissed else {
                return false
            }
            let nowISO = DateFormatting.isoString()
            if state.activeFocusSession?.itemId == itemId {
                affectedFocus = true
            }
            affectsPending = state.actionItems[idx].status == .pending
            let removedTitle = state.actionItems[idx].title
            state.actionItems[idx].status = .dismissed
            state.actionItems[idx].externalId = nil
            state.actionItems[idx].updatedAt = nowISO
            SharedStore.pruneDailyBriefing(in: &state, removedTitle: removedTitle)
            state.pendingMutations = OfflineMutationQueue.enqueue(mut, into: state.pendingMutations)
            state.lastLocalMutationAtISO = nowISO
            return true
        }
        guard enqueued else { return .result() }
        if affectedFocus {
            await syncFocusLiveActivities(nil)
            reloadFocusControlCenter()
        }
        notifyWidgetsAndApp(
            target: .forActionMutation(
                affectsPendingSuggestions: affectsPending,
                affectsFocusSession: affectedFocus
            )
        )

        do {
            _ = try await runAuthedIntentCall(
                expectedAccountKey: accountKey,
                fallbackSettings: initialState.cloudSettings
            ) { api in
                try await api.patchAction(id: itemId, patch: ActionItemPatch(status: .dismissed))
            }
            SharedStore.shared.mutateIfAccountMatches(expectedAccountKey: accountKey) { state in
                state.pendingMutations.removeAll { $0.id == mut.id }
                state.lastLocalMutationAtISO = DateFormatting.isoString()
            }
        } catch let apiErr as MeekerAPIError {
            if case .httpError(let code, _) = apiErr, OfflineMutationQueue.shouldDrop(httpStatusCode: code) {
                SharedStore.shared.mutateIfAccountMatches(expectedAccountKey: accountKey) { state in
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
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Item ID")
    var itemId: String

    init() { self.itemId = "" }
    init(itemId: String) { self.itemId = itemId }

    func perform() async throws -> some IntentResult {
        guard !isAppBiometricLockEnabled(), !itemId.isEmpty else { return .result() }
        let initialState = SharedStore.shared.load()
        guard !initialState.isReadOnlySnapshot else { return .result() }
        let accountKey = AccountSession.key(for: initialState.cloudSettings)

        let mut = PendingCloudMutation(itemId: itemId, kind: .update)
        var snoozedItem: ActionItem?
        var hasPendingCreate = false
        let now = Date()
        let cal = Calendar.current
        let enqueued = SharedStore.shared.updateIfAccountMatches(expectedAccountKey: accountKey) { state in
            guard let idx = state.actionItems.firstIndex(where: { $0.id == itemId }) else { return false }
            var item = state.actionItems[idx]
            guard item.kind == .task,
                  item.status != .completed,
                  item.status != .dismissed,
                  item.status != .undone else {
                return false
            }
            hasPendingCreate = state.pendingMutations.contains { $0.itemId == item.id && $0.kind == .create }
            let nowISO = DateFormatting.isoString(now)
            let due = ReminderDeadline(item.dueDate, referenceDate: now, calendar: cal)
            let nextDate = cal.date(byAdding: .day, value: 1, to: due.baseDay) ?? due.baseDay
            item.dueDate = due.moved(to: nextDate)
            item.updatedAt = nowISO
            state.actionItems[idx] = item
            snoozedItem = item
            SharedStore.pruneDailyBriefing(in: &state, referenceDate: now)
            state.pendingMutations = OfflineMutationQueue.enqueue(mut, into: state.pendingMutations)
            state.lastLocalMutationAtISO = nowISO
            return true
        }
        guard enqueued, let updatedItem = snoozedItem, let dueDate = updatedItem.dueDate else { return .result() }
        if let appleId = updatedItem.appleEventId, !appleId.isEmpty {
            _ = await WidgetEventKitBridge.shared.syncLinkedReminderDueDate(identifier: appleId, rawDueDate: dueDate, at: now)
        }
        notifyWidgetsAndApp()
        guard !hasPendingCreate else { return .result() }

        do {
            _ = try await runAuthedIntentCall(
                expectedAccountKey: accountKey,
                fallbackSettings: initialState.cloudSettings
            ) { api in
                try await api.patchAction(id: itemId, patch: fullEditablePatch(for: updatedItem))
            }
            SharedStore.shared.mutateIfAccountMatches(expectedAccountKey: accountKey) { state in
                state.pendingMutations.removeAll { $0.id == mut.id }
                state.lastLocalMutationAtISO = DateFormatting.isoString()
            }
        } catch let apiErr as MeekerAPIError {
            if case .httpError(let code, _) = apiErr, OfflineMutationQueue.shouldDrop(httpStatusCode: code) {
                SharedStore.shared.mutateIfAccountMatches(expectedAccountKey: accountKey) { state in
                    if code == 404, state.pendingMutations.contains(where: { $0.itemId == itemId && $0.kind == .create }) {
                        return
                    }
                    state.pendingMutations.removeAll { $0.id == mut.id }
                }
            }
        } catch {
            // Leave queued in pendingMutations for next foreground sync.
        }
        return .result()
    }
}

struct ToggleAppleReminderCompletionIntent: AppIntent {
    static let title: LocalizedStringResource = "Complete Reminder"
    static let description = IntentDescription("Check off a synced reminder directly from your Meeker widget.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Reminder ID")
    var reminderId: String

    init() { self.reminderId = "" }
    init(reminderId: String) { self.reminderId = reminderId }

    func perform() async throws -> some IntentResult {
        guard !isAppBiometricLockEnabled() else { return .result() }
        let trimmed = reminderId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .result() }
        let saved = await WidgetEventKitBridge.shared.setReminderCompleted(identifier: trimmed, completed: true)
        guard saved else { return .result() }

        // Keep any linked Meeker task in lockstep if one exists for this EventKit ID.
        let initialState = SharedStore.shared.load()
        if !initialState.isReadOnlySnapshot,
           let linked = initialState.actionItems.first(where: {
               $0.kind == .task && $0.status == .created && $0.appleEventId == trimmed
           }) {
            let accountKey = AccountSession.key(for: initialState.cloudSettings)
            let mut = PendingCloudMutation(itemId: linked.id, kind: .complete)
            var affectedFocus = false
            var hasPendingCreate = false
            let enqueued = SharedStore.shared.updateIfAccountMatches(expectedAccountKey: accountKey) { state in
                guard let idx = state.actionItems.firstIndex(where: { $0.id == linked.id && $0.status == .created }) else { return false }
                hasPendingCreate = state.pendingMutations.contains { $0.itemId == linked.id && $0.kind == .create }
                if state.activeFocusSession?.itemId == linked.id {
                    affectedFocus = true
                }
                let nowISO = DateFormatting.isoString()
                state.actionItems[idx].status = .completed
                state.actionItems[idx].updatedAt = nowISO
                state.lastLocalMutationAtISO = nowISO
                SharedStore.pruneDailyBriefing(in: &state, removedTitle: state.actionItems[idx].title)
                state.pendingMutations = OfflineMutationQueue.enqueue(mut, into: state.pendingMutations)
                return true
            }
            if affectedFocus {
                await syncFocusLiveActivities(nil)
                reloadFocusControlCenter()
            }
            notifyWidgetsAndApp(
                target: .forActionMutation(
                    affectsPendingSuggestions: false,
                    affectsFocusSession: affectedFocus
                )
            )
            if enqueued && !hasPendingCreate {
                do {
                    let res = try await runAuthedIntentCall(
                        expectedAccountKey: accountKey,
                        fallbackSettings: initialState.cloudSettings
                    ) { api in
                        try await api.completeAction(id: linked.id, completed: true)
                    }
                    SharedStore.shared.updateIfAccountMatches(expectedAccountKey: accountKey) { state in
                        let reconciled = ActionSyncMerger.reconcileIntentServerResponse(
                            serverItem: res.item,
                            into: state.actionItems,
                            pendingMutations: state.pendingMutations,
                            expectedItemId: linked.id,
                            activeUserId: state.cloudSettings.userId,
                            expectedMutationId: mut.id
                        )
                        guard reconciled.didChangeState else { return false }
                        state.pendingMutations = reconciled.pendingMutations
                        state.actionItems = reconciled.actionItems
                        if reconciled.shouldBumpLastLocalMutation {
                            state.lastLocalMutationAtISO = DateFormatting.isoString()
                        }
                        return true
                    }
                } catch let apiErr as MeekerAPIError {
                    if case .httpError(let code, _) = apiErr, OfflineMutationQueue.shouldDrop(httpStatusCode: code) {
                        SharedStore.shared.mutateIfAccountMatches(expectedAccountKey: accountKey) { state in
                            if code == 404, state.pendingMutations.contains(where: { $0.itemId == linked.id && $0.kind == .create }) {
                                return
                            }
                            state.pendingMutations.removeAll { $0.id == mut.id }
                        }
                    }
                } catch {
                    // Leave queued in pendingMutations for next foreground sync.
                }
            }
            return .result()
        }

        notifyWidgetsAndApp()
        return .result()
    }
}

struct SnoozeAppleReminderIntent: AppIntent {
    static let title: LocalizedStringResource = "Snooze Reminder by 1 Day"
    static let description = IntentDescription("Defer a synced reminder to tomorrow directly from your Meeker widget.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Reminder ID")
    var reminderId: String

    init() { self.reminderId = "" }
    init(reminderId: String) { self.reminderId = reminderId }

    func perform() async throws -> some IntentResult {
        guard !isAppBiometricLockEnabled() else { return .result() }
        let trimmed = reminderId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .result() }
        guard await WidgetEventKitBridge.shared.snoozeReminder(identifier: trimmed, byDays: 1) != nil else {
            return .result()
        }
        notifyWidgetsAndApp()
        return .result()
    }
}

struct TogglePinActionIntent: AppIntent {
    static let title: LocalizedStringResource = "Pin or Unpin Action"
    static let description = IntentDescription("Pin an important Meeker task to the top of your widget.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Item ID")
    var itemId: String

    init() { self.itemId = "" }
    init(itemId: String) { self.itemId = itemId }

    func perform() async throws -> some IntentResult {
        guard !isAppBiometricLockEnabled(), !itemId.isEmpty else { return .result() }
        let initialState = SharedStore.shared.load()
        guard !initialState.isReadOnlySnapshot else { return .result() }
        let accountKey = AccountSession.key(for: initialState.cloudSettings)

        var updatedItem: ActionItem?
        var hasPendingCreate = false
        let mut = PendingCloudMutation(itemId: itemId, kind: .update)
        let enqueued = SharedStore.shared.updateIfAccountMatches(expectedAccountKey: accountKey) { state in
            guard let idx = state.actionItems.firstIndex(where: { $0.id == itemId }),
                  state.actionItems[idx].status != .dismissed,
                  state.actionItems[idx].status != .undone else {
                return false
            }
            hasPendingCreate = state.pendingMutations.contains { $0.itemId == itemId && $0.kind == .create }
            let nowISO = DateFormatting.isoString()
            let nextPinned = !(state.actionItems[idx].pinned ?? false)
            state.actionItems[idx].pinned = nextPinned
            state.actionItems[idx].updatedAt = nowISO
            state.lastLocalMutationAtISO = nowISO
            state.pendingMutations = OfflineMutationQueue.enqueue(mut, into: state.pendingMutations)
            updatedItem = state.actionItems[idx]
            return true
        }
        guard enqueued, let item = updatedItem else { return .result() }
        notifyWidgetsAndApp()
        guard !hasPendingCreate else { return .result() }
        do {
            _ = try await runAuthedIntentCall(
                expectedAccountKey: accountKey,
                fallbackSettings: initialState.cloudSettings
            ) { api in
                try await api.patchAction(id: itemId, patch: fullEditablePatch(for: item))
            }
            SharedStore.shared.mutateIfAccountMatches(expectedAccountKey: accountKey) { state in
                state.pendingMutations.removeAll { $0.id == mut.id }
                state.lastLocalMutationAtISO = DateFormatting.isoString()
            }
        } catch let apiErr as MeekerAPIError {
            if case .httpError(let code, _) = apiErr, OfflineMutationQueue.shouldDrop(httpStatusCode: code) {
                SharedStore.shared.mutateIfAccountMatches(expectedAccountKey: accountKey) { state in
                    if code == 404, state.pendingMutations.contains(where: { $0.itemId == itemId && $0.kind == .create }) {
                        return
                    }
                    state.pendingMutations.removeAll { $0.id == mut.id }
                }
            }
        } catch {
            // Leave queued in pendingMutations for next foreground sync.
        }
        return .result()
    }
}

struct CycleAutonomyModeIntent: AppIntent {
    static let title: LocalizedStringResource = "Cycle Autonomy Mode"
    static let description = IntentDescription("Switch Meeker between Manual, Consent, and Auto modes directly from your widget.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    func perform() async throws -> some IntentResult {
        guard !isAppBiometricLockEnabled() else { return .result() }
        let initialState = SharedStore.shared.load()
        guard !initialState.isReadOnlySnapshot else { return .result() }
        let accountKey = AccountSession.key(for: initialState.cloudSettings)
        var updatedPreferences = initialState.preferences
        let updated = SharedStore.shared.mutateIfAccountMatches(expectedAccountKey: accountKey) { state in
            let nowISO = DateFormatting.isoString()
            state.preferences.autonomyMode = state.preferences.autonomyMode.next
            state.preferences.updatedAt = nowISO
            state.lastLocalMutationAtISO = nowISO
            updatedPreferences = state.preferences
        }
        guard updated else { return .result() }
        notifyWidgetsAndApp(target: .quickCaptureOnly)
        let preferencesToSync = updatedPreferences
        _ = try? await runAuthedIntentCall(
            expectedAccountKey: accountKey,
            fallbackSettings: initialState.cloudSettings
        ) { api in
            try await api.updatePreferences(preferencesToSync)
        }
        return .result()
    }
}

struct CycleWidgetFilterIntent: AppIntent {
    static let title: LocalizedStringResource = "Switch Widget Filter"
    static let description = IntentDescription("Switch the Today widget between today’s tasks and all open tasks.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    func perform() async throws -> some IntentResult {
        guard !isAppBiometricLockEnabled() else { return .result() }
        SharedStore.shared.mutate { state in
            state.widgetFilter = state.widgetFilter == .all ? .today : .all
        }
        notifyWidgetsAndApp(target: .todayFilterOnly)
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
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Thought", requestValueDialog: IntentDialog("What's on your mind?"))
    var thought: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard !isAppBiometricLockEnabled() else {
            return .result(dialog: IntentDialog(stringLiteral: meekerAppLockedDialog))
        }
        let trimmed = thought.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .result(dialog: "Tell me what you'd like Meeker to capture.")
        }

        let state = SharedStore.shared.load()
        guard !state.isReadOnlySnapshot else {
            return .result(dialog: "I couldn’t open Meeker. Open the app and try again.")
        }
        let accountKey = AccountSession.key(for: state.cloudSettings)

        let startedAt = DateFormatting.isoString()
        let cloudCapture: QuickCaptureResponse?
        do {
            cloudCapture = try await runAuthedIntentCall(
                expectedAccountKey: accountKey,
                fallbackSettings: state.cloudSettings
            ) { api in
                try await api.quickCapture(text: trimmed, source: "siri")
            }
        } catch is CancellationError {
            return .result(dialog: "I couldn’t save that thought. Open Meeker and try again.")
        } catch {
            cloudCapture = nil
        }

        if let cloud = cloudCapture {
            let mirrored = SharedStore.shared.applyShortcut(matching: state) { s in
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
            guard mirrored != nil else {
                return .result(dialog: "Saved in the cloud. Open Meeker to sync this device.")
            }
            let hasPending = cloud.actionItems.contains { $0.status == .pending }
            notifyWidgetsAndApp(
                target: .forActionMutation(affectsPendingSuggestions: hasPending, affectsFocusSession: false)
            )
            return .result(dialog: IntentDialog(stringLiteral: cloud.spokenSummary))
        }

        // Offline local fallback so Siri Shortcuts still work without connectivity.
        let sessionId = "siri_\(UUID().uuidString.lowercased())"
        let parsed = LocalFallbackParser.analyze(text: trimmed, sessionId: sessionId, userId: state.cloudSettings.userId)
        let savedAtISO = DateFormatting.isoString()
        let saved = SharedStore.shared.applyShortcut(matching: state) { s in
            s.actionItems.insert(contentsOf: parsed.items, at: 0)
            for item in parsed.items {
                s.pendingMutations = OfflineMutationQueue.enqueue(
                    PendingCloudMutation(itemId: item.id, kind: .create),
                    into: s.pendingMutations
                )
            }
            var session = MeekerSession(
                id: sessionId,
                userId: state.cloudSettings.userId,
                title: String(trimmed.prefix(48)),
                rawText: trimmed,
                liveSummary: parsed.liveSummary,
                ideasSummary: parsed.ideasSummary,
                actionItemIds: parsed.items.map(\.id),
                createdAt: savedAtISO,
                updatedAt: savedAtISO
            )
            session.pendingMemorySync = true
            s.sessions.insert(session, at: 0)
            s.lastLocalMutationAtISO = savedAtISO
        }
        guard saved != nil else {
            return .result(dialog: "I couldn’t save that thought. Open Meeker and try again.")
        }
        let hasPending = parsed.items.contains { $0.status == .pending }
        notifyWidgetsAndApp(
            target: .forActionMutation(affectsPendingSuggestions: hasPending, affectsFocusSession: false)
        )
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
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Question", requestValueDialog: IntentDialog("What would you like to recall?"))
    var question: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard !isAppBiometricLockEnabled() else {
            return .result(dialog: IntentDialog(stringLiteral: meekerAppLockedDialog))
        }
        let state = SharedStore.shared.load()
        let accountKey = AccountSession.key(for: state.cloudSettings)

        let sessions = state.sessions.filter { $0.userId == state.cloudSettings.userId }
        let local = MemorySearch.matches(query: question, sessions: sessions, limit: 1).first
        if let local, sessions.contains(where: { $0.id == local.sessionId && $0.pendingMemorySync == true }) {
            return .result(dialog: IntentDialog(stringLiteral: MemorySearch.excerptAnswer(local)))
        }
        let response = try? await runAuthedIntentCall(
            expectedAccountKey: accountKey,
            fallbackSettings: state.cloudSettings
        ) { api in
            try await api.retrieveMemory(query: question)
        }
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
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard !isAppBiometricLockEnabled() else {
            return .result(dialog: IntentDialog(stringLiteral: meekerAppLockedDialog))
        }
        let state = SharedStore.shared.load()
        let accountKey = AccountSession.key(for: state.cloudSettings)

        if let briefing = try? await runAuthedIntentCall(
            expectedAccountKey: accountKey,
            fallbackSettings: state.cloudSettings,
            { api in
                try await api.fetchDailyBriefing(useAI: false)
            }
        ) {
            var lines = ["\(briefing.greeting). \(briefing.headline)."]
            if !briefing.focusBullets.isEmpty {
                lines.append(contentsOf: briefing.focusBullets.prefix(3))
            }
            return .result(dialog: IntentDialog(stringLiteral: lines.joined(separator: " ")))
        }

        let deviceAgenda = await WidgetEventKitBridge.shared.loadDeviceAgenda(
            preferences: state.preferences,
            actions: state.actionItems
        )
        let snap = WidgetAgenda(state, deviceAgenda: deviceAgenda).snapshot(at: Date())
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
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Task", requestValueDialog: IntentDialog("What task should I add?"))
    var taskTitle: String

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard !isAppBiometricLockEnabled() else {
            return .result(dialog: IntentDialog(stringLiteral: meekerAppLockedDialog))
        }
        let cleaned = taskTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            return .result(dialog: "Tell me the task you'd like to add to Meeker.")
        }

        let state = SharedStore.shared.load()
        let priority = ActionPriority.infer(from: cleaned)
        let nowISO = DateFormatting.isoString()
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
        let saved = SharedStore.shared.applyShortcut(matching: state) { s in
            s.actionItems.insert(item, at: 0)
            s.pendingMutations = OfflineMutationQueue.enqueue(createMut, into: s.pendingMutations)
            s.lastLocalMutationAtISO = nowISO
        }
        guard let saved else {
            return .result(dialog: "I couldn’t save that task. Open Meeker and try again.")
        }
        notifyWidgetsAndApp()

        let accountKey = AccountSession.key(for: saved.cloudSettings)
        if let serverItem = try? await runAuthedIntentCall(
            expectedAccountKey: accountKey,
            fallbackSettings: saved.cloudSettings,
            { api in
                try await api.createAction(item)
            }
        ), serverItem.id == item.id {
            let synced = SharedStore.shared.applyShortcut(matching: saved) { s in
                guard let pending = s.pendingMutations.firstIndex(where: { $0.id == createMut.id }) else { return }
                s.pendingMutations.remove(at: pending)
                // A foreground edit may have landed while the create was in flight.
                if let index = s.actionItems.firstIndex(of: item) {
                    s.actionItems[index] = serverItem
                }
            }
            if synced != nil { reloadWidgets(for: .actionsAndBriefing) }
        }

        let prioNote = priority >= .high ? " as \(priority.displayName.lowercased()) priority" : ""
        return .result(dialog: IntentDialog(stringLiteral: "Added \"\(cleaned)\"\(prioNote) to your Meeker tasks."))
    }
}

// MARK: - Apple Focus Mode Filter (iOS, iPadOS & macOS System Focus)

struct MeekerFocusFilterIntent: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Set Meeker Focus Filter"
    static let description = IntentDescription("Filter Meeker tasks by tag or priority and quiet non-urgent alerts when a Focus mode is active.")

    @Parameter(title: "Focus Tag", description: "Only show tasks carrying this tag (for example, work or personal).")
    var tagFilter: String?

    @Parameter(title: "High & Urgent Only", default: false)
    var highPriorityOnly: Bool

    @Parameter(title: "Quiet Non-Urgent Alerts", default: false)
    var quietNotifications: Bool

    var displayRepresentation: DisplayRepresentation {
        var parts: [String] = []
        if let tag = tagFilter?.trimmingCharacters(in: .whitespacesAndNewlines), !tag.isEmpty {
            parts.append("#\(tag.trimmingCharacters(in: CharacterSet(charactersIn: "#")))")
        }
        if highPriorityOnly { parts.append("High & Urgent") }
        if quietNotifications { parts.append("Quiet Alerts") }
        let subtitle = parts.isEmpty ? "Show all tasks" : parts.joined(separator: " · ")
        return DisplayRepresentation(title: "Meeker Focus", subtitle: LocalizedStringResource(stringLiteral: subtitle))
    }

    func perform() async throws -> some IntentResult {
        let config = AppleFocusFilterConfig(
            tagFilter: tagFilter,
            highPriorityOnly: highPriorityOnly,
            quietNotifications: quietNotifications
        )
        AppleFocusFilterConfig.save(config)
        notifyWidgetsAndApp()
        return .result()
    }
}

// MARK: - First-Class Apple Shortcuts & Siri Entities

struct MeekerTaskEntity: AppEntity, Identifiable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Meeker Task")
    static let defaultQuery = MeekerTaskQuery()

    let id: String
    let title: String
    let subtitle: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: LocalizedStringResource(stringLiteral: title),
            subtitle: subtitle.isEmpty ? nil : LocalizedStringResource(stringLiteral: subtitle),
            image: .init(systemName: "checklist")
        )
    }

    init(item: ActionItem) {
        self.id = item.id
        self.title = item.title
        var meta: [String] = []
        if item.effectivePriority >= .high { meta.append(item.effectivePriority.displayName) }
        if let due = item.dueDate, !due.isEmpty { meta.append(due) }
        self.subtitle = meta.joined(separator: " · ")
    }
}

struct MeekerTaskQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [MeekerTaskEntity] {
        guard !isAppBiometricLockEnabled() else { return [] }
        let idSet = Set(identifiers)
        let state = SharedStore.shared.load()
        return state.actionItems
            .filter { $0.kind == .task && idSet.contains($0.id) && $0.status != .dismissed && $0.status != .undone }
            .map(MeekerTaskEntity.init)
    }

    func entities(matching string: String) async throws -> [MeekerTaskEntity] {
        guard !isAppBiometricLockEnabled() else { return [] }
        let state = SharedStore.shared.load()
        return AppleEntityLookup.openTasks(
            from: state.actionItems,
            matching: string,
            focusFilter: AppleFocusFilterConfig.load()
        ).map(MeekerTaskEntity.init)
    }

    func suggestedEntities() async throws -> [MeekerTaskEntity] {
        guard !isAppBiometricLockEnabled() else { return [] }
        let state = SharedStore.shared.load()
        return AppleEntityLookup.openTasks(
            from: state.actionItems,
            focusFilter: AppleFocusFilterConfig.load()
        ).map(MeekerTaskEntity.init)
    }
}

struct MeekerProjectEntity: AppEntity, Identifiable {
    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Meeker Project")
    static let defaultQuery = MeekerProjectQuery()

    let id: String
    let title: String
    let subtitle: String

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(
            title: LocalizedStringResource(stringLiteral: title),
            subtitle: subtitle.isEmpty ? nil : LocalizedStringResource(stringLiteral: subtitle),
            image: .init(systemName: "folder")
        )
    }

    init(item: ActionItem) {
        self.id = item.id
        self.title = item.title
        let summary = (item.condensedAnswer ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        self.subtitle = String(summary.prefix(70))
    }
}

struct MeekerProjectQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [MeekerProjectEntity] {
        guard !isAppBiometricLockEnabled() else { return [] }
        let idSet = Set(identifiers)
        let state = SharedStore.shared.load()
        return state.actionItems
            .filter { $0.kind == .searchQuery && idSet.contains($0.id) && $0.status != .dismissed && $0.status != .undone }
            .map(MeekerProjectEntity.init)
    }

    func entities(matching string: String) async throws -> [MeekerProjectEntity] {
        guard !isAppBiometricLockEnabled() else { return [] }
        let state = SharedStore.shared.load()
        return AppleEntityLookup.activeProjects(from: state.actionItems, matching: string)
            .map(MeekerProjectEntity.init)
    }

    func suggestedEntities() async throws -> [MeekerProjectEntity] {
        guard !isAppBiometricLockEnabled() else { return [] }
        let state = SharedStore.shared.load()
        return AppleEntityLookup.activeProjects(from: state.actionItems)
            .map(MeekerProjectEntity.init)
    }
}

// MARK: - Focus Timer, Entity Action & Deep-Launch Intents

struct StartFocusTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Start Focus Timer in Meeker"
    static let description = IntentDescription("Start a focused work sprint on a Meeker task.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Task")
    var task: MeekerTaskEntity?

    @Parameter(title: "Minutes", default: 25)
    var minutes: Int

    init() { self.minutes = 25 }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard !isAppBiometricLockEnabled() else {
            return .result(dialog: IntentDialog(stringLiteral: meekerAppLockedDialog))
        }
        guard let session = SharedStore.shared.startFocusTimer(itemId: task?.id, minutes: minutes) else {
            return .result(dialog: "You don’t have an open task ready to focus on in Meeker.")
        }
        await syncAllFocusSurfaces(session)
        return .result(dialog: IntentDialog(stringLiteral: "Started a \(session.totalDurationSeconds / 60)-minute focus sprint on \"\(session.itemTitle)\"."))
    }
}

struct ToggleFocusTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Pause or Resume Meeker Focus"
    static let description = IntentDescription("Pause an active Meeker Focus timer or resume a paused one.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    init() {}

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard !isAppBiometricLockEnabled() else {
            return .result(dialog: IntentDialog(stringLiteral: meekerAppLockedDialog))
        }
        guard let updated = SharedStore.shared.toggleActiveFocusTimer() else {
            return .result(dialog: "There’s no active Meeker Focus timer right now.")
        }
        await syncAllFocusSurfaces(updated)
        let status = updated.isPaused ? "Paused" : "Resumed"
        return .result(dialog: IntentDialog(stringLiteral: "\(status) your Meeker Focus timer with \(updated.formattedRemaining()) left."))
    }
}

struct ExtendFocusTimerIntent: AppIntent {
    static let title: LocalizedStringResource = "Extend Meeker Focus Timer"
    static let description = IntentDescription("Add 5 minutes to the active Meeker Focus timer from the Dynamic Island or Lock Screen.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Minutes", default: 5)
    var minutes: Int

    init() { self.minutes = 5 }
    init(minutes: Int) { self.minutes = minutes }

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard !isAppBiometricLockEnabled() else {
            return .result(dialog: IntentDialog(stringLiteral: meekerAppLockedDialog))
        }
        guard let updated = SharedStore.shared.extendActiveFocusTimer(minutes: minutes) else {
            return .result(dialog: "There’s no active Meeker Focus timer to extend.")
        }
        await syncAllFocusSurfaces(updated)
        return .result(dialog: IntentDialog(stringLiteral: "Added \(minutes) minutes to your Meeker Focus timer."))
    }
}

struct CompleteTaskEntityIntent: AppIntent {
    static let title: LocalizedStringResource = "Complete Meeker Task"
    static let description = IntentDescription("Mark a specific Meeker task complete.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Task")
    var task: MeekerTaskEntity

    init() {}

    func perform() async throws -> some IntentResult & ProvidesDialog {
        guard !isAppBiometricLockEnabled() else {
            return .result(dialog: IntentDialog(stringLiteral: meekerAppLockedDialog))
        }
        let toggle = ToggleTaskCompletionIntent(itemId: task.id)
        _ = try await toggle.perform()
        return .result(dialog: IntentDialog(stringLiteral: "Updated \"\(task.title)\" in Meeker."))
    }
}

struct StartVoiceCaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "Speak a Thought in Meeker"
    static let description = IntentDescription("Open Meeker and start voice dictation immediately.")
    static let openAppWhenRun: Bool = true

    init() {}

    func perform() async throws -> some IntentResult & OpensIntent {
        return .result(opensIntent: OpenURLIntent(URL(string: "meeker://capture?autostart=true")!))
    }
}

struct StartLiveTalkIntent: AppIntent {
    static let title: LocalizedStringResource = "Talk Live with Meeker"
    static let description = IntentDescription("Launch Meeker directly into a live voice and camera conversation.")
    static let openAppWhenRun: Bool = true

    init() {}

    func perform() async throws -> some IntentResult & OpensIntent {
        return .result(opensIntent: OpenURLIntent(AppleCommandRoute.openLiveCompanion.url))
    }
}

struct StartSnapTutorIntent: AppIntent {
    static let title: LocalizedStringResource = "Snap & Tutor in Meeker"
    static let description = IntentDescription("Launch Meeker Live Camera ready to photograph an assignment and build a worked tutorial.")
    static let openAppWhenRun: Bool = true

    init() {}

    func perform() async throws -> some IntentResult & OpensIntent {
        return .result(opensIntent: OpenURLIntent(AppleCommandRoute.openSnapTutor.url))
    }
}

struct SetFocusRunningControlIntent: SetValueIntent {
    static let title: LocalizedStringResource = "Toggle Meeker Focus Timer"
    static let description = IntentDescription("Start, pause, or resume your Meeker Focus timer from Control Center.")
    static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    @Parameter(title: "Focus Active")
    var value: Bool

    init() { self.value = false }
    init(value: Bool) { self.value = value }

    func perform() async throws -> some IntentResult {
        guard !isAppBiometricLockEnabled() else {
            reloadFocusControlCenter()
            return .result()
        }
        if let updated = SharedStore.shared.setFocusTimerRunning(value) {
            await syncAllFocusSurfaces(updated)
        } else {
            reloadFocusControlCenter()
        }
        return .result()
    }
}
