import AppIntents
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
    let focusBadge: String?
    let showCalendarBanner: Bool

    init(agenda: WidgetAgenda, date: Date = Date(), showCalendarBanner: Bool = true) {
        self.date = date
        snapshot = agenda.snapshot(at: date)
        filter = agenda.filter
        tasks = Array(agenda.visibleTasks(at: date).prefix(5))
        schedule = agenda.schedule(at: date)
        suggestionCount = agenda.suggestionCount
        focusBadge = agenda.activeFocusBadge
        self.showCalendarBanner = showCalendarBanner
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
        completion(context.isPreview ? .placeholder : MeekerWidgetEntry(agenda: WidgetAgenda(SharedStore.shared.seedStarterDataIfNeeded(), focusFilter: AppleFocusFilterConfig.load())))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<MeekerWidgetEntry>) -> Void) {
        Task {
            await Self.refreshFromCloudIfAvailable()
            let agenda = WidgetAgenda(SharedStore.shared.seedStarterDataIfNeeded(), focusFilter: AppleFocusFilterConfig.load())
            let now = Date()
            let window = agenda.timeline(from: now, through: now.addingTimeInterval(900))
            let entries = window.dates.map {
                MeekerWidgetEntry(agenda: agenda, date: $0)
            }
            completion(Timeline(entries: entries, policy: .after(window.refresh)))
        }
    }

    /// Attempts a single forced Firebase token refresh after an HTTP 401 and returns
    /// an updated widget-fenced baseline snapshot only if no concurrent foreground or
    /// account mutation intervened beyond the token refresh itself.
    private static func forceRefreshWidgetSnapshot(
        from expected: SharedStore.PersistedState,
        expectedAccountKey: String,
        session: URLSession
    ) async -> SharedStore.PersistedState? {
        guard let result = await MeekerAPIClient.clientWithFreshFirebaseToken(
            store: .shared,
            expectedAccountKey: expectedAccountKey,
            forceRefresh: true,
            session: session
        ), result.refreshed else {
            return nil
        }
        let reloaded = SharedStore.shared.load()
        guard !reloaded.isReadOnlySnapshot,
              AccountSession.key(for: reloaded.cloudSettings) == expectedAccountKey,
              reloaded.stateVersion == expected.stateVersion + 1,
              reloaded.cloudSettings == result.client.settings,
              reloaded.pendingMutations == expected.pendingMutations,
              reloaded.actionItems == expected.actionItems,
              reloaded.matchesWidgetRefresh(reloaded) else {
            return nil
        }
        return reloaded
    }

    private static func executeWidgetMutation(
        _ mutation: PendingCloudMutation,
        localItem: ActionItem,
        using client: MeekerAPIClient
    ) async throws -> ActionItem? {
        switch mutation.kind {
        case .create:
            return try await client.createAction(localItem)
        case .approve:
            return try await client.approveAction(id: mutation.itemId).item
        case .complete, .uncomplete:
            return try await client.completeAction(id: mutation.itemId, completed: mutation.kind == .complete).item
        case .undo:
            return try await client.undoAction(id: mutation.itemId).item
        case .dismiss:
            return try await client.patchAction(
                id: mutation.itemId,
                patch: ActionItemPatch(status: .dismissed)
            ).item
        case .update:
            return try await client.patchAction(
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
    }

    /// Best-effort 3-second Cloud Run sync: drains queued offline widget mutations and pulls authoritative
    /// remote updates when the foreground app is NOT actively mutating state.
    static func refreshFromCloudIfAvailable() async {
        let now = Date()
        var initial = SharedStore.shared.load()
        guard !Task.isCancelled,
              !initial.isReadOnlySnapshot,
              initial.cloudSettings.shortAccountTag != nil,
              !initial.cloudSettings.serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }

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

        let expectedAccountKey = AccountSession.key(for: initial.cloudSettings)

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 3
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }

        // Proactively refresh an expired/expiring Firebase ID token so widgets stay synced > 60 min
        // after the main app was last opened, while keeping account-switch fencing intact.
        guard let preflight = await MeekerAPIClient.clientWithFreshFirebaseToken(
            store: .shared,
            expectedAccountKey: expectedAccountKey,
            forceRefresh: false,
            session: session
        ) else {
            return
        }
        let claimNow: Date
        if preflight.refreshed {
            let refreshedState = SharedStore.shared.load()
            guard AccountSession.key(for: refreshedState.cloudSettings) == expectedAccountKey else { return }
            initial = refreshedState
            claimNow = Date()
            if let lastMutISO = initial.lastLocalMutationAtISO,
               let lastMutDate = DateFormatting.parseISO(lastMutISO),
               claimNow.timeIntervalSince(lastMutDate) < 12 {
                return
            }
            if initial.pendingMutations.isEmpty,
               let lastFetchISO = initial.lastWidgetCloudFetchISO,
               let lastFetchDate = DateFormatting.parseISO(lastFetchISO),
               claimNow.timeIntervalSince(lastFetchDate) < 60 {
                return
            }
        } else {
            claimNow = now
        }

        guard initial.matchesWidgetRefresh(initial, now: claimNow) else { return }

        // Stamp fetch claim atomically under cross-process flock before hitting the network.
        let nowISO = DateFormatting.isoString(claimNow)
        let claim = SharedStore.shared.applyWidgetRefresh(matching: initial) { persisted in
            persisted.lastWidgetCloudFetchISO = nowISO
        }

        guard let claimed = claim else { return }

        // Enforce a single overall wall-clock budget (~2.5s) across the entire widget refresh
        // so sequential mutation retries cannot stall WidgetKit past its extension deadline.
        let refreshDeadline = ProcessInfo.processInfo.systemUptime + 2.5

        // Drain up to 5 queued offline mutations within the extension budget.
        let queued = Array(claimed.pendingMutations.prefix(5))
        var expected = claimed
        var didForceRefresh = false
        if !queued.isEmpty {
            var client = MeekerAPIClient(widgetStore: SharedStore.shared, matching: expected, session: session)
            var completedIds: Set<String> = []
            var droppedDismissItemIds: Set<String> = []
            var failedIds: [String] = []
            var updatedItems: [ActionItem] = []

            for mutation in queued {
                if ProcessInfo.processInfo.systemUptime >= refreshDeadline { break }
                // Never send another account's local fields, even when a queued
                // mutation happens to reference the same action identifier.
                var matches = expected.actionItems.lazy.filter { $0.id == mutation.itemId }.makeIterator()
                guard let localItem = matches.next() else {
                    // Item no longer exists locally — drop orphaned mutation so it cannot deadlock widget sync forever.
                    completedIds.insert(mutation.id)
                    continue
                }
                guard matches.next() == nil else {
                    // Duplicate local ID — skip without deadlocking the entire queue.
                    completedIds.insert(mutation.id)
                    continue
                }
                guard localItem.userId == expected.cloudSettings.userId else {
                    // Stale cross-UID mutation (e.g., anonymous-to-Google migration) — drop so widget sync unblocks.
                    completedIds.insert(mutation.id)
                    continue
                }
                do {
                    let reply: ActionItem?
                    do {
                        reply = try await Self.executeWidgetMutation(mutation, localItem: localItem, using: client)
                    } catch let apiErr as MeekerAPIError where apiErr.isUnauthorized && !didForceRefresh {
                        didForceRefresh = true
                        guard let refreshedSnapshot = await Self.forceRefreshWidgetSnapshot(
                            from: expected,
                            expectedAccountKey: expectedAccountKey,
                            session: session
                        ) else {
                            break
                        }
                        expected = refreshedSnapshot
                        client = MeekerAPIClient(widgetStore: SharedStore.shared, matching: expected, session: session)
                        reply = try await Self.executeWidgetMutation(mutation, localItem: localItem, using: client)
                    }
                    if let reply {
                        guard reply.userId == expected.cloudSettings.userId, reply.id == mutation.itemId else { break }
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
                let afterFlush = SharedStore.shared.applyWidgetRefresh(matching: expected) { persisted in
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
        guard expected.pendingMutations.isEmpty,
              ProcessInfo.processInfo.systemUptime < refreshDeadline else { return }
        var client = MeekerAPIClient(widgetStore: SharedStore.shared, matching: expected, session: session)
        let remoteActions: [ActionItem]
        do {
            remoteActions = try await client.fetchActions()
        } catch let apiErr as MeekerAPIError where apiErr.isUnauthorized && !didForceRefresh {
            didForceRefresh = true
            guard let refreshedSnapshot = await Self.forceRefreshWidgetSnapshot(
                from: expected,
                expectedAccountKey: expectedAccountKey,
                session: session
            ) else {
                return
            }
            expected = refreshedSnapshot
            client = MeekerAPIClient(widgetStore: SharedStore.shared, matching: expected, session: session)
            guard let retried = try? await client.fetchActions() else { return }
            remoteActions = retried
        } catch {
            return
        }
        guard remoteActions.allSatisfy({ $0.userId == expected.cloudSettings.userId }) else { return }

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

enum TodayWidgetScopeOption: String, AppEnum {
    case automatic
    case today
    case allOpen
    case pinnedOnly
    case highPriority

    static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Task Scope")
    static let caseDisplayRepresentations: [TodayWidgetScopeOption: DisplayRepresentation] = [
        .automatic: "Automatic",
        .today: "Today & Overdue",
        .allOpen: "All Open Tasks",
        .pinnedOnly: "Pinned Only",
        .highPriority: "High & Urgent",
    ]

    var preset: TodayWidgetPreset {
        TodayWidgetPreset(rawValue: rawValue) ?? .automatic
    }
}

struct TodayWidgetConfigurationIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Configure Meeker Today"
    static let description = IntentDescription("Choose which tasks and calendar details appear in this widget.")

    @Parameter(title: "Scope", default: .automatic)
    var scope: TodayWidgetScopeOption

    @Parameter(title: "Tag Filter")
    var tagFilter: String?

    @Parameter(title: "Show Next Calendar Event", default: true)
    var showCalendar: Bool
}

struct MeekerConfigurableTimelineProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> MeekerWidgetEntry {
        .placeholder
    }

    func snapshot(for configuration: TodayWidgetConfigurationIntent, in context: Context) async -> MeekerWidgetEntry {
        if context.isPreview { return .placeholder }
        let agenda = WidgetAgenda(
            SharedStore.shared.seedStarterDataIfNeeded(),
            focusFilter: AppleFocusFilterConfig.load(),
            preset: configuration.scope.preset,
            customTag: configuration.tagFilter
        )
        return MeekerWidgetEntry(agenda: agenda, showCalendarBanner: configuration.showCalendar)
    }

    func timeline(for configuration: TodayWidgetConfigurationIntent, in context: Context) async -> Timeline<MeekerWidgetEntry> {
        await MeekerTimelineProvider.refreshFromCloudIfAvailable()
        let agenda = WidgetAgenda(
            SharedStore.shared.seedStarterDataIfNeeded(),
            focusFilter: AppleFocusFilterConfig.load(),
            preset: configuration.scope.preset,
            customTag: configuration.tagFilter
        )
        let now = Date()
        let window = agenda.timeline(from: now, through: now.addingTimeInterval(900))
        let entries = window.dates.map {
            MeekerWidgetEntry(agenda: agenda, date: $0, showCalendarBanner: configuration.showCalendar)
        }
        return Timeline(entries: entries, policy: .after(window.refresh))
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
