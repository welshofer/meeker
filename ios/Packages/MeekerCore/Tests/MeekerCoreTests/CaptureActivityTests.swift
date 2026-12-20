import Foundation
import Testing
@testable import MeekerCore

struct CaptureActivityTests {
    @Test func collapsedPhasesHaveUniqueSymbolsAndNames() {
        let phases = CapturePhase.allCases
        #expect(Set(phases.map(\.symbolName)).count == phases.count)
        #expect(Set(phases.map(\.title)).count == phases.count)
        #expect(Set(phases.map(\.compactTitle)).count == phases.count)
        #expect(phases.allSatisfy { !$0.symbolName.isEmpty && (1...12).contains($0.compactTitle.count) })
        #expect(CapturePhase.interrupted.symbolName == "mic.slash.fill")
        #expect(CapturePhase.paused.compactTitle == "Paused")
        #expect(CapturePhase.meeting.symbolName == "person.2.fill")
    }

    @Test func meetingControlsNeverStopSpeech() {
        let phase = CapturePhase(meeting: true, analyzing: true, paused: true)
        #expect(phase == .paused)
        #expect(phase.suspended)
        #expect(phase.destination.absoluteString == "meeker://capture")
        #expect(CapturePhase(meeting: true, analyzing: true, paused: true, interrupted: true) == .interrupted)
        #expect(CapturePhase(meeting: true, analyzing: true) == .transcribing)
        #expect(CapturePhase(meeting: false, analyzing: true).destination.query == "action=stop")
    }

    @Test func previewRetainsRecentWordsWithinBudget() {
        let excerpt = CapturePhase.excerpt(String(repeating: "🎧", count: 1800) + "  résumé", allowed: true)
        #expect(excerpt.words == 2)
        #expect(excerpt.text.utf8.count <= 483)
        #expect(excerpt.text.hasSuffix("🎧 résumé"))
        #expect(CapturePhase.excerpt("1 2 3 4 5 6 7 8 9 10 11 12 13", allowed: true).text == "2 3 4 5 6 7 8 9 10 11 12 13")
        #expect(CapturePhase.excerpt("  \n", allowed: true).words == 0)
    }

    @Test func privatePreviewKeepsCountsButNoWords() {
        let hidden = CapturePhase.excerpt("Confidential draft", allowed: false)
        #expect(hidden.words == 2)
        #expect(hidden.text.isEmpty)
    }

    @Test func clockFreezesAndResumesWithoutMeterDrift() {
        let now = Date(timeIntervalSince1970: 10_000)
        var clock = MeetingActivityClock()
        clock.update(elapsed: 0, suspended: false, now: now)
        clock.update(elapsed: 2, suspended: false, now: now.addingTimeInterval(2.8))
        #expect(clock.start == now)
        clock.update(elapsed: 3, suspended: true, now: now.addingTimeInterval(3))
        #expect(clock.start == nil)
        #expect(clock.frozenSeconds == 3)
        clock.update(elapsed: 3, suspended: false, now: now.addingTimeInterval(63))
        #expect(clock.frozenSeconds == nil)
        #expect(clock.start == now.addingTimeInterval(60))
    }

    @Test func systemAndUserMustBothAllowResumingAudio() {
        #expect(!MeetingActivityClock.shouldResume(wasPaused: false, systemAllows: false))
        #expect(!MeetingActivityClock.shouldResume(wasPaused: true, systemAllows: true))
        #expect(!MeetingActivityClock.shouldResume(wasPaused: true, systemAllows: false))
        #expect(MeetingActivityClock.shouldResume(wasPaused: false, systemAllows: true))
    }

    @Test func captureStaleDateAndClampedAudioGuardNonFiniteInputs() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(CapturePhase.listening.staleDate(at: now) == now.addingTimeInterval(120))
        #expect(CapturePhase.paused.staleDate(at: now) == now.addingTimeInterval(1_800))

        #expect(CapturePhase.clampedAudioLevel(.nan, suspended: false) == 0)
        #expect(CapturePhase.clampedAudioLevel(.infinity, suspended: false) == 0)
        #expect(CapturePhase.clampedAudioLevel(-5.0, suspended: false) == 0.05)
        #expect(CapturePhase.clampedAudioLevel(4.2, suspended: false) == 1.0)
        #expect(CapturePhase.clampedAudioLevel(0.8, suspended: true) == 0)
    }
}
