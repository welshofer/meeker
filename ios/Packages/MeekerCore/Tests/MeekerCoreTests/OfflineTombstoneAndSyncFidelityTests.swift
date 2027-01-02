import Foundation
import Testing
@testable import MeekerCore

@Suite("Offline Tombstone Preservation & Sync Fidelity (REL-3)")
struct OfflineTombstoneAndSyncFidelityTests {

    @Test("OfflineMutationQueue preserves queued .dismiss and .undo tombstones against .complete, .uncomplete, .approve, and .undo downgrade")
    func offlineQueuePreservesTerminalTombstones() {
        // 1. Queued .dismiss must survive .complete, .uncomplete, .approve, .undo, .create, .update
        var dismissedQueue = [PendingCloudMutation(id: "d1", itemId: "item-1", kind: .dismiss)]
        for kind: CloudMutationKind in [.complete, .uncomplete, .approve, .undo, .create, .update] {
            dismissedQueue = OfflineMutationQueue.enqueue(
                PendingCloudMutation(id: "try-\(kind.rawValue)", itemId: "item-1", kind: kind),
                into: dismissedQueue
            )
            #expect(dismissedQueue.map(\.id) == ["d1"])
            #expect(dismissedQueue.map(\.kind) == [.dismiss])
        }

        // 2. Queued .undo must survive .complete, .uncomplete, and .approve, while .dismiss supersedes .undo
        var undoneQueue = [PendingCloudMutation(id: "u1", itemId: "item-2", kind: .undo)]
        for kind: CloudMutationKind in [.complete, .uncomplete, .approve] {
            undoneQueue = OfflineMutationQueue.enqueue(
                PendingCloudMutation(id: "try-\(kind.rawValue)", itemId: "item-2", kind: kind),
                into: undoneQueue
            )
            #expect(undoneQueue.map(\.id) == ["u1"])
            #expect(undoneQueue.map(\.kind) == [.undo])
        }
        undoneQueue = OfflineMutationQueue.enqueue(
            PendingCloudMutation(id: "d2", itemId: "item-2", kind: .dismiss),
            into: undoneQueue
        )
        #expect(undoneQueue.map(\.id) == ["d2"])
        #expect(undoneQueue.map(\.kind) == [.dismiss])

        // 3. Negative control: without a tombstone, .create/.approve/.complete/.uncomplete coalesce normally
        var normalQueue: [PendingCloudMutation] = []
        normalQueue = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "n1", itemId: "item-3", kind: .create), into: normalQueue)
        normalQueue = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "n2", itemId: "item-3", kind: .approve), into: normalQueue)
        normalQueue = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "n3", itemId: "item-3", kind: .approve), into: normalQueue)
        normalQueue = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "n4", itemId: "item-3", kind: .complete), into: normalQueue)
        normalQueue = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "n5", itemId: "item-3", kind: .uncomplete), into: normalQueue)
        #expect(normalQueue.map(\.id) == ["n1", "n3", "n5"])
        #expect(normalQueue.map(\.kind) == [.create, .approve, .uncomplete])
    }

    @Test("ActionSyncMerger.reconcileSyncedSessionItems detects and pushes newer local metadata & recurrence edits")
    func reconcilePreservesNewerLocalMetadataAndRecurrence() {
        let baseServer = ActionItem(
            id: "act_meta_1",
            sessionId: "sess_meta",
            kind: .calendarEvent,
            title: "Architecture Review",
            notes: "Weekly sync",
            status: .scheduled,
            start: "2026-12-26T10:00:00",
            end: "2026-12-26T11:00:00",
            timeZone: "UTC",
            conflictWarning: "Overlaps standup",
            pinned: false,
            priority: .normal,
            tags: ["eng"],
            recurrence: .weekly,
            updatedAt: "2026-12-24T10:00:00Z"
        )

        // Newer local edits ONLY metadata + recurrence (title/notes/start/end/dueDate/allDay are identical)
        var newerLocal = baseServer
        newerLocal.timeZone = "America/Los_Angeles"
        newerLocal.priority = .urgent
        newerLocal.tags = ["eng", "launch"]
        newerLocal.pinned = true
        newerLocal.recurrence = .monthly
        newerLocal.conflictWarning = nil
        newerLocal.updatedAt = "2026-12-24T10:05:00Z"

        let rec = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: [baseServer],
            localSessionItems: [newerLocal]
        )
        let merged = rec.merged.first { $0.id == "act_meta_1" }
        #expect(merged?.timeZone == "America/Los_Angeles")
        #expect(merged?.priority == .urgent)
        #expect(merged?.tags == ["eng", "launch"])
        #expect(merged?.pinned == true)
        #expect(merged?.recurrence == .monthly)
        #expect(merged?.conflictWarning == nil)
        #expect(rec.mutationsToPush.map(\.id) == ["act_meta_1"])
        #expect(rec.mutationsToPush.first?.recurrence == .monthly)

        // Also verify recurrence-only edit when other fields match
        var recurrenceOnlyLocal = baseServer
        recurrenceOnlyLocal.recurrence = .daily
        recurrenceOnlyLocal.updatedAt = "2026-12-24T10:06:00Z"
        let recOnly = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: [baseServer],
            localSessionItems: [recurrenceOnlyLocal]
        )
        #expect(recOnly.merged.first?.recurrence == .daily)
        #expect(recOnly.mutationsToPush.map(\.id) == ["act_meta_1"])

        // Also verify completed local task preserves newer metadata edits
        let serverTask = ActionItem(
            id: "act_task_1",
            sessionId: "sess_meta",
            kind: .task,
            title: "Submit build",
            status: .pending,
            pinned: false,
            priority: .normal,
            tags: ["release"],
            recurrence: .weekly,
            updatedAt: "2026-12-24T10:00:00Z"
        )
        var completedLocal = serverTask
        completedLocal.status = .completed
        completedLocal.priority = .high
        completedLocal.tags = ["release", "testflight"]
        completedLocal.pinned = true
        completedLocal.recurrence = .monthly
        completedLocal.updatedAt = "2026-12-24T10:07:00Z"
        let recCompleted = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: [serverTask],
            localSessionItems: [completedLocal]
        )
        #expect(recCompleted.merged.first?.status == .completed)
        #expect(recCompleted.merged.first?.priority == .high)
        #expect(recCompleted.merged.first?.tags == ["release", "testflight"])
        #expect(recCompleted.merged.first?.pinned == true)
        #expect(recCompleted.merged.first?.recurrence == .monthly)

        // Negative control: when serverItem is newer, server metadata wins without emitting mutationsToPush
        var newerServer = baseServer
        newerServer.priority = .high
        newerServer.recurrence = .daily
        newerServer.updatedAt = "2026-12-24T12:00:00Z"
        var olderLocal = baseServer
        olderLocal.appleEventId = "ek_arch_1"
        olderLocal.updatedAt = "2026-12-24T11:00:00Z"
        let recServerWins = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: [newerServer],
            localSessionItems: [olderLocal]
        )
        #expect(recServerWins.merged.first?.priority == .high)
        #expect(recServerWins.merged.first?.recurrence == .daily)
        #expect(recServerWins.mutationsToPush.isEmpty)
        #expect(recServerWins.appleItemsToUpdate.map(\.id) == ["act_meta_1"])
    }

    @Test("OfflineMutationQueue.shouldDrop drops permanent 4xx while retaining 401, 408, 429, 2xx, and 5xx")
    func httpDropPolicyRetainsTransientErrors() {
        for permanent in [400, 403, 404, 409, 410, 422] {
            #expect(OfflineMutationQueue.shouldDrop(httpStatusCode: permanent) == true)
        }
        // Negative controls: auth expiry, timeout, rate limit, success, and server errors must NOT be dropped.
        for keep in [200, 204, 401, 408, 429, 500, 502, 503, 504] {
            #expect(OfflineMutationQueue.shouldDrop(httpStatusCode: keep) == false)
        }
    }

    @Test("SharedStore atomic background task actions enqueue mutations, clear focus, and ignore missing IDs or account mismatches")
    func backgroundTaskActionsEnqueueAtomicallyAndRespectFences() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(directoryURL: dir, tokenStore: InMemoryTokenBackend())
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)

        let cal = Calendar.current
        let todayYmd = DateFormatting.ymdString(t0)
        let tomorrowYmd = DateFormatting.ymdString(cal.date(byAdding: .day, value: 1, to: t0)!)

        let task = ActionItem(
            id: "act_bg_1",
            userId: "user_a",
            sessionId: "s1",
            kind: .task,
            title: "File quarterly taxes",
            status: .created,
            dueDate: todayYmd,
            appleEventId: "ek_rem_1"
        )
        let seeded = store.mutate { state in
            state.cloudSettings.userId = "user_a"
            state.actionItems = [task]
            state.activeFocusSession = FocusSessionState(itemId: task.id, itemTitle: task.title, startedAt: t0)
        }
        let accountKey = AccountSession.key(for: seeded.cloudSettings)
        let versionAfterSeed = seeded.stateVersion

        // Negative control: missing ID does not mutate, enqueue, or bump stateVersion.
        #expect(store.completeOrReopenTaskFromBackground(itemId: "nonexistent", expectedAccountKey: accountKey) == nil)
        #expect(store.snoozeTaskFromBackground(itemId: "nonexistent", referenceDate: t0, expectedAccountKey: accountKey) == nil)
        #expect(store.load().stateVersion == versionAfterSeed)
        #expect(store.load().pendingMutations.isEmpty)

        // Negative control: mismatched expectedAccountKey does not mutate or bump stateVersion.
        #expect(store.completeOrReopenTaskFromBackground(itemId: task.id, expectedAccountKey: "wrong_account") == nil)
        #expect(store.snoozeTaskFromBackground(itemId: task.id, referenceDate: t0, expectedAccountKey: "wrong_account") == nil)
        #expect(store.load().stateVersion == versionAfterSeed)

        // Positive control: snooze updates dueDate, sets lastLocalMutationAtISO, and enqueues .update.
        let snoozed = try #require(
            store.snoozeTaskFromBackground(itemId: task.id, byDays: 1, referenceDate: t0, expectedAccountKey: accountKey)
        )
        #expect(snoozed.item.dueDate == tomorrowYmd)
        #expect(snoozed.mutation.kind == .update)
        #expect(snoozed.clearedFocus == false)
        let afterSnooze = store.load()
        #expect(afterSnooze.pendingMutations.map(\.kind) == [.update])
        #expect(afterSnooze.lastLocalMutationAtISO != nil)

        // Positive control: completing focused task clears activeFocusSession, reports clearedFocus, and enqueues .complete.
        let completed = try #require(
            store.completeOrReopenTaskFromBackground(
                itemId: task.id,
                allowReopen: false,
                expectedAccountKey: accountKey,
                referenceDate: t0
            )
        )
        #expect(completed.item.status == .completed)
        #expect(completed.previousStatus == .created)
        #expect(completed.clearedFocus == true)
        #expect(completed.mutation.kind == .complete)
        let afterComplete = store.load()
        #expect(afterComplete.activeFocusSession == nil)
        #expect(afterComplete.pendingMutations.map(\.kind) == [.update, .complete])

        // Negative control: "Mark Complete" (allowReopen: false) is idempotent on already-completed tasks,
        // and snoozing a completed task is a zero-version-bump no-op.
        let versionAfterComplete = afterComplete.stateVersion
        #expect(
            store.completeOrReopenTaskFromBackground(
                itemId: task.id,
                allowReopen: false,
                expectedAccountKey: accountKey,
                referenceDate: t0
            ) == nil
        )
        #expect(
            store.snoozeTaskFromBackground(
                itemId: task.id,
                byDays: 1,
                referenceDate: t0,
                expectedAccountKey: accountKey
            ) == nil
        )
        #expect(store.load().stateVersion == versionAfterComplete)
        #expect(store.load().pendingMutations.map(\.kind) == [.update, .complete])

        // Negative control: terminal (.dismissed / .undone) and non-task items cannot be completed or snoozed.
        let dismissedTask = ActionItem(
            id: "act_bg_dismissed",
            userId: "user_a",
            sessionId: "s1",
            kind: .task,
            title: "Dismissed task",
            status: .dismissed
        )
        let undoneTask = ActionItem(
            id: "act_bg_undone",
            userId: "user_a",
            sessionId: "s1",
            kind: .task,
            title: "Undone task",
            status: .undone
        )
        let eventItem = ActionItem(
            id: "act_bg_event",
            userId: "user_a",
            sessionId: "s1",
            kind: .calendarEvent,
            title: "Standup",
            status: .scheduled
        )
        let seededTerminal = store.mutate { state in
            state.actionItems.append(contentsOf: [dismissedTask, undoneTask, eventItem])
        }
        let terminalVersion = seededTerminal.stateVersion
        let terminalMutationCount = seededTerminal.pendingMutations.count
        for blockedId in [dismissedTask.id, undoneTask.id, eventItem.id] {
            #expect(store.completeOrReopenTaskFromBackground(itemId: blockedId, expectedAccountKey: accountKey) == nil)
            #expect(store.snoozeTaskFromBackground(itemId: blockedId, referenceDate: t0, expectedAccountKey: accountKey) == nil)
        }
        #expect(store.load().stateVersion == terminalVersion)
        #expect(store.load().pendingMutations.count == terminalMutationCount)
    }

    @Test("PreferencesSyncMerger enforces updatedAt ordering, syncs all cloud fields, detects briefing changes, and preserves device-local fields")
    func preferencesSyncMergerFidelityAndNegativeControls() {
        let local = UserPreferences(
            autonomyMode: .consent,
            allowUncertain: false,
            enableDiarization: false,
            maxSpeakers: 2,
            syncAppleCalendar: false,
            syncAppleReminders: false,
            appleRemindersDefaultListId: "local-reminders-list-42",
            showAppleRemindersInToday: false,
            enableHaptics: true,
            enableCompletionNotifications: true,
            morningBriefingEnabled: true,
            morningBriefingHour: 7,
            morningBriefingMinute: 30,
            brandKit: nil,
            voiceName: "Aoede",
            timeZone: "America/Los_Angeles",
            updatedAt: "2026-12-25T10:00:00.000Z"
        )

        // Negative control 1: older SSE/cloud update does NOT overwrite newer local preferences.
        let staleRemote = UserPreferences(
            autonomyMode: .auto,
            enableDiarization: true,
            maxSpeakers: 6,
            enableHaptics: false,
            enableCompletionNotifications: false,
            morningBriefingEnabled: false,
            morningBriefingHour: 9,
            morningBriefingMinute: 15,
            timeZone: "Europe/Berlin",
            updatedAt: "2026-12-25T09:59:59.000Z"
        )
        let staleResult = PreferencesSyncMerger.merge(local: local, remote: staleRemote, localUntouched: false)
        #expect(!staleResult.didApply)
        #expect(!staleResult.briefingScheduleChanged)
        #expect(!staleResult.hapticsChanged)
        #expect(staleResult.preferences == local)

        // Negative control 2: equal timestamp does not clobber local state.
        var sameTimeRemote = staleRemote
        sameTimeRemote.updatedAt = local.updatedAt
        let sameTimeResult = PreferencesSyncMerger.merge(local: local, remote: sameTimeRemote, localUntouched: false)
        #expect(!sameTimeResult.didApply)
        #expect(sameTimeResult.preferences == local)

        // Positive case: newer remote merges all cloud fields including diarization, completion alerts, BrandKit & Morning Briefing,
        // advances updatedAt, reports briefingScheduleChanged + hapticsChanged, and preserves all 5 device-local settings.
        let remoteBrand = BrandKit(enabled: true, brandName: "Acme Lab", primaryHex: "#112233", secondaryHex: "#445566")
        let newerRemote = UserPreferences(
            autonomyMode: .auto,
            allowUncertain: true,
            enableDiarization: true,
            maxSpeakers: 5,
            syncAppleCalendar: true,
            syncAppleReminders: true,
            appleRemindersDefaultListId: "other-device-list-99",
            showAppleRemindersInToday: true,
            enableHaptics: false,
            enableCompletionNotifications: false,
            morningBriefingEnabled: true,
            morningBriefingHour: 8,
            morningBriefingMinute: 45,
            brandKit: remoteBrand,
            voiceName: "Kore",
            timeZone: "Asia/Tokyo",
            updatedAt: "2026-12-25T10:05:00.000Z"
        )
        let merged = PreferencesSyncMerger.merge(local: local, remote: newerRemote, localUntouched: false)
        #expect(merged.didApply)
        #expect(merged.briefingScheduleChanged)
        #expect(merged.hapticsChanged)
        #expect(merged.preferences.autonomyMode == .auto)
        #expect(merged.preferences.allowUncertain == true)
        #expect(merged.preferences.enableDiarization == true)
        #expect(merged.preferences.maxSpeakers == 5)
        #expect(merged.preferences.enableHaptics == false)
        #expect(merged.preferences.enableCompletionNotifications == false)
        #expect(merged.preferences.morningBriefingEnabled == true)
        #expect(merged.preferences.morningBriefingHour == 8)
        #expect(merged.preferences.morningBriefingMinute == 45)
        #expect(merged.preferences.brandKit == remoteBrand)
        #expect(merged.preferences.voiceName == "Kore")
        #expect(merged.preferences.updatedAt == "2026-12-25T10:05:00.000Z")

        // Device-local Apple settings remain strictly preserved.
        #expect(merged.preferences.timeZone == "America/Los_Angeles")
        #expect(merged.preferences.syncAppleCalendar == false)
        #expect(merged.preferences.syncAppleReminders == false)
        #expect(merged.preferences.appleRemindersDefaultListId == "local-reminders-list-42")
        #expect(merged.preferences.showAppleRemindersInToday == false)

        // Fresh-install pull sync (localUntouched == true) adopts older cloud prefs while preserving local updatedAt if remote is empty.
        let untouched = PreferencesSyncMerger.merge(local: local, remote: staleRemote, localUntouched: true)
        #expect(untouched.didApply)
        #expect(untouched.briefingScheduleChanged)
        #expect(untouched.preferences.autonomyMode == .auto)
        #expect(untouched.preferences.timeZone == "America/Los_Angeles")

        // When Morning Briefing fields are unchanged, briefingScheduleChanged stays false (avoids unnecessary notification XPC).
        var noBriefingChange = local
        noBriefingChange.voiceName = "Puck"
        noBriefingChange.updatedAt = "2026-12-25T10:10:00.000Z"
        let voiceOnly = PreferencesSyncMerger.merge(local: local, remote: noBriefingChange, localUntouched: false)
        #expect(voiceOnly.didApply)
        #expect(!voiceOnly.briefingScheduleChanged)
        #expect(!voiceOnly.hapticsChanged)
        #expect(voiceOnly.preferences.voiceName == "Puck")
    }

    // MARK: - REL-5: Meeting chunk retry cancellation & temp WAV cleanup

    @Test("Cancelled meeting chunk retry aborts during backoff and deletes temp WAV instead of retaining")
    func cancelledChunkRetryAbortsBackoffAndDeletesTempFile() async {
        struct TransientNetworkError: Error, LocalizedError {
            var errorDescription: String? { "The Internet connection appears to be offline." }
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker_rel5_cancel_\(UUID().uuidString).wav")
        try? Data(repeating: 0x11, count: 2048).write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var _attempts = 0
            private var _sleeps = 0
            private var _enteredSleep: CheckedContinuation<Void, Never>?

            var attempts: Int { lock.withLock { _attempts } }
            var sleeps: Int { lock.withLock { _sleeps } }

            func recordAttempt() { lock.withLock { _attempts += 1 } }
            func recordSleepEntered() {
                let cont: CheckedContinuation<Void, Never>? = lock.withLock {
                    _sleeps += 1
                    let c = _enteredSleep
                    _enteredSleep = nil
                    return c
                }
                cont?.resume()
            }
            func waitForSleep() async {
                await withCheckedContinuation { cont in
                    let alreadyEntered: Bool = lock.withLock {
                        if _sleeps > 0 { return true }
                        _enteredSleep = cont
                        return false
                    }
                    if alreadyEntered { cont.resume() }
                }
            }
        }
        let counter = Counter()

        let worker = Task<MeetingChunkUploadOutcome, Never> {
            await MeetingChunkRetryPolicy.runWithRetries(
                maxAttempts: 3,
                backoffNanoseconds: [5_000_000_000, 5_000_000_000],
                sleep: { ns in
                    counter.recordSleepEntered()
                    try await Task.sleep(nanoseconds: ns)
                }
            ) {
                counter.recordAttempt()
                throw TransientNetworkError()
            }
        }

        await counter.waitForSleep()
        worker.cancel()
        let outcome = await worker.value

        #expect(outcome == .cancelled)
        #expect(counter.attempts == 1, "Cancellation during backoff must prevent retry attempts 2 and 3")
        #expect(counter.sleeps == 1)

        let disposition = MeetingChunkRetryPolicy.disposition(
            for: outcome,
            isTaskCancelled: true,
            isSessionActive: false
        )
        #expect(disposition == .deleteTempFile)
        if disposition == .deleteTempFile {
            try? FileManager.default.removeItem(at: tempURL)
        }
        #expect(!FileManager.default.fileExists(atPath: tempURL.path))
    }

    @Test("Active meeting transient chunk failure exhausts retries and retains temp WAV")
    func activeMeetingTransientFailureRetainsChunkForRetry() async {
        struct TransientNetworkError: Error, LocalizedError {
            var errorDescription: String? { "Timed out" }
        }

        var attempts = 0
        var sleepWaits: [UInt64] = []
        let outcome = await MeetingChunkRetryPolicy.runWithRetries(
            maxAttempts: 3,
            backoffNanoseconds: [100, 250, 500],
            sleep: { wait in sleepWaits.append(wait) }
        ) {
            attempts += 1
            throw TransientNetworkError()
        }

        #expect(attempts == 3)
        #expect(sleepWaits == [100, 250])
        #expect(outcome == .failedRetriable("Timed out"))
        #expect(
            MeetingChunkRetryPolicy.disposition(for: outcome, isTaskCancelled: false, isSessionActive: true)
                == .retainForRetry
        )
        // Stale session generation (after cancelAndCleanup) must still delete temp file instead of retaining.
        #expect(
            MeetingChunkRetryPolicy.disposition(for: outcome, isTaskCancelled: false, isSessionActive: false)
                == .deleteTempFile
        )
    }

    @Test("Retry loop exits immediately on CancellationError and succeeds on transient recovery")
    func retryLoopHandlesCancellationErrorAndTransientRecovery() async {
        var cancelAttempts = 0
        var cancelSleeps = 0
        let cancelOutcome = await MeetingChunkRetryPolicy.runWithRetries(
            maxAttempts: 3,
            backoffNanoseconds: [100, 250],
            sleep: { _ in cancelSleeps += 1 }
        ) {
            cancelAttempts += 1
            throw CancellationError()
        }
        #expect(cancelOutcome == .cancelled)
        #expect(cancelAttempts == 1)
        #expect(cancelSleeps == 0)

        struct FlakyError: Error {}
        var recoveryAttempts = 0
        let recoveryOutcome = await MeetingChunkRetryPolicy.runWithRetries(
            maxAttempts: 3,
            backoffNanoseconds: [100, 250],
            sleep: { _ in }
        ) {
            recoveryAttempts += 1
            if recoveryAttempts < 2 { throw FlakyError() }
        }
        #expect(recoveryOutcome == .succeeded)
        #expect(recoveryAttempts == 2)
        #expect(
            MeetingChunkRetryPolicy.disposition(for: recoveryOutcome, isTaskCancelled: false, isSessionActive: true)
                == .deleteTempFile
        )
    }

    // MARK: - Iter 63 / REL-1: Provisional .searchQuery Tombstone Reconciliation & Durability Guards

    @Test("REL-1: Reconciles dismissed and undone provisional .searchQuery proposals onto server IDs and clears dismissed answers/artifacts")
    func reconcileDismissedAndUndoneProvisionalSearchQueries() {
        // 1. Dismissed provisional plan-frame .searchQuery reconciles against server-minted .pending act_<uuid12>
        let localDismissed = ActionItem(
            id: "act_111111111111",
            sessionId: "sess_rel1",
            kind: .searchQuery,
            title: "Compare solid-state EV battery roadmaps",
            status: .dismissed,
            sourceText: "compare solid-state ev battery roadmaps",
            updatedAt: "2026-12-26T10:00:01Z"
        )
        let serverPending = ActionItem(
            id: "act_aaaaaaaaaaaa",
            sessionId: "sess_rel1",
            kind: .searchQuery,
            title: "Compare solid-state EV battery roadmaps",
            status: .pending,
            sourceText: "compare solid-state ev battery roadmaps",
            updatedAt: "2026-12-26T10:00:04Z"
        )
        let recDismissed = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: [serverPending],
            localSessionItems: [localDismissed]
        )
        #expect(recDismissed.merged.map(\.id) == ["act_aaaaaaaaaaaa"])
        #expect(recDismissed.merged.first?.status == .dismissed)
        #expect(recDismissed.mutationsToPush.map(\.id) == ["act_aaaaaaaaaaaa"])
        #expect(recDismissed.mutationsToPush.first?.status == .dismissed)

        // 2. Undone provisional plan-frame .searchQuery reconciles against server-minted .pending act_<uuid12>
        let localUndone = ActionItem(
            id: "act_222222222222",
            sessionId: "sess_rel1",
            kind: .searchQuery,
            title: "Latest FAA drone BVLOS rules",
            status: .undone,
            sourceText: "latest faa drone bvlos rules",
            updatedAt: "2026-12-26T10:01:01Z"
        )
        let serverPendingUndone = ActionItem(
            id: "act_bbbbbbbbbbbb",
            sessionId: "sess_rel1",
            kind: .searchQuery,
            title: "Latest FAA drone BVLOS rules",
            status: .pending,
            sourceText: "latest faa drone bvlos rules",
            updatedAt: "2026-12-26T10:01:03Z"
        )
        let recUndone = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: [serverPendingUndone],
            localSessionItems: [localUndone]
        )
        #expect(recUndone.merged.map(\.id) == ["act_bbbbbbbbbbbb"])
        #expect(recUndone.merged.first?.status == .undone)
        #expect(recUndone.mutationsToPush.map(\.id) == ["act_bbbbbbbbbbbb"])
        #expect(recUndone.mutationsToPush.first?.status == .undone)

        // 2b. Undone provisional .searchQuery also reconciles against non-durable server-minted .completed quick search.
        let localUndoneCompleted = ActionItem(
            id: "act_2b2b2b2b2b2b",
            sessionId: "sess_rel1",
            kind: .searchQuery,
            title: "Compare titanium travel mugs",
            status: .undone,
            sourceText: "compare titanium travel mugs",
            updatedAt: "2026-12-26T10:01:30Z"
        )
        let serverCompletedForUndone = ActionItem(
            id: "act_2s2s2s2s2s2s",
            sessionId: "sess_rel1",
            kind: .searchQuery,
            title: "Compare titanium travel mugs",
            status: .completed,
            sourceText: "compare titanium travel mugs",
            condensedAnswer: "Summary",
            updatedAt: "2026-12-26T10:01:32Z"
        )
        let recUndoneCompleted = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: [serverCompletedForUndone],
            localSessionItems: [localUndoneCompleted]
        )
        #expect(recUndoneCompleted.merged.map(\.id) == ["act_2s2s2s2s2s2s"])
        #expect(recUndoneCompleted.merged.first?.status == .undone)
        #expect(recUndoneCompleted.mutationsToPush.map(\.id) == ["act_2s2s2s2s2s2s"])
        #expect(recUndoneCompleted.mutationsToPush.first?.status == .undone)

        // 3. Dismissed provisional .searchQuery reconciles against non-durable server-minted .completed quick search
        //    and strips stale condensedAnswer, detailedAnswer, sources, and research artifacts.
        let localDismissedCompleted = ActionItem(
            id: "act_333333333333",
            sessionId: "sess_rel1",
            kind: .searchQuery,
            title: "Best portable espresso makers 2026",
            status: .dismissed,
            sourceText: "best portable espresso makers 2026",
            updatedAt: "2026-12-26T10:02:05Z"
        )
        let serverCompletedQuick = ActionItem(
            id: "act_cccccccccccc",
            sessionId: "sess_rel1",
            kind: .searchQuery,
            title: "Best portable espresso makers 2026",
            status: .completed,
            sourceText: "best portable espresso makers 2026",
            externalId: "ext_search_1",
            condensedAnswer: "Stale quick summary",
            detailedAnswer: "Stale long answer",
            sources: [GroundingSource(uri: "https://example.com/espresso", title: "Espresso Review")],
            googleDocUrl: "https://docs.google.com/document/d/stale",
            infographicDriveUrl: "https://drive.google.com/file/d/stale",
            updatedAt: "2026-12-26T10:02:02Z"
        )
        let recCompleted = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: [serverCompletedQuick],
            localSessionItems: [localDismissedCompleted]
        )
        #expect(recCompleted.merged.map(\.id) == ["act_cccccccccccc"])
        let mergedCompleted = recCompleted.merged.first
        #expect(mergedCompleted?.status == .dismissed)
        #expect(mergedCompleted?.updatedAt == "2026-12-26T10:02:05Z")
        #expect(mergedCompleted?.externalId == nil)
        #expect(mergedCompleted?.condensedAnswer == nil)
        #expect(mergedCompleted?.detailedAnswer == nil)
        #expect(mergedCompleted?.sources == nil)
        #expect(mergedCompleted?.whitePaperId == nil)
        #expect(mergedCompleted?.googleDocUrl == nil)
        #expect(mergedCompleted?.infographicDriveUrl == nil)
        #expect(recCompleted.mutationsToPush.count == 1)
        #expect(recCompleted.mutationsToPush.first?.id == "act_cccccccccccc")
        #expect(recCompleted.mutationsToPush.first?.status == .dismissed)
        #expect(recCompleted.mutationsToPush.first?.condensedAnswer == nil)
        #expect(recCompleted.mutationsToPush.first?.detailedAnswer == nil)
        #expect(recCompleted.mutationsToPush.first?.sources == nil)
        #expect(recCompleted.mutationsToPush.first?.googleDocUrl == nil)

        // 4. Exact-ID match where server returns .completed with whitePaperId clears whitePaperId & all artifacts when local is .dismissed.
        let localExactDismissed = ActionItem(
            id: "act_dddddddddddd",
            sessionId: "sess_rel1",
            kind: .searchQuery,
            title: "Deep dive on photonic interconnects",
            status: .dismissed,
            updatedAt: "2026-12-26T10:03:05Z"
        )
        let serverExactCompleted = ActionItem(
            id: "act_dddddddddddd",
            sessionId: "sess_rel1",
            kind: .searchQuery,
            title: "Deep dive on photonic interconnects",
            status: .completed,
            condensedAnswer: "Photonic summary",
            detailedAnswer: "Photonic details",
            sources: [GroundingSource(uri: "https://example.com/photonics", title: "Photonics")],
            whitePaperId: "wp_stale_exact",
            whitePaperStatus: .completed,
            googleSlidesUrl: "https://docs.google.com/presentation/d/stale",
            updatedAt: "2026-12-26T10:03:01Z"
        )
        let recExact = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: [serverExactCompleted],
            localSessionItems: [localExactDismissed]
        )
        #expect(recExact.merged.map(\.id) == ["act_dddddddddddd"])
        #expect(recExact.merged.first?.status == .dismissed)
        #expect(recExact.merged.first?.whitePaperId == nil)
        #expect(recExact.merged.first?.whitePaperStatus == nil)
        #expect(recExact.merged.first?.googleSlidesUrl == nil)
        #expect(recExact.merged.first?.condensedAnswer == nil)
        #expect(recExact.merged.first?.detailedAnswer == nil)
        #expect(recExact.merged.first?.sources == nil)
        #expect(recExact.mutationsToPush.map(\.id) == ["act_dddddddddddd"])
        #expect(recExact.mutationsToPush.first?.whitePaperId == nil)
    }

    @Test("REL-1: Local .dismissed beats server .undone monotonically, clears artifacts and EventKit link, and pushes .dismissed")
    func reconcileDismissedBeatsUndoneAndClearsArtifacts() {
        // 1. Exact ID match: local .dismissed vs server .undone with stale artifacts, externalId, and appleEventId
        let localDismissed = ActionItem(
            id: "act_tombstone_1",
            sessionId: "sess_rel1_tomb",
            kind: .searchQuery,
            title: "CRISPR base editing safety review",
            status: .dismissed,
            appleEventId: "ek_local_stale",
            updatedAt: "2026-12-26T11:00:05Z"
        )
        let serverUndone = ActionItem(
            id: "act_tombstone_1",
            sessionId: "sess_rel1_tomb",
            kind: .searchQuery,
            title: "CRISPR base editing safety review",
            status: .undone,
            externalId: "ext_stale_1",
            appleEventId: "ek_server_stale",
            condensedAnswer: "Stale condensed answer",
            detailedAnswer: "Stale detailed answer",
            sources: [GroundingSource(uri: "https://example.com/crispr", title: "CRISPR Paper")],
            whitePaperId: "wp_undone_stale",
            whitePaperStatus: .completed,
            googleDocUrl: "https://docs.google.com/document/d/undone",
            updatedAt: "2026-12-26T11:00:01Z"
        )
        let rec = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: [serverUndone],
            localSessionItems: [localDismissed]
        )
        #expect(rec.merged.count == 1)
        let merged = rec.merged.first
        #expect(merged?.id == "act_tombstone_1")
        #expect(merged?.status == .dismissed)
        #expect(merged?.externalId == nil)
        #expect(merged?.appleEventId == nil)
        #expect(merged?.condensedAnswer == nil)
        #expect(merged?.detailedAnswer == nil)
        #expect(merged?.sources == nil)
        #expect(merged?.whitePaperId == nil)
        #expect(merged?.whitePaperStatus == nil)
        #expect(merged?.googleDocUrl == nil)
        #expect(merged?.updatedAt == "2026-12-26T11:00:05Z")
        #expect(rec.appleItemsToRemove.map(\.appleEventId) == ["ek_local_stale"])
        #expect(rec.mutationsToPush.count == 1)
        #expect(rec.mutationsToPush.first?.id == "act_tombstone_1")
        #expect(rec.mutationsToPush.first?.status == .dismissed)
        #expect(rec.mutationsToPush.first?.whitePaperId == nil)
        #expect(rec.mutationsToPush.first?.condensedAnswer == nil)
        #expect(rec.mutationsToPush.first?.detailedAnswer == nil)
        #expect(rec.mutationsToPush.first?.sources == nil)

        // 2. Pass 2 semantic match: provisional .dismissed calendarEvent with appleEventId vs server .undone
        let localDismissedEvent = ActionItem(
            id: "act_evt_local_1",
            sessionId: "sess_rel1_tomb",
            kind: .calendarEvent,
            title: "Cancelled board prep",
            status: .dismissed,
            sourceText: "cancelled board prep",
            appleEventId: "ek_board_prep",
            updatedAt: "2026-12-26T11:05:00Z"
        )
        let serverUndoneEvent = ActionItem(
            id: "act_evt_server_1",
            sessionId: "sess_rel1_tomb",
            kind: .calendarEvent,
            title: "Cancelled board prep",
            status: .undone,
            sourceText: "cancelled board prep",
            externalId: "gcal_board_prep",
            updatedAt: "2026-12-26T11:05:02Z"
        )
        let recEvent = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: [serverUndoneEvent],
            localSessionItems: [localDismissedEvent]
        )
        #expect(recEvent.merged.map(\.id) == ["act_evt_server_1"])
        #expect(recEvent.merged.first?.status == .dismissed)
        #expect(recEvent.merged.first?.externalId == nil)
        #expect(recEvent.merged.first?.appleEventId == nil)
        #expect(recEvent.appleItemsToRemove.map(\.appleEventId) == ["ek_board_prep"])
        #expect(recEvent.mutationsToPush.map(\.id) == ["act_evt_server_1"])
        #expect(recEvent.mutationsToPush.first?.status == .dismissed)

        // 2b. Pass 2 semantic match: provisional .dismissed .searchQuery beats non-durable server .undone and clears stale answers/artifacts.
        let localDismissedSearch = ActionItem(
            id: "act_srch_local_1",
            sessionId: "sess_rel1_tomb",
            kind: .searchQuery,
            title: "Quantum annealing benchmarks 2026",
            status: .dismissed,
            sourceText: "quantum annealing benchmarks 2026",
            updatedAt: "2026-12-26T11:06:00Z"
        )
        let serverUndoneSearch = ActionItem(
            id: "act_srch_server_1",
            sessionId: "sess_rel1_tomb",
            kind: .searchQuery,
            title: "Quantum annealing benchmarks 2026",
            status: .undone,
            sourceText: "quantum annealing benchmarks 2026",
            condensedAnswer: "Stale undone summary",
            detailedAnswer: "Stale undone detail",
            sources: [GroundingSource(uri: "https://example.com/qa", title: "QA")],
            googleDocUrl: "https://docs.google.com/document/d/stale-undone",
            updatedAt: "2026-12-26T11:06:02Z"
        )
        let recSearchUndone = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: [serverUndoneSearch],
            localSessionItems: [localDismissedSearch]
        )
        #expect(recSearchUndone.merged.map(\.id) == ["act_srch_server_1"])
        #expect(recSearchUndone.merged.first?.status == .dismissed)
        #expect(recSearchUndone.merged.first?.condensedAnswer == nil)
        #expect(recSearchUndone.merged.first?.detailedAnswer == nil)
        #expect(recSearchUndone.merged.first?.sources == nil)
        #expect(recSearchUndone.merged.first?.googleDocUrl == nil)
        #expect(recSearchUndone.mutationsToPush.map(\.id) == ["act_srch_server_1"])
        #expect(recSearchUndone.mutationsToPush.first?.status == .dismissed)

        // 3. Server .dismissed with stale artifacts (matched against local .undone, or unmatched) clears artifacts without emitting redundant push.
        let localUndone = ActionItem(
            id: "act_server_dismissed_1",
            sessionId: "sess_rel1_tomb",
            kind: .searchQuery,
            title: "Server already dismissed query",
            status: .undone,
            updatedAt: "2026-12-26T11:10:00Z"
        )
        let serverDismissedWithStaleArtifacts = ActionItem(
            id: "act_server_dismissed_1",
            sessionId: "sess_rel1_tomb",
            kind: .searchQuery,
            title: "Server already dismissed query",
            status: .dismissed,
            condensedAnswer: "Leftover summary",
            detailedAnswer: "Leftover detail",
            sources: [GroundingSource(uri: "https://example.com/old", title: "Old")],
            whitePaperId: "wp_leftover",
            updatedAt: "2026-12-26T11:10:02Z"
        )
        let unmatchedServerDismissed = ActionItem(
            id: "act_server_dismissed_unmatched",
            sessionId: "sess_rel1_tomb",
            kind: .searchQuery,
            title: "Unmatched dismissed query",
            status: .dismissed,
            condensedAnswer: "Leftover unmatched",
            whitePaperId: "wp_unmatched",
            updatedAt: "2026-12-26T11:10:02Z"
        )
        let recServerDismissed = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: [serverDismissedWithStaleArtifacts, unmatchedServerDismissed],
            localSessionItems: [localUndone]
        )
        #expect(recServerDismissed.mutationsToPush.isEmpty)
        for item in recServerDismissed.merged {
            #expect(item.status == .dismissed)
            #expect(item.condensedAnswer == nil)
            #expect(item.detailedAnswer == nil)
            #expect(item.sources == nil)
            #expect(item.whitePaperId == nil)
        }
    }

    @Test("REL-1: Pass 2 never collapses durable local or durable server .searchQuery projects with identical prompts")
    func reconcileDurableResearchProjectsNeverCollapse() {
        let prompt = "The Class of 2030 beyond the AGI horizon"

        // (a) Durable local .searchQuery variants alongside a matching server-minted .pending item
        let localActiveJob = ActionItem(
            id: "act_local_job_1",
            sessionId: "sess_dur",
            kind: .searchQuery,
            title: prompt,
            status: .dismissed,
            googleSlidesStatus: .building
        )
        #expect(localActiveJob.isAnyBackgroundJobActive)

        let durableLocals: [ActionItem] = [
            ActionItem(id: "act_proj_local_1", sessionId: "sess_dur", kind: .searchQuery, title: prompt, status: .dismissed),
            ActionItem(id: "act_manual_local_1", sessionId: "sess_dur", kind: .searchQuery, title: prompt, status: .dismissed),
            ActionItem(id: "act_live_local_1", sessionId: "sess_dur", kind: .searchQuery, title: prompt, status: .dismissed),
            ActionItem(id: "act_local_wp_1", sessionId: "sess_dur", kind: .searchQuery, title: prompt, status: .dismissed, whitePaperId: "wp_local_1"),
            localActiveJob,
            ActionItem(id: "act_local_completed_1", sessionId: "sess_dur", kind: .searchQuery, title: prompt, status: .completed),
            ActionItem(id: "act_local_created_1", sessionId: "sess_dur", kind: .searchQuery, title: prompt, status: .created),
            ActionItem(id: "act_local_scheduled_1", sessionId: "sess_dur", kind: .searchQuery, title: prompt, status: .scheduled),
        ]

        for durableLocal in durableLocals {
            let serverPending = ActionItem(
                id: "act_server_new_001",
                sessionId: "sess_dur",
                kind: .searchQuery,
                title: prompt,
                status: .pending
            )
            let rec = ActionSyncMerger.reconcileSyncedSessionItems(
                serverItems: [serverPending],
                localSessionItems: [durableLocal]
            )
            #expect(rec.merged.count == 2, "Durable local \(durableLocal.id) (\(durableLocal.status.rawValue)) must not collapse onto server pending item")
            #expect(rec.merged.first { $0.id == "act_server_new_001" }?.status == .pending)
            #expect(rec.merged.first { $0.id == durableLocal.id }?.status == durableLocal.status)
            #expect(rec.mutationsToPush.isEmpty)
        }

        // (b) Dismissed provisional local .searchQuery alongside durable server .searchQuery variants
        let dismissedProvisional = ActionItem(
            id: "act_local_prov_01",
            sessionId: "sess_dur",
            kind: .searchQuery,
            title: prompt,
            status: .dismissed
        )
        #expect(!dismissedProvisional.isAnyBackgroundJobActive)

        let serverBackgroundResearch = ActionItem(
            id: "act_server_bg_1",
            sessionId: "sess_dur",
            kind: .searchQuery,
            title: prompt,
            status: .pending,
            whitePaperStatus: .researching
        )
        let serverSlidesJob = ActionItem(
            id: "act_server_slides_1",
            sessionId: "sess_dur",
            kind: .searchQuery,
            title: prompt,
            status: .completed,
            googleSlidesStatus: .building
        )
        #expect(serverBackgroundResearch.isAnyBackgroundJobActive)
        #expect(serverSlidesJob.isAnyBackgroundJobActive)

        let durableServers: [ActionItem] = [
            ActionItem(id: "act_proj_server_1", sessionId: "sess_dur", kind: .searchQuery, title: prompt, status: .pending),
            ActionItem(id: "act_manual_server_1", sessionId: "sess_dur", kind: .searchQuery, title: prompt, status: .pending),
            ActionItem(id: "act_live_server_1", sessionId: "sess_dur", kind: .searchQuery, title: prompt, status: .pending),
            ActionItem(id: "act_server_wp_1", sessionId: "sess_dur", kind: .searchQuery, title: prompt, status: .completed, whitePaperId: "wp_server_1"),
            serverBackgroundResearch,
            serverSlidesJob,
        ]

        for durableServer in durableServers {
            let rec = ActionSyncMerger.reconcileSyncedSessionItems(
                serverItems: [durableServer],
                localSessionItems: [dismissedProvisional]
            )
            #expect(rec.merged.count == 2, "Dismissed provisional local item must not collapse onto durable server \(durableServer.id)")
            #expect(rec.merged.first { $0.id == durableServer.id }?.status == durableServer.status)
            #expect(rec.merged.first { $0.id == durableServer.id }?.whitePaperId == durableServer.whitePaperId)
            #expect(rec.merged.first { $0.id == dismissedProvisional.id }?.status == .dismissed)
            #expect(rec.mutationsToPush.isEmpty)
        }
    }

    // MARK: - Iter 83 / REL-1: Interactive AppIntent Server Response Fencing

    @Test("Iter 83 REL-1: Superseded or already-drained completion mutation ignores stale server response and does not bump lastLocalMutationAtISO")
    func interactiveIntentFencesSupersededOrDrainedMutations() {
        let userId = "user_rel83"
        let itemId = "act_toggle_1"
        let mutComplete = PendingCloudMutation(id: "mut_complete_1", itemId: itemId, kind: .complete)

        // Stale HTTP response from the in-flight completeAction(completed: true) call
        let staleCompletedServerItem = ActionItem(
            id: itemId,
            userId: userId,
            sessionId: "sess_rel83",
            kind: .task,
            title: "Submit expense report",
            status: .completed,
            externalId: "gtask_1",
            updatedAt: "2027-01-01T10:05:00Z"
        )

        // 1. User reopened the task (.complete replaced by .uncomplete via OfflineMutationQueue)
        let reopenedItem = ActionItem(
            id: itemId,
            userId: userId,
            sessionId: "sess_rel83",
            kind: .task,
            title: "Submit expense report",
            status: .created,
            externalId: "gtask_1",
            appleEventId: "ek_rem_1",
            updatedAt: "2027-01-01T10:02:00Z"
        )
        let mutReopen = PendingCloudMutation(id: "mut_uncomplete_2", itemId: itemId, kind: .uncomplete)
        let queueAfterReopen = OfflineMutationQueue.enqueue(mutReopen, into: [mutComplete])
        #expect(queueAfterReopen.map(\.id) == [mutReopen.id])
        // Negative control precondition: stale server response has newer updatedAt & .completed status,
        // so an unguarded overwrite would revert reopenedItem back to .completed.
        #expect(staleCompletedServerItem.status == .completed)
        #expect(reopenedItem.status == .created)

        let afterReopen = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: staleCompletedServerItem,
            into: [reopenedItem],
            pendingMutations: queueAfterReopen,
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: mutComplete.id
        )
        #expect(!afterReopen.didRemoveMutation)
        #expect(!afterReopen.didUpdateItem)
        #expect(!afterReopen.shouldBumpLastLocalMutation)
        #expect(!afterReopen.didChangeState)
        #expect(afterReopen.actionItems == [reopenedItem])
        #expect(afterReopen.pendingMutations == queueAfterReopen)

        // 2. User dismissed the task (.complete replaced by .dismiss)
        var dismissedItem = reopenedItem
        dismissedItem.status = .dismissed
        dismissedItem.externalId = nil
        let mutDismiss = PendingCloudMutation(id: "mut_dismiss_3", itemId: itemId, kind: .dismiss)
        let queueAfterDismiss = OfflineMutationQueue.enqueue(mutDismiss, into: [mutComplete])
        #expect(queueAfterDismiss.map(\.id) == [mutDismiss.id])

        let afterDismiss = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: staleCompletedServerItem,
            into: [dismissedItem],
            pendingMutations: queueAfterDismiss,
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: mutComplete.id
        )
        #expect(!afterDismiss.didRemoveMutation)
        #expect(!afterDismiss.didUpdateItem)
        #expect(!afterDismiss.shouldBumpLastLocalMutation)
        #expect(!afterDismiss.didChangeState)
        #expect(afterDismiss.actionItems == [dismissedItem])
        #expect(afterDismiss.pendingMutations == queueAfterDismiss)

        // 3. User undid the task (.complete replaced by .undo)
        var undoneItem = reopenedItem
        undoneItem.status = .undone
        undoneItem.externalId = nil
        let mutUndo = PendingCloudMutation(id: "mut_undo_4", itemId: itemId, kind: .undo)
        let queueAfterUndo = OfflineMutationQueue.enqueue(mutUndo, into: [mutComplete])
        #expect(queueAfterUndo.map(\.id) == [mutUndo.id])

        let afterUndo = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: staleCompletedServerItem,
            into: [undoneItem],
            pendingMutations: queueAfterUndo,
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: mutComplete.id
        )
        #expect(!afterUndo.didRemoveMutation)
        #expect(!afterUndo.didUpdateItem)
        #expect(!afterUndo.shouldBumpLastLocalMutation)
        #expect(!afterUndo.didChangeState)
        #expect(afterUndo.actionItems == [undoneItem])
        #expect(afterUndo.pendingMutations == queueAfterUndo)

        // 4. Another sync already drained mutComplete (pendingMutations empty) after a subsequent reopen
        let afterDrained = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: staleCompletedServerItem,
            into: [reopenedItem],
            pendingMutations: [],
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: mutComplete.id
        )
        #expect(!afterDrained.didRemoveMutation)
        #expect(!afterDrained.didUpdateItem)
        #expect(!afterDrained.shouldBumpLastLocalMutation)
        #expect(!afterDrained.didChangeState)
        #expect(afterDrained.actionItems == [reopenedItem])
        #expect(afterDrained.pendingMutations.isEmpty)

        // 5. Reverse direction: in-flight .uncomplete superseded by a newer .complete
        var completedAgain = reopenedItem
        completedAgain.status = .completed
        let mutCompleteAgain = PendingCloudMutation(id: "mut_complete_5", itemId: itemId, kind: .complete)
        let queueAfterCompleteAgain = OfflineMutationQueue.enqueue(mutCompleteAgain, into: [mutReopen])
        let staleReopenedServerItem = ActionItem(
            id: itemId,
            userId: userId,
            sessionId: "sess_rel83",
            kind: .task,
            title: "Submit expense report",
            status: .created,
            externalId: "gtask_1",
            updatedAt: "2027-01-01T10:06:00Z"
        )
        let afterReComplete = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: staleReopenedServerItem,
            into: [completedAgain],
            pendingMutations: queueAfterCompleteAgain,
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: mutReopen.id
        )
        #expect(!afterReComplete.didChangeState)
        #expect(!afterReComplete.shouldBumpLastLocalMutation)
        #expect(afterReComplete.actionItems.first?.status == .completed)
        #expect(afterReComplete.pendingMutations == queueAfterCompleteAgain)

        // 6. SharedStore end-to-end fencing: stale response leaves actionItems, lastLocalMutationAtISO,
        //    and stateVersion untouched.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(directoryURL: dir, tokenStore: InMemoryTokenBackend())
        let originalMutISO = "2027-01-01T10:02:00Z"
        let seeded = store.mutate { state in
            state.cloudSettings.userId = userId
            state.actionItems = [reopenedItem]
            state.pendingMutations = queueAfterReopen
            state.lastLocalMutationAtISO = originalMutISO
        }
        let accountKey = AccountSession.key(for: seeded.cloudSettings)
        let didWrite = store.updateIfAccountMatches(expectedAccountKey: accountKey) { state in
            let reconciled = ActionSyncMerger.reconcileIntentServerResponse(
                serverItem: staleCompletedServerItem,
                into: state.actionItems,
                pendingMutations: state.pendingMutations,
                expectedItemId: itemId,
                activeUserId: state.cloudSettings.userId,
                expectedMutationId: mutComplete.id
            )
            guard reconciled.didChangeState else { return false }
            state.pendingMutations = reconciled.pendingMutations
            state.actionItems = reconciled.actionItems
            if reconciled.shouldBumpLastLocalMutation {
                state.lastLocalMutationAtISO = "2027-01-01T10:09:00Z"
            }
            return true
        }
        #expect(!didWrite)
        let afterStore = store.load()
        #expect(afterStore.stateVersion == seeded.stateVersion)
        #expect(afterStore.lastLocalMutationAtISO == originalMutISO)
        #expect(afterStore.actionItems == [reopenedItem])
        #expect(afterStore.pendingMutations == queueAfterReopen)
    }

    @Test("Iter 83 REL-1: Queued completion preserves concurrent .update edits, newer local updatedAt, appleEventId, and rejects mismatched id/userId")
    func interactiveIntentPreservesConcurrentUpdatesAndRejectsMismatches() {
        let userId = "user_rel83"
        let itemId = "act_edit_race_1"
        let otherItem = ActionItem(
            id: "act_unrelated_2",
            userId: userId,
            sessionId: "sess_rel83",
            kind: .task,
            title: "Unrelated task",
            status: .created,
            updatedAt: "2027-01-01T09:00:00Z"
        )
        let localEditedCompleted = ActionItem(
            id: itemId,
            userId: userId,
            sessionId: "sess_rel83",
            kind: .task,
            title: "Book flights to Tokyo (nonstop)",
            notes: "Window seat preferred",
            status: .completed,
            dueDate: "2027-01-12",
            appleEventId: "ek_rem_tokyo",
            pinned: true,
            priority: .urgent,
            tags: ["travel", "q1"],
            updatedAt: "2027-01-01T10:05:00Z"
        )
        let mutComplete = PendingCloudMutation(id: "mut_c1", itemId: itemId, kind: .complete)
        let mutUpdate = PendingCloudMutation(id: "mut_u1", itemId: itemId, kind: .update)
        let mutOther = PendingCloudMutation(id: "mut_other", itemId: otherItem.id, kind: .update)
        let initialQueue = [mutComplete, mutUpdate, mutOther]

        // 1. Pre-edit server response (older updatedAt) carrying newly-generated externalId & artifact URL
        let olderPreEditServer = ActionItem(
            id: itemId,
            userId: userId,
            sessionId: "sess_rel83",
            kind: .task,
            title: "Book flights",
            notes: "",
            status: .completed,
            dueDate: "2027-01-02",
            externalId: "gtask_tokyo_1",
            appleEventId: nil,
            googleDocUrl: "https://docs.google.com/document/d/itinerary",
            pinned: false,
            priority: .normal,
            tags: ["old"],
            updatedAt: "2027-01-01T10:03:00Z"
        )
        // Negative control preconditions: naive mergeServerActionPreservingAppleId would overwrite all edited fields.
        #expect(olderPreEditServer.title != localEditedCompleted.title)
        #expect(olderPreEditServer.dueDate != localEditedCompleted.dueDate)
        #expect(olderPreEditServer.pinned != localEditedCompleted.pinned)
        #expect(olderPreEditServer.priority != localEditedCompleted.priority)
        #expect(olderPreEditServer.tags != localEditedCompleted.tags)
        #expect(olderPreEditServer.appleEventId == nil)

        let mergedOlder = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: olderPreEditServer,
            into: [otherItem, localEditedCompleted],
            pendingMutations: initialQueue,
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: mutComplete.id
        )
        #expect(mergedOlder.didRemoveMutation)
        #expect(mergedOlder.didUpdateItem)
        #expect(mergedOlder.shouldBumpLastLocalMutation)
        #expect(mergedOlder.pendingMutations == [mutUpdate, mutOther])
        #expect(mergedOlder.actionItems.count == 2)
        #expect(mergedOlder.actionItems[0] == otherItem)
        let reconciledOlder = mergedOlder.actionItems[1]
        #expect(reconciledOlder.status == .completed)
        #expect(reconciledOlder.title == "Book flights to Tokyo (nonstop)")
        #expect(reconciledOlder.notes == "Window seat preferred")
        #expect(reconciledOlder.dueDate == "2027-01-12")
        #expect(reconciledOlder.pinned == true)
        #expect(reconciledOlder.priority == .urgent)
        #expect(reconciledOlder.tags == ["travel", "q1"])
        #expect(reconciledOlder.appleEventId == "ek_rem_tokyo")
        #expect(reconciledOlder.updatedAt == "2027-01-01T10:05:00Z")
        #expect(reconciledOlder.externalId == "gtask_tokyo_1")
        #expect(reconciledOlder.googleDocUrl == "https://docs.google.com/document/d/itinerary")

        // 2. Server clock ahead (serverItem.updatedAt > local.updatedAt) while .update is still queued
        var newerClockPreEditServer = olderPreEditServer
        newerClockPreEditServer.updatedAt = "2027-01-01T10:09:00Z"
        let mergedNewerClock = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: newerClockPreEditServer,
            into: [localEditedCompleted],
            pendingMutations: [mutComplete, mutUpdate],
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: mutComplete.id
        )
        #expect(mergedNewerClock.didRemoveMutation)
        #expect(mergedNewerClock.didUpdateItem)
        #expect(mergedNewerClock.shouldBumpLastLocalMutation)
        #expect(mergedNewerClock.pendingMutations == [mutUpdate])
        let reconciledNewerClock = mergedNewerClock.actionItems[0]
        #expect(reconciledNewerClock.title == "Book flights to Tokyo (nonstop)")
        #expect(reconciledNewerClock.notes == "Window seat preferred")
        #expect(reconciledNewerClock.dueDate == "2027-01-12")
        #expect(reconciledNewerClock.pinned == true)
        #expect(reconciledNewerClock.priority == .urgent)
        #expect(reconciledNewerClock.tags == ["travel", "q1"])
        #expect(reconciledNewerClock.appleEventId == "ek_rem_tokyo")
        #expect(reconciledNewerClock.externalId == "gtask_tokyo_1")

        // 3. Newer local updatedAt without a queued .update (e.g., foreground edit already drained)
        let mergedNoQueuedUpdate = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: olderPreEditServer,
            into: [localEditedCompleted],
            pendingMutations: [mutComplete],
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: mutComplete.id
        )
        #expect(mergedNoQueuedUpdate.didRemoveMutation)
        #expect(mergedNoQueuedUpdate.didUpdateItem)
        #expect(mergedNoQueuedUpdate.shouldBumpLastLocalMutation)
        #expect(mergedNoQueuedUpdate.pendingMutations.isEmpty)
        let reconciledNoQueuedUpdate = mergedNoQueuedUpdate.actionItems[0]
        #expect(reconciledNoQueuedUpdate.title == "Book flights to Tokyo (nonstop)")
        #expect(reconciledNoQueuedUpdate.dueDate == "2027-01-12")
        #expect(reconciledNoQueuedUpdate.pinned == true)
        #expect(reconciledNoQueuedUpdate.appleEventId == "ek_rem_tokyo")
        #expect(reconciledNoQueuedUpdate.updatedAt == "2027-01-01T10:05:00Z")
        #expect(reconciledNoQueuedUpdate.externalId == "gtask_tokyo_1")

        // 4. Matching response with nil serverItem still clears mutComplete and bumps lastLocalMutationAtISO
        let mergedNilItem = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: nil,
            into: [localEditedCompleted],
            pendingMutations: [mutComplete, mutUpdate],
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: mutComplete.id
        )
        #expect(mergedNilItem.didRemoveMutation)
        #expect(!mergedNilItem.didUpdateItem)
        #expect(mergedNilItem.shouldBumpLastLocalMutation)
        #expect(mergedNilItem.actionItems == [localEditedCompleted])
        #expect(mergedNilItem.pendingMutations == [mutUpdate])

        // 5. Fault case: mismatched serverItem.id clears mutComplete but leaves actionItems unchanged
        var wrongIdServer = olderPreEditServer
        wrongIdServer.id = "act_different_999"
        let mismatchedId = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: wrongIdServer,
            into: [localEditedCompleted],
            pendingMutations: [mutComplete, mutUpdate],
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: mutComplete.id
        )
        #expect(mismatchedId.didRemoveMutation)
        #expect(!mismatchedId.didUpdateItem)
        #expect(!mismatchedId.shouldBumpLastLocalMutation)
        #expect(mismatchedId.didChangeState)
        #expect(mismatchedId.actionItems == [localEditedCompleted])
        #expect(mismatchedId.pendingMutations == [mutUpdate])

        // 6. Fault case: mismatched serverItem.userId clears mutComplete but leaves actionItems unchanged
        var wrongUserServer = olderPreEditServer
        wrongUserServer.userId = "user_other_account"
        let mismatchedUser = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: wrongUserServer,
            into: [localEditedCompleted],
            pendingMutations: [mutComplete, mutUpdate],
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: mutComplete.id
        )
        #expect(mismatchedUser.didRemoveMutation)
        #expect(!mismatchedUser.didUpdateItem)
        #expect(!mismatchedUser.shouldBumpLastLocalMutation)
        #expect(mismatchedUser.didChangeState)
        #expect(mismatchedUser.actionItems == [localEditedCompleted])
        #expect(mismatchedUser.pendingMutations == [mutUpdate])

        // 7. Defensive guard: even if mutComplete remained queued alongside a local .dismissed/.undone status,
        //    never resurrect the terminal item while still clearing mutComplete.
        for terminalStatus: ActionItemStatus in [.dismissed, .undone] {
            var terminalLocal = localEditedCompleted
            terminalLocal.status = terminalStatus
            let recTerminal = ActionSyncMerger.reconcileIntentServerResponse(
                serverItem: newerClockPreEditServer,
                into: [terminalLocal],
                pendingMutations: [mutComplete],
                expectedItemId: itemId,
                activeUserId: userId,
                expectedMutationId: mutComplete.id
            )
            #expect(recTerminal.didRemoveMutation)
            #expect(!recTerminal.didUpdateItem)
            #expect(!recTerminal.shouldBumpLastLocalMutation)
            #expect(recTerminal.pendingMutations.isEmpty)
            #expect(recTerminal.actionItems == [terminalLocal])
        }
    }

    @Test("Iter 83 REL-1: ApproveActionIntent reconciliation fences tombstones, completions, concurrent edits, newer updatedAt, and mismatched id/userId")
    func approveIntentReconciliationFencesAllRacesAndGatesReloads() {
        let userId = "user_approve_83"
        let itemId = "act_approve_1"

        let pendingTask = ActionItem(
            id: itemId,
            userId: userId,
            sessionId: "sess_app_83",
            kind: .task,
            title: "Review Q1 budget",
            notes: "Draft",
            status: .pending,
            dueDate: "2027-01-05",
            appleEventId: "ek_budget_1",
            pinned: false,
            priority: .normal,
            tags: ["finance"],
            updatedAt: "2027-01-01T10:00:00Z"
        )
        let approvedServerTask = ActionItem(
            id: itemId,
            userId: userId,
            sessionId: "sess_app_83",
            kind: .task,
            title: "Review Q1 budget",
            notes: "Draft",
            status: .created,
            dueDate: "2027-01-05",
            externalId: "gtask_budget_1",
            appleEventId: nil,
            pinned: false,
            priority: .normal,
            tags: ["finance"],
            updatedAt: "2027-01-01T10:01:00Z"
        )

        // 1. Happy path: pending task transitions to .created, preserves appleEventId, and signals update/reload
        let happy = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: approvedServerTask,
            into: [pendingTask],
            pendingMutations: [],
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: nil
        )
        #expect(!happy.didRemoveMutation)
        #expect(happy.didUpdateItem)
        #expect(happy.shouldBumpLastLocalMutation)
        #expect(happy.actionItems[0].status == .created)
        #expect(happy.actionItems[0].externalId == "gtask_budget_1")
        #expect(happy.actionItems[0].appleEventId == "ek_budget_1")

        // 2. Dismissed or undone while approval was in flight: never resurrected, no update/reload
        for terminalStatus: ActionItemStatus in [.dismissed, .undone] {
            var terminal = pendingTask
            terminal.status = terminalStatus
            terminal.updatedAt = "2027-01-01T10:00:10Z" // older than serverItem.updatedAt
            let rec = ActionSyncMerger.reconcileIntentServerResponse(
                serverItem: approvedServerTask,
                into: [terminal],
                pendingMutations: [],
                expectedItemId: itemId,
                activeUserId: userId,
                expectedMutationId: nil
            )
            #expect(!rec.didUpdateItem)
            #expect(!rec.shouldBumpLastLocalMutation)
            #expect(!rec.didChangeState)
            #expect(rec.actionItems == [terminal])
        }

        // 3. Hard-deleted locally while approval was in flight: never reinserted
        let recDeleted = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: approvedServerTask,
            into: [],
            pendingMutations: [],
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: nil
        )
        #expect(!recDeleted.didUpdateItem)
        #expect(!recDeleted.shouldBumpLastLocalMutation)
        #expect(recDeleted.actionItems.isEmpty)

        // 4. Completed while approval was in flight (even if .complete already drained and serverItem.updatedAt is newer!):
        //    must NEVER revert .completed back to .created or .scheduled.
        var completedLocally = pendingTask
        completedLocally.status = .completed
        completedLocally.externalId = "gtask_budget_1"
        completedLocally.updatedAt = "2027-01-01T10:00:30Z" // older than approvedServerTask (10:01:00Z)
        // Negative control precondition: status is neither .dismissed nor .undone and serverItem is newer.
        #expect(completedLocally.status == .completed)
        #expect(approvedServerTask.status == .created)

        let recCompletedNoNewFields = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: approvedServerTask,
            into: [completedLocally],
            pendingMutations: [],
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: nil
        )
        #expect(!recCompletedNoNewFields.didUpdateItem)
        #expect(!recCompletedNoNewFields.shouldBumpLastLocalMutation)
        #expect(recCompletedNoNewFields.actionItems[0].status == .completed)

        // Also test calendar event completed locally vs server .scheduled (with queued .complete AND drained)
        let completedEvent = ActionItem(
            id: "act_evt_app",
            userId: userId,
            sessionId: "sess_app_83",
            kind: .calendarEvent,
            title: "Dentist",
            status: .completed,
            externalId: "gcal_1",
            updatedAt: "2027-01-01T10:00:30Z"
        )
        let serverScheduledEvent = ActionItem(
            id: "act_evt_app",
            userId: userId,
            sessionId: "sess_app_83",
            kind: .calendarEvent,
            title: "Dentist",
            status: .scheduled,
            externalId: "gcal_1",
            updatedAt: "2027-01-01T10:02:00Z"
        )
        let recEventCompleted = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: serverScheduledEvent,
            into: [completedEvent],
            pendingMutations: [],
            expectedItemId: completedEvent.id,
            activeUserId: userId,
            expectedMutationId: nil
        )
        #expect(!recEventCompleted.didUpdateItem)
        #expect(!recEventCompleted.shouldBumpLastLocalMutation)
        #expect(recEventCompleted.actionItems[0].status == .completed)

        // When completedLocally is missing externalId, server's newly created externalId merges safely WITHOUT reverting .completed
        var completedWithoutExternal = pendingTask
        completedWithoutExternal.status = .completed
        completedWithoutExternal.title = "Review Q1 budget (finalized)"
        completedWithoutExternal.updatedAt = "2027-01-01T10:00:30Z"
        let recCompletedMergeExternal = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: approvedServerTask,
            into: [completedWithoutExternal],
            pendingMutations: [],
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: nil
        )
        #expect(recCompletedMergeExternal.didUpdateItem)
        #expect(recCompletedMergeExternal.shouldBumpLastLocalMutation)
        #expect(recCompletedMergeExternal.actionItems[0].status == .completed)
        #expect(recCompletedMergeExternal.actionItems[0].title == "Review Q1 budget (finalized)")
        #expect(recCompletedMergeExternal.actionItems[0].externalId == "gtask_budget_1")
        #expect(recCompletedMergeExternal.actionItems[0].appleEventId == "ek_budget_1")

        // 5. Concurrent queued .update while approval was in flight: preserve all editable fields & appleEventId
        var editedPending = pendingTask
        editedPending.title = "Review Q1 & Q2 budget"
        editedPending.dueDate = "2027-01-15"
        editedPending.pinned = true
        editedPending.priority = .high
        editedPending.tags = ["finance", "board"]
        editedPending.updatedAt = "2027-01-01T10:00:45Z"
        let mutUpdate = PendingCloudMutation(id: "mut_app_u1", itemId: itemId, kind: .update)

        let recQueuedUpdate = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: approvedServerTask,
            into: [editedPending],
            pendingMutations: [mutUpdate],
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: nil
        )
        #expect(recQueuedUpdate.didUpdateItem)
        #expect(recQueuedUpdate.shouldBumpLastLocalMutation)
        #expect(recQueuedUpdate.pendingMutations == [mutUpdate])
        let mergedEdited = recQueuedUpdate.actionItems[0]
        #expect(mergedEdited.status == .created)
        #expect(mergedEdited.externalId == "gtask_budget_1")
        #expect(mergedEdited.title == "Review Q1 & Q2 budget")
        #expect(mergedEdited.dueDate == "2027-01-15")
        #expect(mergedEdited.pinned == true)
        #expect(mergedEdited.priority == .high)
        #expect(mergedEdited.tags == ["finance", "board"])
        #expect(mergedEdited.appleEventId == "ek_budget_1")

        // 6. Newer local updatedAt without a queued .update preserves local fields & updatedAt
        var newerLocalEdited = editedPending
        newerLocalEdited.externalId = "gtask_budget_1"
        newerLocalEdited.updatedAt = "2027-01-01T10:05:00Z" // newer than approvedServerTask (10:01:00Z)
        let recNewerLocal = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: approvedServerTask,
            into: [newerLocalEdited],
            pendingMutations: [],
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: nil
        )
        #expect(!recNewerLocal.didUpdateItem)
        #expect(!recNewerLocal.shouldBumpLastLocalMutation)
        #expect(recNewerLocal.actionItems[0].title == "Review Q1 & Q2 budget")
        #expect(recNewerLocal.actionItems[0].updatedAt == "2027-01-01T10:05:00Z")
        #expect(recNewerLocal.actionItems[0].appleEventId == "ek_budget_1")

        // 7. Mismatched serverItem.id or serverItem.userId is completely ignored (no write, no reload)
        var wrongIdServer = approvedServerTask
        wrongIdServer.id = "act_wrong_id"
        let recWrongId = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: wrongIdServer,
            into: [pendingTask],
            pendingMutations: [],
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: nil
        )
        #expect(!recWrongId.didUpdateItem)
        #expect(!recWrongId.shouldBumpLastLocalMutation)
        #expect(recWrongId.actionItems == [pendingTask])

        var wrongUserServer = approvedServerTask
        wrongUserServer.userId = "user_attacker"
        let recWrongUser = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: wrongUserServer,
            into: [pendingTask],
            pendingMutations: [],
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: nil
        )
        #expect(!recWrongUser.didUpdateItem)
        #expect(!recWrongUser.shouldBumpLastLocalMutation)
        #expect(recWrongUser.actionItems == [pendingTask])

        // 8. SharedStore gating verification: ApproveActionIntent only bumps lastLocalMutationAtISO / triggers reload
        //    when reconciliation actually mutates the item.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(directoryURL: dir, tokenStore: InMemoryTokenBackend())
        let originalMutISO = "2027-01-01T10:00:30Z"
        let seededCompleted = store.mutate { state in
            state.cloudSettings.userId = userId
            state.actionItems = [completedLocally]
            state.lastLocalMutationAtISO = originalMutISO
        }
        let accountKey = AccountSession.key(for: seededCompleted.cloudSettings)
        let appliedNoOp = store.updateIfAccountMatches(expectedAccountKey: accountKey) { persisted in
            let reconciled = ActionSyncMerger.reconcileIntentServerResponse(
                serverItem: approvedServerTask,
                into: persisted.actionItems,
                pendingMutations: persisted.pendingMutations,
                expectedItemId: itemId,
                activeUserId: persisted.cloudSettings.userId,
                expectedMutationId: nil
            )
            guard reconciled.didUpdateItem else { return false }
            persisted.actionItems = reconciled.actionItems
            if reconciled.shouldBumpLastLocalMutation {
                persisted.lastLocalMutationAtISO = "2027-01-01T10:09:00Z"
            }
            return true
        }
        #expect(!appliedNoOp)
        #expect(store.load().stateVersion == seededCompleted.stateVersion)
        #expect(store.load().lastLocalMutationAtISO == originalMutISO)

        // Positive control in SharedStore: approving a pending item applies, updates actionItems, and bumps lastLocalMutationAtISO
        let seededPending = store.mutate { state in
            state.actionItems = [pendingTask]
            state.lastLocalMutationAtISO = originalMutISO
        }
        let appliedPending = store.updateIfAccountMatches(expectedAccountKey: accountKey) { persisted in
            let reconciled = ActionSyncMerger.reconcileIntentServerResponse(
                serverItem: approvedServerTask,
                into: persisted.actionItems,
                pendingMutations: persisted.pendingMutations,
                expectedItemId: itemId,
                activeUserId: persisted.cloudSettings.userId,
                expectedMutationId: nil
            )
            guard reconciled.didUpdateItem else { return false }
            persisted.actionItems = reconciled.actionItems
            if reconciled.shouldBumpLastLocalMutation {
                persisted.lastLocalMutationAtISO = "2027-01-01T10:10:00Z"
            }
            return true
        }
        #expect(appliedPending)
        let afterApplied = store.load()
        #expect(afterApplied.stateVersion == seededPending.stateVersion + 1)
        #expect(afterApplied.lastLocalMutationAtISO == "2027-01-01T10:10:00Z")
        #expect(afterApplied.actionItems[0].status == .created)
        #expect(afterApplied.actionItems[0].appleEventId == "ek_budget_1")
    }

    // MARK: - Iter 104 / REL-1: OfflineMutationQueue .create Ordering, .undo Guard, and Flush Reconciliation

    @Test("Iter 104 REL-1: OfflineMutationQueue rejects .create after .undo, orders .create before dependents, and reorders legacy queues for flush")
    func offlineMutationQueueCreateOrderingUndoGuardAndLegacyFlushOrder() {
        // 1. Queued .undo tombstone must reject a subsequent .create for the same itemId (matching .dismiss).
        let undoOnly = [PendingCloudMutation(id: "u1", itemId: "a1", kind: .undo)]
        let afterCreateOnUndo = OfflineMutationQueue.enqueue(
            PendingCloudMutation(id: "c_resurrect", itemId: "a1", kind: .create),
            into: undoOnly
        )
        #expect(afterCreateOnUndo.map(\.id) == ["u1"])
        #expect(afterCreateOnUndo.map(\.kind) == [.undo])

        // Also preserve [.undo, .update] order and still reject .create when .undo is present alongside .update.
        let undoThenUpdate = OfflineMutationQueue.enqueue(
            PendingCloudMutation(id: "upd1", itemId: "a1", kind: .update),
            into: undoOnly
        )
        #expect(undoThenUpdate.map(\.kind) == [.undo, .update])
        let afterCreateOnUndoUpdate = OfflineMutationQueue.enqueue(
            PendingCloudMutation(id: "c_resurrect_2", itemId: "a1", kind: .create),
            into: undoThenUpdate
        )
        #expect(afterCreateOnUndoUpdate.map(\.id) == ["u1", "upd1"])
        #expect(afterCreateOnUndoUpdate.map(\.kind) == [.undo, .update])

        // 2. Enqueueing .create when dependent mutations already exist inserts .create immediately before
        //    the earliest existing same-item mutation instead of appending after dependents.
        for depKind: CloudMutationKind in [.approve, .complete, .uncomplete, .update] {
            let existing = [PendingCloudMutation(id: "dep_\(depKind.rawValue)", itemId: "a2", kind: depKind)]
            let enqueued = OfflineMutationQueue.enqueue(
                PendingCloudMutation(id: "c_\(depKind.rawValue)", itemId: "a2", kind: .create),
                into: existing
            )
            #expect(enqueued.map(\.kind) == [.create, depKind])
            #expect(enqueued.map(\.id) == ["c_\(depKind.rawValue)", "dep_\(depKind.rawValue)"])
        }

        // Interleaved unrelated items keep their relative position while .create is inserted before a2's earliest mutation.
        let interleaved = [
            PendingCloudMutation(id: "b1_app", itemId: "b1", kind: .approve),
            PendingCloudMutation(id: "a2_upd", itemId: "a2", kind: .update),
            PendingCloudMutation(id: "c1_cmp", itemId: "c1", kind: .complete),
            PendingCloudMutation(id: "a2_cmp", itemId: "a2", kind: .complete),
        ]
        let interleavedWithCreate = OfflineMutationQueue.enqueue(
            PendingCloudMutation(id: "a2_create", itemId: "a2", kind: .create),
            into: interleaved
        )
        #expect(interleavedWithCreate.map(\.id) == ["b1_app", "a2_create", "a2_upd", "c1_cmp", "a2_cmp"])

        // Re-enqueueing .create deduplicates the prior .create and keeps it ahead of same-item dependents.
        let deduplicatedCreate = OfflineMutationQueue.enqueue(
            PendingCloudMutation(id: "a2_create_2", itemId: "a2", kind: .create),
            into: interleavedWithCreate
        )
        #expect(deduplicatedCreate.map(\.id) == ["b1_app", "a2_create_2", "a2_upd", "c1_cmp", "a2_cmp"])

        // 3. orderedForFlush reorders legacy persisted queues where .create appeared after dependent mutations
        //    while preserving relative order across unrelated items.
        let legacyQueue = [
            PendingCloudMutation(id: "a2_upd", itemId: "a2", kind: .update),
            PendingCloudMutation(id: "b1_app", itemId: "b1", kind: .approve),
            PendingCloudMutation(id: "a2_create", itemId: "a2", kind: .create),
        ]
        let orderedLegacy = OfflineMutationQueue.orderedForFlush(legacyQueue)
        #expect(orderedLegacy.map(\.id) == ["a2_create", "a2_upd", "b1_app"])
        #expect(orderedLegacy.map(\.kind) == [.create, .update, .approve])

        let multiItemLegacy = [
            PendingCloudMutation(id: "b1_app", itemId: "b1", kind: .approve),
            PendingCloudMutation(id: "a2_upd", itemId: "a2", kind: .update),
            PendingCloudMutation(id: "c1_cmp", itemId: "c1", kind: .complete),
            PendingCloudMutation(id: "a2_cmp", itemId: "a2", kind: .complete),
            PendingCloudMutation(id: "c1_create", itemId: "c1", kind: .create),
            PendingCloudMutation(id: "a2_create", itemId: "a2", kind: .create),
        ]
        let orderedMulti = OfflineMutationQueue.orderedForFlush(multiItemLegacy)
        #expect(orderedMulti.map(\.id) == ["b1_app", "a2_create", "a2_upd", "c1_create", "c1_cmp", "a2_cmp"])

        // Already-ordered queues are returned unchanged.
        let alreadyOrdered = [
            PendingCloudMutation(id: "a2_create", itemId: "a2", kind: .create),
            PendingCloudMutation(id: "b1_app", itemId: "b1", kind: .approve),
            PendingCloudMutation(id: "a2_upd", itemId: "a2", kind: .update),
        ]
        #expect(OfflineMutationQueue.orderedForFlush(alreadyOrdered) == alreadyOrdered)

        // 4. Full-queue (maxQueueSize == 100) recovery: enqueueing .create when index 0 is a same-item
        //    dependent mutation (with no prior .create) must retain the newly enqueued .create and evict
        //    the oldest pre-existing entry rather than silently dropping index 0 (the new .create).
        var fullQueueIndex0Dep: [PendingCloudMutation] = [
            PendingCloudMutation(id: "a_full_upd", itemId: "a_full", kind: .update)
        ]
        for i in 1..<OfflineMutationQueue.maxQueueSize {
            fullQueueIndex0Dep.append(
                PendingCloudMutation(id: "other_\(i)", itemId: "other_\(i)", kind: .approve)
            )
        }
        #expect(fullQueueIndex0Dep.count == OfflineMutationQueue.maxQueueSize)
        let afterFullCreate = OfflineMutationQueue.enqueue(
            PendingCloudMutation(id: "a_full_create", itemId: "a_full", kind: .create),
            into: fullQueueIndex0Dep
        )
        #expect(afterFullCreate.count == OfflineMutationQueue.maxQueueSize)
        #expect(afterFullCreate.first?.id == "a_full_create")
        #expect(afterFullCreate.first?.kind == .create)
        #expect(!afterFullCreate.contains(where: { $0.id == "a_full_upd" }))
        #expect(afterFullCreate[1].id == "other_1")
        #expect(afterFullCreate.last?.id == "other_\(OfflineMutationQueue.maxQueueSize - 1)")

        // When a 100-item queue has a same-item dependent at index 0 AND another dependent later in the queue,
        // the new .create stays at index 0 ahead of the remaining dependent while evicting only index 0.
        var fullQueueMultiDep = fullQueueIndex0Dep
        fullQueueMultiDep[50] = PendingCloudMutation(id: "a_full_cmp", itemId: "a_full", kind: .complete)
        let afterFullMultiDepCreate = OfflineMutationQueue.enqueue(
            PendingCloudMutation(id: "a_full_create_2", itemId: "a_full", kind: .create),
            into: fullQueueMultiDep
        )
        #expect(afterFullMultiDepCreate.count == OfflineMutationQueue.maxQueueSize)
        #expect(afterFullMultiDepCreate.filter { $0.itemId == "a_full" }.map(\.id) == ["a_full_create_2", "a_full_cmp"])
        #expect(afterFullMultiDepCreate.filter { $0.itemId == "a_full" }.map(\.kind) == [.create, .complete])

        // When a 100-item queue has an unrelated entry at index 0 and a same-item dependent at index 1,
        // the unrelated index 0 entry is evicted and [.create, dep] remain adjacent at indices 0 and 1.
        var fullQueueIndex1Dep: [PendingCloudMutation] = [
            PendingCloudMutation(id: "oldest_other", itemId: "other_0", kind: .approve),
            PendingCloudMutation(id: "a_idx1_app", itemId: "a_idx1", kind: .approve),
        ]
        for i in 2..<OfflineMutationQueue.maxQueueSize {
            fullQueueIndex1Dep.append(
                PendingCloudMutation(id: "pad_\(i)", itemId: "pad_\(i)", kind: .update)
            )
        }
        let afterIndex1Create = OfflineMutationQueue.enqueue(
            PendingCloudMutation(id: "a_idx1_create", itemId: "a_idx1", kind: .create),
            into: fullQueueIndex1Dep
        )
        #expect(afterIndex1Create.count == OfflineMutationQueue.maxQueueSize)
        #expect(!afterIndex1Create.contains(where: { $0.id == "oldest_other" }))
        #expect(afterIndex1Create[0].id == "a_idx1_create")
        #expect(afterIndex1Create[1].id == "a_idx1_app")

        // Oversized legacy queue (> maxQueueSize) where insertIndex < overflow still retains the new .create
        // ahead of remaining same-item dependents and evicts the oldest pre-existing entries.
        var oversizedLegacy: [PendingCloudMutation] = []
        for i in 0..<(OfflineMutationQueue.maxQueueSize + 5) {
            if i == 2 {
                oversizedLegacy.append(PendingCloudMutation(id: "a_over_upd", itemId: "a_over", kind: .update))
            } else if i == 80 {
                oversizedLegacy.append(PendingCloudMutation(id: "a_over_cmp", itemId: "a_over", kind: .complete))
            } else {
                oversizedLegacy.append(PendingCloudMutation(id: "leg_\(i)", itemId: "leg_\(i)", kind: .approve))
            }
        }
        let afterOversizedCreate = OfflineMutationQueue.enqueue(
            PendingCloudMutation(id: "a_over_create", itemId: "a_over", kind: .create),
            into: oversizedLegacy
        )
        #expect(afterOversizedCreate.count == OfflineMutationQueue.maxQueueSize)
        #expect(afterOversizedCreate[0].id == "a_over_create")
        #expect(afterOversizedCreate[1].id == "leg_6")
        #expect(afterOversizedCreate.filter { $0.itemId == "a_over" }.map(\.id) == ["a_over_create", "a_over_cmp"])
    }

    @Test("Iter 104 REL-1: Flush reconciliation fences .create superseded by .dismiss/.undo, preserves queued .complete and local metadata, and blocks cross-account responses")
    func flushReconciliationFencesSupersededCreatePreservesQueuedCompleteAndAccountBoundaries() {
        let userId = "user_flush_104"
        let itemId = "act_flush_create_1"
        let mutCreate = PendingCloudMutation(id: "mut_create_1", itemId: itemId, kind: .create)
        let mutComplete = PendingCloudMutation(id: "mut_complete_1", itemId: itemId, kind: .complete)
        let mutDismiss = PendingCloudMutation(id: "mut_dismiss_1", itemId: itemId, kind: .dismiss)
        let mutUndo = PendingCloudMutation(id: "mut_undo_1", itemId: itemId, kind: .undo)

        let localCreatedEvent = ActionItem(
            id: itemId,
            userId: userId,
            sessionId: "sess_flush_104",
            kind: .calendarEvent,
            title: "Design review",
            status: .pending,
            start: "2027-01-03T10:00:00",
            end: "2027-01-03T11:00:00",
            appleEventId: "ek_local_design",
            conflictWarning: "Overlaps standup",
            updatedAt: "2027-01-02T10:00:00Z"
        )
        let serverCreatedRaw = ActionItem(
            id: itemId,
            userId: userId,
            sessionId: "sess_flush_104",
            kind: .calendarEvent,
            title: "Design review",
            status: .pending,
            start: "2027-01-03T10:00:00",
            end: "2027-01-03T11:00:00",
            externalId: "gcal_design_42",
            appleEventId: nil,
            conflictWarning: nil,
            updatedAt: "2027-01-02T10:05:00Z"
        )

        // 1. In-flight .create superseded by .dismiss must NOT resurrect dismissed item or mutate pendingMutations.
        var dismissedLocally = localCreatedEvent
        dismissedLocally.status = .dismissed
        dismissedLocally.appleEventId = nil
        dismissedLocally.conflictWarning = nil
        let queueAfterDismiss = OfflineMutationQueue.enqueue(mutDismiss, into: [mutCreate])
        #expect(queueAfterDismiss == [mutDismiss])

        let recCreateAfterDismiss = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: serverCreatedRaw,
            into: [dismissedLocally],
            pendingMutations: queueAfterDismiss,
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: mutCreate.id
        )
        #expect(!recCreateAfterDismiss.didChangeState)
        #expect(!recCreateAfterDismiss.didRemoveMutation)
        #expect(!recCreateAfterDismiss.didUpdateItem)
        #expect(recCreateAfterDismiss.actionItems == [dismissedLocally])
        #expect(recCreateAfterDismiss.pendingMutations == [mutDismiss])

        // 2. In-flight .create superseded by .undo must NOT resurrect undone item or mutate pendingMutations.
        var undoneLocally = localCreatedEvent
        undoneLocally.status = .undone
        undoneLocally.appleEventId = nil
        let queueAfterUndo = OfflineMutationQueue.enqueue(mutUndo, into: [mutCreate])
        #expect(queueAfterUndo == [mutUndo])

        let recCreateAfterUndo = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: serverCreatedRaw,
            into: [undoneLocally],
            pendingMutations: queueAfterUndo,
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: mutCreate.id
        )
        #expect(!recCreateAfterUndo.didChangeState)
        #expect(recCreateAfterUndo.actionItems == [undoneLocally])
        #expect(recCreateAfterUndo.pendingMutations == [mutUndo])

        // 3. In-flight .create arriving while a follow-up .complete is queued retains .completed,
        //    adopts server externalId, preserves local appleEventId/conflictWarning, and removes ONLY .create.
        var completedLocally = localCreatedEvent
        completedLocally.kind = .task
        completedLocally.status = .completed
        var serverCreatedTask = serverCreatedRaw
        serverCreatedTask.kind = .task
        serverCreatedTask.status = .created
        serverCreatedTask.externalId = "gtask_design_42"
        // Backfill local appleEventId & conflictWarning before reconciling (as flushPendingCloudMutations does).
        var backfilledServerTask = serverCreatedTask
        if backfilledServerTask.appleEventId == nil { backfilledServerTask.appleEventId = completedLocally.appleEventId }
        if backfilledServerTask.conflictWarning == nil { backfilledServerTask.conflictWarning = completedLocally.conflictWarning }

        let queueCreateThenComplete = OfflineMutationQueue.enqueue(mutComplete, into: [mutCreate])
        #expect(queueCreateThenComplete == [mutCreate, mutComplete])

        let recCreateWithQueuedComplete = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: backfilledServerTask,
            into: [completedLocally],
            pendingMutations: queueCreateThenComplete,
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: mutCreate.id
        )
        #expect(recCreateWithQueuedComplete.didRemoveMutation)
        #expect(recCreateWithQueuedComplete.didUpdateItem)
        #expect(recCreateWithQueuedComplete.pendingMutations == [mutComplete])
        let mergedTask = recCreateWithQueuedComplete.actionItems[0]
        #expect(mergedTask.status == .completed)
        #expect(mergedTask.externalId == "gtask_design_42")
        #expect(mergedTask.appleEventId == "ek_local_design")
        #expect(mergedTask.conflictWarning == "Overlaps standup")

        // 4. Normal .create flush with backfilled local appleEventId and conflictWarning preserves both when nil on server.
        var backfilledServerEvent = serverCreatedRaw
        if backfilledServerEvent.appleEventId == nil { backfilledServerEvent.appleEventId = localCreatedEvent.appleEventId }
        if backfilledServerEvent.conflictWarning == nil { backfilledServerEvent.conflictWarning = localCreatedEvent.conflictWarning }

        let recCreateNormal = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: backfilledServerEvent,
            into: [localCreatedEvent],
            pendingMutations: [mutCreate],
            expectedItemId: itemId,
            activeUserId: userId,
            expectedMutationId: mutCreate.id
        )
        #expect(recCreateNormal.didRemoveMutation)
        #expect(recCreateNormal.didUpdateItem)
        #expect(recCreateNormal.pendingMutations.isEmpty)
        #expect(recCreateNormal.actionItems[0].externalId == "gcal_design_42")
        #expect(recCreateNormal.actionItems[0].appleEventId == "ek_local_design")
        #expect(recCreateNormal.actionItems[0].conflictWarning == "Overlaps standup")

        // 5. Account switch invalidates AccountSession.Request AND mismatched activeUserId blocks item overwrite.
        var session = AccountSession()
        let settingsA = CloudSettings(serverURL: "https://api.example.com", userId: userId)
        let settingsB = CloudSettings(serverURL: "https://api.example.com", userId: "user_other_104")
        let flushRequestA = session.request(for: settingsA)
        #expect(session.accepts(flushRequestA, in: settingsA))

        session.invalidate()
        #expect(!session.accepts(flushRequestA, in: settingsB))
        #expect(!session.matches(flushRequestA, in: settingsB))
        #expect(!session.accepts(flushRequestA, in: settingsA))

        var accountBItem = localCreatedEvent
        accountBItem.userId = "user_other_104"
        accountBItem.title = "Account B item"
        let recCrossAccount = ActionSyncMerger.reconcileIntentServerResponse(
            serverItem: backfilledServerEvent,
            into: [accountBItem],
            pendingMutations: [mutCreate],
            expectedItemId: itemId,
            activeUserId: settingsB.userId,
            expectedMutationId: mutCreate.id
        )
        #expect(!recCrossAccount.didUpdateItem)
        #expect(recCrossAccount.actionItems == [accountBItem])
    }
}
