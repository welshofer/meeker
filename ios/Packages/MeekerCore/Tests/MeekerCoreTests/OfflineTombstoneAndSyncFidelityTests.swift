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
}
