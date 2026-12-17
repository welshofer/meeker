import Foundation
import Testing
@testable import MeekerCore

struct FocusActivityTests {
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var timer: FocusSessionState {
        FocusSessionState(itemId: "private-reminder-id", itemTitle: "Private title", startedAt: start)
    }

    @Test func payloadContainsOnlyTiming() throws {
        let session = timer
        for sample in [session, session.paused(at: start.addingTimeInterval(42))] {
            let state = FocusActivityState(sample)
            let data = try JSONEncoder().encode(state)
            let content = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            #expect(Set(content.keys).isSubset(of: ["start", "duration", "pausedSeconds"]))
            #expect(data.count < 256)
            #expect(try JSONDecoder().decode(FocusActivityState.self, from: data) == state)
            #expect(!String(decoding: data, as: UTF8.self).lowercased().contains("private"))
        }
        #expect(FocusActivityState.destination.absoluteString == "meeker://today?bucket=focus")
    }

    @Test func clockStopsAtZeroAndPausesDoNotExpire() {
        let session = timer
        let original = FocusActivityState(session)
        let deadline = start.addingTimeInterval(1500)
        #expect(original.staleDate == deadline)
        #expect(original.phase(stale: false, at: deadline.addingTimeInterval(-0.1)) == .running)
        #expect(original.phase(stale: false, at: deadline) == .finished)
        #expect(original.phase(stale: true, at: start) == .finished)
        let paused = session.paused(at: start.addingTimeInterval(100))
        let frozen = FocusActivityState(paused)
        #expect(frozen.pausedSeconds == 1400 && frozen.staleDate == nil)
        #expect(frozen.phase(stale: true, at: deadline) == .paused)
        let longer = paused.extended(bySeconds: 300, at: deadline)
        let resumed = FocusActivityState(longer.resumed(at: deadline))
        #expect(resumed.interval.upperBound == deadline.addingTimeInterval(1700))
        #expect(resumed.staleDate == resumed.interval.upperBound)
        #expect(resumed.phase(stale: false, at: deadline) == .running)
    }

    @Test func restartReplacesOldActivityAndEndCleansUp() {
        let old = timer
        let next = timer
        let existing = [("running", old.id, FocusActivityState(old))]
        #expect(FocusActivityPlan(existing: existing, current: next, allowStart: true, now: start).changes ==
            [.end("running"), .request(next.id, FocusActivityState(next))])
        #expect(FocusActivityPlan(existing: existing, current: nil, allowStart: false).changes == [.end("running")])
        #expect(FocusActivityPlan(existing: existing, current: next, allowStart: false).changes == [.end("running")])
        let expired = FocusActivityPlan(existing: [], current: old, allowStart: true, now: start.addingTimeInterval(1500))
        #expect(expired.changes.isEmpty)
    }

    @Test func editsAndRestoreRespectDismissalAndCleanDuplicates() {
        let session = timer
        let paused = session.paused(at: start.addingTimeInterval(5))
        let state = FocusActivityState(session)
        let existing = [("first", session.id, state), ("duplicate", session.id, state)]
        let changed = FocusActivityPlan(existing: existing, current: paused, allowStart: false)
        #expect(changed.changes == [.update("first", FocusActivityState(paused)), .end("duplicate")])
        let restored = FocusActivityPlan(existing: [existing[0]], current: session, allowStart: true, now: start)
        #expect(restored.changes.isEmpty)
        let dismissed = FocusActivityPlan(existing: [], current: paused, allowStart: false, now: start)
        #expect(dismissed.changes.isEmpty)
    }
}
