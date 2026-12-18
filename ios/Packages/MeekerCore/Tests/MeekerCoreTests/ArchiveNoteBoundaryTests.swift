import Testing
@testable import MeekerCore

struct ArchiveNoteBoundaryTests {
    @Test func mirroredReplyIsNotAnArchiveNote() {
        let reply = "Orchid shipment"
        var cached = MeekerSession(id: "cached", title: "Garden", rawText: "Did we order anything?", liveSummary: reply)
        cached.captureAnswers = [cached.rawText: reply]
        var note = MeekerSession(id: "note", title: "Garden", rawText: "Other text",
                                 correctedText: "Later pickup", liveSummary: "Orchid in the greenhouse")
        note.captureAnswers = cached.captureAnswers
        let sessions = [cached, note]
        func results(_ text: String) -> [String] {
            ActionSyncMerger.filterSessions(sessions, query: text).map(\.id)
        }

        #expect(results("shipment").isEmpty)
        #expect(results("garden ORCHID") == ["note"])
        #expect(results("pickup") == ["note"])
        #expect(results("order") == ["cached"])
        #expect(results("") == ["cached", "note"])
        #expect(cached.captureAnswers?[cached.rawText] == reply)
        #expect(cached.liveSummary == reply)
    }
}
