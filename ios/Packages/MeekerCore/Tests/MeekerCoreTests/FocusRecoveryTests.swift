import Foundation
import Testing
@testable import MeekerCore

struct FocusRecoveryTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private let task = ActionItem(id: "garden", userId: "first", kind: .task, title: "Current title", status: .created)

    private var running: FocusSessionState {
        FocusSessionState(itemId: task.id, itemTitle: "Previous title", startedAt: start)
    }

    @Test func pauseResumeAndExtensionSurviveReopeningWithoutDuplicatingTitles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = InMemoryTokenBackend()
        func open() -> SharedStore { SharedStore(directoryURL: root, tokenStore: backend) }
        let timer = running
        let saved = open().mutate {
            $0.cloudSettings.userId = "first"
            $0.actionItems = [task]
            $0.activeFocusSession = timer
        }
        let afterFive = start.addingTimeInterval(300)
        let live = try #require(open().load().activeFocusSession)
        #expect(live.id == timer.id)
        #expect(live.itemTitle == task.title)
        #expect(live.formattedRemaining(at: afterFive) == "20:00")
        let raw = try JSONEncoder().encode(FocusCheckpoint(timer, accountID: "first"))
        #expect(!String(decoding: raw, as: UTF8.self).contains("title"))
        for second in 0..<300 { _ = live.remainingSeconds(at: start.addingTimeInterval(Double(second))) }
        #expect(open().load().stateVersion == saved.stateVersion)

        let afterBreak = start.addingTimeInterval(900)
        open().mutate {
            $0.activeFocusSession = live.paused(at: afterFive).extended(bySeconds: 300, at: afterBreak)
            $0.actionItems[0].title = "Renamed task"
        }
        let paused = try #require(open().load().activeFocusSession)
        #expect(paused.id == timer.id && paused.isPaused)
        #expect(paused.itemTitle == "Renamed task")
        #expect(paused.remainingSeconds(at: afterBreak) == 1500)
        open().mutate { $0.activeFocusSession = paused.resumed(at: afterBreak) }
        let resumed = try #require(open().load().activeFocusSession)
        #expect(resumed.id == timer.id && !resumed.isPaused)
        #expect(resumed.remainingSeconds(at: afterBreak.addingTimeInterval(120)) == 1380)
        #expect(resumed.isFinished(at: afterBreak.addingTimeInterval(3600)))
        open().mutate { $0.activeFocusSession = nil }
        #expect(open().load().activeFocusSession == nil)
        #expect(open().load().actionItems.first?.status == .created)
    }

    @Test func completionAndAccountChangesCannotReviveOldTimers() {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = InMemoryTokenBackend()
        let app = SharedStore(directoryURL: root, tokenStore: backend)
        let widget = SharedStore(directoryURL: root, tokenStore: backend)
        var reminder = task
        reminder.externalId = "calendar"
        app.mutate {
            $0.actionItems = [reminder]
            $0.cloudSettings.userId = "first"
            $0.activeFocusSession = running
        }
        #expect(widget.load().activeFocusSession != nil)
        #expect(widget.toggleTaskCompletion(itemId: task.id)?.status == .completed)
        #expect(widget.toggleTaskCompletion(itemId: task.id)?.status == .created)
        #expect(app.load().activeFocusSession == nil)
        app.mutate { $0.activeFocusSession = running }
        widget.mutate { $0.cloudSettings.userId = "second" }
        widget.mutate { $0.cloudSettings.userId = "first" }
        #expect(app.load().activeFocusSession == nil)
        app.mutate { $0.activeFocusSession = running }
        widget.mutate { $0.actionItems.removeAll() }
        widget.mutate { $0.actionItems = [reminder] }
        #expect(app.load().activeFocusSession == nil)
    }

    @Test func staleControlsCannotReplaceOrEndAnotherTimer() {
        var state = SharedStore.PersistedState(actionItems: [task], cloudSettings: CloudSettings(userId: "first"))
        let initial = running
        let started = state.replaceFocus(nil, with: initial, accountID: "first")
        #expect(started)
        let ticket = FocusCheckpoint(initial, accountID: "first")
        let vanished = FocusSessionState(itemId: "gone", itemTitle: "Missing")
        let missing = state.replaceFocus(ticket, with: vanished, accountID: "first")
        #expect(!missing && state.activeFocusSession?.id == initial.id)
        let wrongUser = state.replaceFocus(ticket, with: nil, accountID: "second")
        #expect(!wrongUser)
        let newer = running
        let renewed = state.replaceFocus(ticket, with: newer, accountID: "first")
        #expect(renewed)
        let stale = state.replaceFocus(ticket, with: nil, accountID: "first")
        #expect(!stale && state.activeFocusSession?.id == newer.id)
    }

    @Test func invalidOrAmbiguousTasksDoNotRestore() {
        let checkpoint = FocusCheckpoint(running, accountID: "first")
        #expect(checkpoint.restore(accountID: "second", actions: [task]) == nil)
        #expect(checkpoint.restore(accountID: "first", actions: [task, task]) == nil)
        #expect(checkpoint.restore(accountID: "first", actions: []) == nil)
        var other = task
        other.userId = "second"
        #expect(checkpoint.restore(accountID: "first", actions: [other]) == nil)
        for status in ActionItemStatus.allCases where status != .created {
            other = task
            other.status = status
            #expect(checkpoint.restore(accountID: "first", actions: [other]) == nil)
        }
        other = task
        other.kind = .calendarEvent
        #expect(checkpoint.restore(accountID: "first", actions: [other]) == nil)
    }

    @Test func optionalTimerDoesNotBreakRecoveryOrEnterBackups() throws {
        var state = SharedStore.PersistedState(actionItems: [task], cloudSettings: CloudSettings(userId: "first"))
        let old = try JSONEncoder().encode(state)
        #expect(try JSONDecoder().decode(SharedStore.PersistedState.self, from: old).activeFocusSession == nil)
        state.activeFocusSession = running
        let data = try JSONEncoder().encode(state)
        var json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var record = try #require(json["focusCheckpoint"] as? [String: Any])
        record["pausedSeconds"] = -1
        for invalid in [record as Any, "bad timer" as Any] {
            json["focusCheckpoint"] = invalid
            let bytes = try JSONSerialization.data(withJSONObject: json)
            let loaded = try JSONDecoder().decode(SharedStore.PersistedState.self, from: bytes)
            #expect(loaded.activeFocusSession == nil)
            #expect(loaded.actionItems.first?.title == task.title)
        }
        let backup = try MeekerBackupCodec.encode(sessions: [], actionItems: [task], preferences: .init())
        #expect(!String(decoding: backup, as: UTF8.self).contains("focusCheckpoint"))
    }

    @Test func startAndToggleFocusTimerWorkAtomicallyAcrossIntentCalls() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = SharedStore(directoryURL: dir, tokenStore: InMemoryTokenBackend())
        store.mutate { state in
            state.cloudSettings.userId = "u1"
            state.actionItems = [ActionItem(id: "t1", userId: "u1", kind: .task, title: "Write Swift tests", status: .created)]
        }

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let started = try #require(store.startFocusTimer(itemId: "t1", minutes: 20, now: t0))
        #expect(started.itemId == "t1")
        #expect(started.totalDurationSeconds == 1_200)
        #expect(!started.isPaused)

        let paused = try #require(store.toggleActiveFocusTimer(now: t0.addingTimeInterval(300)))
        #expect(paused.isPaused)
        #expect(paused.pausedRemainingSeconds == 900)

        let resumed = try #require(store.toggleActiveFocusTimer(now: t0.addingTimeInterval(600)))
        #expect(!resumed.isPaused)
        #expect(resumed.remainingSeconds(at: t0.addingTimeInterval(600)) == 900)

        let pausedViaControl = try #require(store.setFocusTimerRunning(false, now: t0.addingTimeInterval(700)))
        #expect(pausedViaControl.isPaused)
        let resumedViaControl = try #require(store.setFocusTimerRunning(true, now: t0.addingTimeInterval(800)))
        #expect(!resumedViaControl.isPaused)

        let extended = try #require(store.extendActiveFocusTimer(minutes: 5, now: t0.addingTimeInterval(800)))
        #expect(extended.totalDurationSeconds == 1_500)
        #expect(extended.remainingSeconds(at: t0.addingTimeInterval(800)) == 1_200)
    }
}
