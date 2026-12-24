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

    @Test func controlKindAndExtensionReconciliationPlan() {
        #expect(FocusWidgetTimeline.kind == "MeekerFocusWidget")
        #expect(FocusWidgetTimeline.controlKind == "com.meeker.control.focustimer")

        let prior = timer
        let fresh = timer
        let existing = [
            ("old-1", prior.id, FocusActivityState(prior)),
            ("old-2", prior.id, FocusActivityState(prior)),
        ]
        // Negative control: background/extension reconciliation (allowStart: false) must end
        // mismatched activities without emitting a `.request` for the newly started session.
        let replaced = FocusActivityPlan(existing: existing, current: fresh, allowStart: false, now: start)
        #expect(replaced.changes == [.end("old-1"), .end("old-2")])
        #expect(!replaced.changes.contains {
            if case .request = $0 { return true }
            return false
        })

        // Extending the matching session updates the primary activity and trims any duplicate.
        let extended = prior.extended(bySeconds: 300, at: start.addingTimeInterval(600))
        let extendedPlan = FocusActivityPlan(existing: existing, current: extended, allowStart: false, now: start.addingTimeInterval(600))
        #expect(extendedPlan.changes == [.update("old-1", FocusActivityState(extended)), .end("old-2")])
    }

    @Test func hourFormattingClampedExtensionsAndPausedProgressPreserveCompactPayload() throws {
        // Negative control: < 3600s preserves exact MM:SS with no "0:" prefix and usesHours == false.
        let underHour = FocusSessionState(itemId: "t1", itemTitle: "Sprint", durationSeconds: 3599, startedAt: start)
        #expect(underHour.formattedRemaining(at: start) == "59:59")
        #expect(!underHour.formattedRemaining(at: start).hasPrefix("0:"))
        let underHourState = FocusActivityState(underHour)
        #expect(underHourState.usesHours == false)

        // Positive control: >= 3600s formats as H:MM:SS and sets usesHours == true.
        let exactHour = FocusSessionState(itemId: "t1", itemTitle: "Deep Work", durationSeconds: 3600, startedAt: start)
        #expect(exactHour.formattedRemaining(at: start) == "1:00:00")
        let seventyFive = FocusSessionState(itemId: "t1", itemTitle: "Deep Work", durationSeconds: 4505, startedAt: start)
        #expect(seventyFive.formattedRemaining(at: start) == "1:15:05")
        let seventyFiveState = FocusActivityState(seventyFive)
        #expect(seventyFiveState.usesHours == true)

        // Pausing a 75m sprint after 30m leaves 45m (< 1h): usesHours flips false so paused label shows 45:00.
        let pausedUnderHour = seventyFive.paused(at: start.addingTimeInterval(30 * 60 + 5))
        #expect(pausedUnderHour.formattedRemaining(at: start) == "45:00")
        let pausedState = FocusActivityState(pausedUnderHour)
        #expect(pausedState.usesHours == false)
        #expect(abs(pausedState.clampedPausedProgress - (1805.0 / 4505.0)) < 0.0001)

        // Payload still encodes strictly 3 keys (< 256 bytes) with no computed-property leakage.
        let encoded = try JSONEncoder().encode(seventyFiveState)
        let json = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        #expect(Set(json.keys).isSubset(of: ["start", "duration", "pausedSeconds"]))
        #expect(encoded.count < 256)

        // Overflow / upper-bound guard: huge extension clamps safely to maxDurationSeconds (<= Int32.max),
        // and extending an active running timer already at cap is a strict identity no-op (preserving sub-second startedAt).
        let huge = seventyFive.extended(bySeconds: Int.max, at: start)
        #expect(huge.totalDurationSeconds == FocusSessionState.maxDurationSeconds)
        #expect(huge.totalDurationSeconds <= Int(Int32.max))
        let atCap = huge.extended(bySeconds: 300, at: start.addingTimeInterval(12.6))
        #expect(atCap == huge)
        #expect(atCap.startedAt == huge.startedAt)

        // Clamped paused progress negative controls for corrupt JSON payloads (duration <= 0 or pausedSeconds > duration / < 0).
        let overPausedJSON = #"{"start":0,"duration":1500,"pausedSeconds":2500}"#.data(using: .utf8)!
        let overPaused = try JSONDecoder().decode(FocusActivityState.self, from: overPausedJSON)
        #expect(overPaused.clampedPausedProgress == 0.0)

        let negativePausedJSON = #"{"start":0,"duration":1500,"pausedSeconds":-50}"#.data(using: .utf8)!
        let negativePaused = try JSONDecoder().decode(FocusActivityState.self, from: negativePausedJSON)
        #expect(negativePaused.clampedPausedProgress == 1.0)

        let zeroDurationJSON = #"{"start":0,"duration":0,"pausedSeconds":10}"#.data(using: .utf8)!
        let zeroDuration = try JSONDecoder().decode(FocusActivityState.self, from: zeroDurationJSON)
        #expect(zeroDuration.clampedPausedProgress == 1.0)
    }
}
