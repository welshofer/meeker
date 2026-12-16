import Foundation
import Testing
@testable import MeekerCore

struct CaptureActivityTests {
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
        let excerpt = CapturePhase.excerpt(String(repeating: "🎧", count: 1800) + "  résumé")
        #expect(excerpt.words == 2)
        #expect(excerpt.text.utf8.count <= 483)
        #expect(excerpt.text.hasSuffix("🎧 résumé"))
        #expect(CapturePhase.excerpt("1 2 3 4 5 6 7 8 9 10 11 12 13").text == "2 3 4 5 6 7 8 9 10 11 12 13")
        #expect(CapturePhase.excerpt("  \n").words == 0)
    }
}
