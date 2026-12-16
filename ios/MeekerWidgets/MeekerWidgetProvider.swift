import MeekerCore
import SwiftUI
import WidgetKit

extension ActionItem {
    var todayWidgetLink: URL {
        URL(string: "meeker://today")!.appending(queryItems: [URLQueryItem(name: "id", value: id)])
    }
}

struct MeekerWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot
    let filter: WidgetFilterMode
    let allItems: [ActionItem]
    let suggestionCount: Int

    init(state: SharedStore.PersistedState, date: Date = Date()) {
        self.date = date
        snapshot = state.agendaSnapshot(at: date)
        // Older installations may have saved the retired review filter.
        filter = state.widgetFilter == .all ? .all : .today
        allItems = state.agendaItems
        suggestionCount = state.actionItems.filter { $0.status == .pending && !$0.isAnyBackgroundJobActive }.count
    }

    static var placeholder: MeekerWidgetEntry {
        let seeded = SharedStore.PersistedState(
            actionItems: [
                ActionItem(
                    id: "ph_1",
                    kind: .calendarEvent,
                    title: "Sync with Alex",
                    status: .scheduled,
                    start: DateFormatting.localISOString(Date().addingTimeInterval(3600)),
                    explicitCommand: true
                ),
                ActionItem(
                    id: "ph_2",
                    kind: .task,
                    title: "Renew passport",
                    status: .pending,
                    dueDate: DateFormatting.ymdString(Date().addingTimeInterval(86400)),
                    explicitCommand: true
                ),
                ActionItem(
                    id: "ph_3",
                    kind: .task,
                    title: "Grab oat milk",
                    status: .created,
                    dueDate: DateFormatting.ymdString()
                ),
            ]
        )
        return MeekerWidgetEntry(state: seeded)
    }
}

