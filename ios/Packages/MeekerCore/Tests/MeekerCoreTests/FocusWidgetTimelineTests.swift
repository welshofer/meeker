import Foundation
import Testing
@testable import MeekerCore

private struct NoWidgetCredentials: SecureTokenBackend {
    func read(account: String) -> String? {
        Issue.record("Read credentials for a local timer")
        return nil
    }
    func write(_ value: String?, account: String) { Issue.record("Wrote credentials for a local timer") }
    func delete(account: String) { Issue.record("Deleted credentials for a local timer") }
}

struct FocusWidgetTimelineTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var timer: FocusSessionState {
        FocusSessionState(itemId: "private-ID", itemTitle: "Private title", startedAt: now)
    }

    @Test func nativeCountdownNeedsOnlyOneFinishTransition() {
        let timing = FocusActivityState(timer)
        let current = now.addingTimeInterval(100)
        let deadline = now.addingTimeInterval(1500)
        let clock = FocusWidgetTimeline(timing, now: current)
        #expect(clock.moments.map(\.date) == [current, deadline])
        #expect(clock.moments.map(\.phase) == [.running, .finished])
        #expect(clock.moments.allSatisfy { $0.destination == FocusActivityState.destination })
        #expect(clock.refreshDate > current)
        for after in [deadline, deadline.addingTimeInterval(1)] {
            let finished = FocusWidgetTimeline(timing, now: after)
            #expect(finished.moments.map(\.phase) == [.finished])
        }
    }

    @Test func pausedSessionDoesNotExpireUntilResumed() {
        let paused = timer.paused(at: now.addingTimeInterval(90))
        let later = now.addingTimeInterval(86400)
        let clock = FocusWidgetTimeline(FocusActivityState(paused), now: later)
        #expect(clock.moments.map(\.phase) == [.paused])
        #expect(clock.moments.first?.timing?.pausedSeconds == 1410)
        let resumed = paused.extended(bySeconds: 300, at: later).resumed(at: later)
        let active = FocusWidgetTimeline(FocusActivityState(resumed), now: later)
        #expect(active.moments.last?.date == later.addingTimeInterval(1710))
        #expect(active.moments.map(\.phase) == [.running, .finished])
    }

    @Test func idleAndActiveRoutesContainNoReminderOrSessionData() {
        let idle = FocusWidgetTimeline(nil, now: now)
        #expect(idle.moments.count == 1)
        #expect(idle.moments[0].timing == nil)
        #expect(idle.moments[0].destination.absoluteString == "meeker://today?bucket=tasks")
        let other = FocusSessionState(itemId: "another", itemTitle: "New name", startedAt: now, alertEnabled: true)
        let first = FocusWidgetTimeline(FocusActivityState(timer), now: now)
        let second = FocusWidgetTimeline(FocusActivityState(other), now: now)
        #expect(first.moments == second.moments)
        #expect(first.moments[0].destination.absoluteString == "meeker://today?bucket=focus")
    }

    @Test func widgetReadsOnlySavedLocalTimingAndRespectsTheAccountAndLock() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let app = SharedStore(directoryURL: folder, tokenStore: InMemoryTokenBackend())
        let widget = SharedStore(directoryURL: folder, tokenStore: NoWidgetCredentials())
        let file = folder.appendingPathComponent("meeker-state-v1.json")
        #expect(widget.focusWidgetTiming() == nil)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        app.mutate {
            $0.cloudSettings = CloudSettings(userId: "original", firebaseIdToken: "fixture")
            $0.actionItems = [ActionItem(id: timer.itemId, userId: "original", kind: .task,
                                         title: timer.itemTitle, status: .created)]
            $0.activeFocusSession = timer
        }
        let before = try Data(contentsOf: file)
        #expect(widget.focusWidgetTiming() == FocusActivityState(timer))
        #expect(try Data(contentsOf: file) == before)

        let lock = folder.appendingPathComponent("meeker-state-v1.lock")
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
        #expect(widget.focusWidgetTiming() == nil)
        #expect(try Data(contentsOf: file) == before)
        try FileManager.default.removeItem(at: lock)
        #expect(widget.focusWidgetTiming() == FocusActivityState(timer))
        app.mutate { $0.actionItems[0].status = .completed }
        #expect(widget.focusWidgetTiming() == nil)
        app.mutate {
            $0.actionItems[0].status = .created
            $0.activeFocusSession = timer
        }
        #expect(widget.focusWidgetTiming() != nil)
        app.mutate { $0.cloudSettings.userId = "other" }
        #expect(widget.focusWidgetTiming() == nil)
    }

    @Test func momentCompletionFractionAndInlineStatusTrackRunningPausedAndFinished() {
        let idle = FocusWidgetTimeline(nil, now: now).moments[0]
        #expect(idle.completionFraction == 0)
        #expect(idle.inlineStatus == "Meeker Focus")

        let halfway = FocusWidgetTimeline(FocusActivityState(timer), now: now.addingTimeInterval(750)).moments[0]
        #expect(abs(halfway.completionFraction - 0.5) < 0.01)
        #expect(halfway.inlineStatus == "Focusing")

        let paused = FocusWidgetTimeline(FocusActivityState(timer.paused(at: now.addingTimeInterval(375))), now: now.addingTimeInterval(500)).moments[0]
        #expect(abs(paused.completionFraction - 0.25) < 0.01)
        #expect(paused.inlineStatus == "Focus paused")

        let finished = FocusWidgetTimeline(FocusActivityState(timer), now: now.addingTimeInterval(1500)).moments[0]
        #expect(finished.completionFraction == 1.0)
        #expect(finished.inlineStatus == "Focus complete")
    }
}
