import Foundation
import Testing
@testable import MeekerCore

struct FocusFinishAlertTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var timer: FocusSessionState {
        FocusSessionState(itemId: "garden", itemTitle: "Private garden task", startedAt: start)
    }

    @Test func offByDefaultAndOnlySchedulesWhileRunning() throws {
        let first = timer
        #expect(FocusFinishAlert(first, now: start) == nil)
        #expect(FocusFinishAlert(nil, now: start) == nil)
        let enabled = first.withFinishAlert(true)
        #expect(enabled.id == first.id)
        let alert = try #require(FocusFinishAlert(enabled, now: start))
        #expect(alert.delay(at: start) == 1500)
        #expect(alert.delay(at: start.addingTimeInterval(1499.9)) == 1)
        #expect(alert.delay(at: start.addingTimeInterval(1501)) == nil)
        #expect(FocusFinishAlert(enabled, now: alert.deadline) == nil)
        #expect(FocusFinishAlert(enabled.withFinishAlert(false), now: start) == nil)
        let next = timer
        #expect(next.id != enabled.id && !next.alertEnabled)
        #expect(FocusActivityState(first) == FocusActivityState(enabled))
    }

    @Test func optInSurvivesPauseReopenAndExtensionWithoutChangingTheTime() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let backend = InMemoryTokenBackend()
        func store() -> SharedStore { SharedStore(directoryURL: root, tokenStore: backend) }
        let task = ActionItem(id: "garden", userId: "one", kind: .task, title: "Private garden task", status: .created)
        let optedIn = timer.withFinishAlert(true)
        let paused = optedIn.paused(at: start.addingTimeInterval(240))
        store().mutate {
            $0.cloudSettings.userId = "one"
            $0.actionItems = [task]
            $0.activeFocusSession = paused
        }
        let afterBreak = start.addingTimeInterval(2500)
        let restored = try #require(store().load().activeFocusSession)
        #expect(restored == paused)
        #expect(FocusFinishAlert(restored, now: afterBreak) == nil)
        let extended = restored.extended(bySeconds: 300, at: afterBreak)
        #expect(FocusFinishAlert(extended, now: afterBreak) == nil)
        let resumed = extended.resumed(at: afterBreak)
        #expect(FocusFinishAlert(resumed, now: afterBreak)?.delay(at: afterBreak) == 1560)
        let longer = resumed.extended(bySeconds: 300, at: afterBreak)
        #expect(FocusFinishAlert(longer, now: afterBreak)?.delay(at: afterBreak) == 1860)
        store().mutate { $0.cloudSettings.userId = "two" }
        #expect(store().load().activeFocusSession == nil)
    }

    @Test func legacyCheckpointsAreQuietAndCompareEqual() throws {
        let first = timer
        let checkpoint = FocusCheckpoint(first, accountID: "one")
        let data = try JSONEncoder().encode(checkpoint)
        #expect(!String(decoding: data, as: UTF8.self).contains("alertEnabled"))
        let old = try JSONDecoder().decode(FocusCheckpoint.self, from: data)
        let item = ActionItem(id: "garden", userId: "one", kind: .task, title: "Current", status: .created)
        let loaded = try #require(old.restore(accountID: "one", actions: [item]))
        #expect(!loaded.alertEnabled && old == FocusCheckpoint(loaded, accountID: "one"))
        let enabled = FocusCheckpoint(loaded.withFinishAlert(true), accountID: "one")
        #expect(enabled != old)
    }

    @Test func alertCarriesOnlyGenericCopyAndAcceptsOnlyItsOwnDefaultTap() {
        let category = FocusFinishAlert.category
        let link = FocusActivityState.destination.absoluteString
        let copy = FocusFinishAlert.title + FocusFinishAlert.body + FocusFinishAlert.identifier + link
        #expect(!copy.lowercased().contains("garden"))
        #expect(BriefingAction.destination(category: category, action: nil, defaultLink: link)?.absoluteString == link)
        #expect(BriefingAction.destination(category: "", action: nil, defaultLink: link) == nil)
        #expect(BriefingAction.destination(category: category, action: "dismiss", defaultLink: link) == nil)
        for route in [link + "&id=private", "meeker://today", "meeker://capture?autostart=true", "meeker://research?id=x"] {
            #expect(BriefingAction.destination(category: category, action: nil, defaultLink: route) == nil)
        }
    }

    @Test @MainActor func committedTimerCancellationSurvivesACancelledView() async {
        let schedule = BriefingSchedule()
        var removed = false
        let view = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            let removal = schedule.replace(committed: true) {
                removed = true
                return true
            }
            return await removal.value
        }
        let result = await view.value
        #expect(removed && result)
    }
}