struct MeekerTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> MeekerWidgetEntry {
        .placeholder
    }

    func getSnapshot(in context: Context, completion: @escaping (MeekerWidgetEntry) -> Void) {
        completion(loadEntry())
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<MeekerWidgetEntry>) -> Void) {
        Task {
            await Self.refreshFromCloudIfAvailable()
            let entry = Self.loadEntry()
            let nextRefresh = Self.nextRefreshDate(for: entry, now: Date())
            completion(Timeline(entries: [entry], policy: .after(nextRefresh)))
        }
    }

    private func loadEntry() -> MeekerWidgetEntry {
        Self.loadEntry()
    }

    private static func loadEntry() -> MeekerWidgetEntry {
        let state = SharedStore.shared.seedStarterDataIfNeeded()
        return MeekerWidgetEntry(state: state)
    }

    /// Schedules the next WidgetKit reload right after an imminent calendar event starts (within 15 min)
    /// so Lock/Home Screen widgets transition promptly without over-polling.
    private static func nextRefreshDate(for entry: MeekerWidgetEntry, now: Date) -> Date {
        let defaultRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: now) ?? now.addingTimeInterval(900)
        guard let nextStart = entry.snapshot.nextEvent?.start,
              let startDate = DateFormatting.parseISO(nextStart) else {
            return defaultRefresh
        }
        let delta = startDate.timeIntervalSince(now)
        if delta >= 60 && delta < 870 {
            return startDate.addingTimeInterval(30)
        }
        return defaultRefresh
    }

    /// Best-effort 3-second Cloud Run sync: drains queued offline widget mutations and pulls authoritative
    /// remote updates when the foreground app is NOT actively mutating state.
    private static func refreshFromCloudIfAvailable() async {
        let now = Date()
        let initial = SharedStore.shared.load()
        guard let token = initial.cloudSettings.firebaseIdToken,
              !token.isEmpty,
              !initial.cloudSettings.needsFirebaseTokenRefresh() else { return }

        // 1. Respect foreground app / AppIntent cooldown: if a local mutation happened within the last 12s,
        //    the foreground app or intent already owns the live HTTP call and wrote fresh state to SharedStore.
        //    Running a concurrent widget flush or GET here would race against the in-flight PATCH!
        if let lastMutISO = initial.lastLocalMutationAtISO,
           let lastMutDate = DateFormatting.parseISO(lastMutISO),
           now.timeIntervalSince(lastMutDate) < 12 {
            return
        }

        // 2. Deduplicate concurrent widget timelines (Home + Lock Screen fire within ~200ms of each other):
        //    if another widget timeline already fetched from Cloud Run within the last 60s and no offline
        //    mutations are pending, skip redundant network traffic.
        if initial.pendingMutations.isEmpty,
           let lastFetchISO = initial.lastWidgetCloudFetchISO,
           let lastFetchDate = DateFormatting.parseISO(lastFetchISO),
           now.timeIntervalSince(lastFetchDate) < 60 {
            return
        }

        // Stamp fetch claim atomically under cross-process flock before hitting the network.
        let nowISO = ISO8601DateFormatter().string(from: now)
        let claimed = SharedStore.shared.mutate { persisted in
            persisted.lastWidgetCloudFetchISO = nowISO
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 3
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        let client = MeekerAPIClient(settings: claimed.cloudSettings, session: session, maxGetRetries: 0)

        // Drain up to 5 queued offline mutations within the 3-second extension budget.
        let queued = Array(claimed.pendingMutations.prefix(5))
        var hasUnflushedMutations = !queued.isEmpty
        if !queued.isEmpty {
            var completedIds: Set<String> = []
            var droppedDismissItemIds: Set<String> = []
            var failedIds: [String] = []
            var updatedItems: [ActionItem] = []

            for mutation in queued {
                do {
                    switch mutation.kind {
                    case .create:
                        guard let localItem = claimed.actionItems.first(where: { $0.id == mutation.itemId }) else {
                            completedIds.insert(mutation.id)
                            continue
                        }
                        let created = try await client.createAction(localItem)
                        completedIds.insert(mutation.id)
                        updatedItems.append(created)
                    case .approve:
                        let response = try await client.approveAction(id: mutation.itemId)
                        completedIds.insert(mutation.id)
                        if let item = response.item { updatedItems.append(item) }
                    case .complete:
                        let response = try await client.completeAction(id: mutation.itemId, completed: true)
                        completedIds.insert(mutation.id)
                        if let item = response.item { updatedItems.append(item) }
                    case .uncomplete:
                        let response = try await client.completeAction(id: mutation.itemId, completed: false)
                        completedIds.insert(mutation.id)
                        if let item = response.item { updatedItems.append(item) }
                    case .undo:
                        let response = try await client.undoAction(id: mutation.itemId)
                        completedIds.insert(mutation.id)
                        if let item = response.item { updatedItems.append(item) }
                    case .dismiss:
                        let response = try await client.patchAction(
                            id: mutation.itemId,
                            patch: ActionItemPatch(status: .dismissed)
                        )
                        completedIds.insert(mutation.id)
                        if let item = response.item { updatedItems.append(item) }
                    case .update:
                        guard let localItem = claimed.actionItems.first(where: { $0.id == mutation.itemId }) else {
                            completedIds.insert(mutation.id)
                            continue
                        }
                        let response = try await client.patchAction(
                            id: mutation.itemId,
                            patch: ActionItemPatch(
                                title: localItem.title,
                                notes: localItem.notes,
                                start: localItem.start,
                                end: localItem.end,
                                allDay: localItem.allDay,
                                timeZone: localItem.timeZone,
                                dueDate: localItem.dueDate,
                                pinned: localItem.pinned,
                                conflictWarning: localItem.conflictWarning,
                                priority: localItem.priority,
                                tags: localItem.tags
                            )
                        )
                        completedIds.insert(mutation.id)
                        if let item = response.item { updatedItems.append(item) }
                    }
                } catch let apiErr as MeekerAPIError {
                    if apiErr.isTransient || apiErr.isUnauthorized {
                        // Stop flushing immediately on offline/rate-limit/auth errors to preserve budget & queue.
                        break
                    }
                    if case .httpError(let code, _) = apiErr, (400..<500).contains(code), code != 429 {
                        completedIds.insert(mutation.id)
                        if mutation.kind == .dismiss {
                            droppedDismissItemIds.insert(mutation.itemId)
                        }
                    } else {
                        failedIds.append(mutation.id)
                    }
                } catch {
                    break
                }
            }

            if !completedIds.isEmpty || !failedIds.isEmpty || !updatedItems.isEmpty {
                let afterFlush = SharedStore.shared.mutate { persisted in
                    if !completedIds.isEmpty {
                        persisted.pendingMutations.removeAll { completedIds.contains($0.id) }
                    }
                    if !droppedDismissItemIds.isEmpty {
                        persisted.actionItems.removeAll { droppedDismissItemIds.contains($0.id) }
                    }
                    for failedId in failedIds {
                        persisted.pendingMutations = OfflineMutationQueue.markFailed(failedId, in: persisted.pendingMutations)
                    }
                    if !updatedItems.isEmpty {
                        persisted.actionItems = ActionSyncMerger.mergeActions(
                            local: persisted.actionItems,
                            remote: updatedItems,
                            pendingMutations: persisted.pendingMutations
                        )
                        SharedStore.pruneDailyBriefing(in: &persisted)
                    }
                }
                hasUnflushedMutations = !afterFlush.pendingMutations.isEmpty
            }
        }

        // Never pull a full GET /api/actions snapshot while offline mutations remain unflushed.
        guard !hasUnflushedMutations else { return }

        // Snapshot stateVersion right before GET so any concurrent app/intent mutation invalidates stale GET data.
        let preFetchVersion = SharedStore.shared.load().stateVersion
        guard let remoteActions = try? await client.fetchActions() else { return }

        SharedStore.shared.mutate { persisted in
            // Optimistic concurrency guard: discard GET snapshot if the user mutated state while GET was in flight!
            guard persisted.stateVersion == preFetchVersion, persisted.pendingMutations.isEmpty else { return }
            persisted.actionItems = ActionSyncMerger.mergeActions(
                local: persisted.actionItems,
                remote: remoteActions,
                pendingMutations: persisted.pendingMutations,
                authoritativeRemote: true
            )
            SharedStore.pruneDailyBriefing(in: &persisted)
            persisted.cloudSettings.lastSyncISO = ISO8601DateFormatter().string(from: Date())
        }
    }
}

enum WidgetPalette {
    static let amber = Color(red: 0.79, green: 0.27, blue: 0.04)
    static let sage = Color(red: 0.16, green: 0.58, blue: 0.43)
    static let cobalt = Color(red: 0.20, green: 0.46, blue: 0.82)
    static let darkSurface = LinearGradient(
        colors: [Color(red: 0.13, green: 0.12, blue: 0.11), Color(red: 0.21, green: 0.17, blue: 0.13)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}
