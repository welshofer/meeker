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
    let tasks: [ActionItem]
    let schedule: [WidgetAgenda.Event]
    let suggestionCount: Int

    init(agenda: WidgetAgenda, date: Date = Date()) {
        self.date = date
        snapshot = agenda.snapshot(at: date)
        filter = agenda.filter
        tasks = Array(agenda.visibleTasks(at: date).prefix(5))
        schedule = agenda.schedule(at: date)
        suggestionCount = agenda.suggestionCount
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
        return MeekerWidgetEntry(agenda: WidgetAgenda(seeded))
    }
}

struct MeekerTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> MeekerWidgetEntry {
        .placeholder
    }

    func getSnapshot(in context: Context, completion: @escaping (MeekerWidgetEntry) -> Void) {
        completion(context.isPreview ? .placeholder : MeekerWidgetEntry(agenda: WidgetAgenda(SharedStore.shared.seedStarterDataIfNeeded())))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<MeekerWidgetEntry>) -> Void) {
        Task {
            await Self.refreshFromCloudIfAvailable()
            let agenda = WidgetAgenda(SharedStore.shared.seedStarterDataIfNeeded())
            let now = Date()
            let window = agenda.timeline(from: now, through: now.addingTimeInterval(900))
            let entries = window.dates.map {
                MeekerWidgetEntry(agenda: agenda, date: $0)
            }
            completion(Timeline(entries: entries, policy: .after(window.refresh)))
        }
    }

    /// Best-effort 3-second Cloud Run sync: drains queued offline widget mutations and pulls authoritative
    /// remote updates when the foreground app is NOT actively mutating state.
    private static func refreshFromCloudIfAvailable() async {
        let now = Date()
        let initial = SharedStore.shared.load()
        guard initial.matchesWidgetRefresh(initial, now: now) else { return }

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
        let claim = SharedStore.shared.applyWidgetRefresh(matching: initial) { persisted in
            persisted.lastWidgetCloudFetchISO = nowISO
        }

        guard let claimed = claim else { return }
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 3
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        // Drain up to 5 queued offline mutations within the 3-second extension budget.
        let queued = Array(claimed.pendingMutations.prefix(5))
        var expected = claimed
        if !queued.isEmpty {
            let client = MeekerAPIClient(widgetStore: SharedStore.shared, matching: claimed, session: session)
            var completedIds: Set<String> = []
            var droppedDismissItemIds: Set<String> = []
            var failedIds: [String] = []
            var updatedItems: [ActionItem] = []

            for mutation in queued {
                // Never send another account's local fields, even when a queued
                // mutation happens to reference the same action identifier.
                var matches = claimed.actionItems.lazy.filter { $0.id == mutation.itemId }.makeIterator()
                guard let localItem = matches.next() else {
                    if mutation.kind == .create || mutation.kind == .update {
                        completedIds.insert(mutation.id)
                        continue
                    }
                    break
                }
                guard matches.next() == nil, localItem.userId == claimed.cloudSettings.userId else { break }
                do {
                    let reply: ActionItem?
                    switch mutation.kind {
                    case .create:
                        reply = try await client.createAction(localItem)
                    case .approve:
                        reply = try await client.approveAction(id: mutation.itemId).item
                    case .complete, .uncomplete:
                        reply = try await client.completeAction(id: mutation.itemId, completed: mutation.kind == .complete).item
                    case .undo:
                        reply = try await client.undoAction(id: mutation.itemId).item
                    case .dismiss:
                        reply = try await client.patchAction(
                            id: mutation.itemId,
                            patch: ActionItemPatch(status: .dismissed)
                        ).item
                    case .update:
                        reply = try await client.patchAction(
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
                        ).item
                    }
                    if let reply {
                        guard reply.userId == claimed.cloudSettings.userId, reply.id == mutation.itemId else { break }
                        updatedItems.append(reply)
                    }
                    completedIds.insert(mutation.id)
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
                let afterFlush = SharedStore.shared.applyWidgetRefresh(matching: claimed) { persisted in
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
                guard let afterFlush else { return }
                expected = afterFlush
            }
        }

        // Carry our own successful writes forward. A new arbitrary snapshot
        // must never become the baseline for requests made by an older client.
        let client = MeekerAPIClient(widgetStore: SharedStore.shared, matching: expected, session: session)
        guard expected.pendingMutations.isEmpty,
              let remoteActions = try? await client.fetchActions(),
              remoteActions.allSatisfy({ $0.userId == expected.cloudSettings.userId }) else { return }

        SharedStore.shared.applyWidgetRefresh(matching: expected) { persisted in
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
