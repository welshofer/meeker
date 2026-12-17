import Foundation
import Testing
@testable import MeekerCore

struct ReportPlaybackTests {
    private let session = UUID()
    private func track(_ elapsed: Double = 25, playing: Bool = true) -> ReportPlayback {
        ReportPlayback(sessionID: session, duration: 45, elapsed: elapsed, rate: 1.25, playing: playing)
    }

    @Test func artworkAndTimingNeedNoReportFields() {
        #expect(ReportPlayback.title == "Meeker audio")
        #expect(track().duration == 45)
        #expect(track().elapsed == 25)
        #expect(track().rate == 1.25)
        #expect(track(playing: false).rate == 0)
        #expect(track().resolve(.toggle, from: session) == .pause)
        #expect(track(playing: false).resolve(.toggle, from: session) == .play)
        #expect(track(playing: false).resolve(.pause, from: session) == .pause)
    }

    @Test func transportClampsToTheFileAndRejectsInvalidPositions() {
        #expect(track().resolve(.forward, from: session) == .seek(40))
        #expect(track().resolve(.backward, from: session) == .seek(10))
        #expect(track(41).resolve(.forward, from: session) == .seek(45))
        #expect(track(3).resolve(.backward, from: session) == .seek(0))
        #expect(track().resolve(.seek(-1), from: session) == .seek(0))
        #expect(track().resolve(.seek(9000), from: session) == .seek(45))
        #expect(track().resolve(.seek(.nan), from: session) == nil)
        #expect(track().resolve(.seek(.infinity), from: session) == nil)
        let invalid = ReportPlayback(sessionID: session, duration: -.infinity, elapsed: .nan, rate: .nan, playing: true)
        #expect(invalid.elapsed == 0 && invalid.duration == 0 && invalid.rate == 1)
    }

    @Test func newSessionRejectsEveryOldHandler() {
        let old = UUID()
        let commands: [ReportPlayback.Command] = [.play, .pause, .toggle, .stop, .forward, .backward, .seek(12)]
        for command in commands {
            #expect(track().resolve(command, from: old) == nil)
        }
    }
}
