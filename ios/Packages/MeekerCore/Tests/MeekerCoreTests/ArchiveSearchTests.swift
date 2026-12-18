import Foundation
import Testing
@testable import MeekerCore

struct ArchiveSearchTests {
    @Test func archiveSearchMatchesAcrossFieldsWithoutRewritingTheText() {
        let first = MeekerSession(id: "one", title: "Résumé", rawText: "Old spelling",
                                  correctedText: "Café near the park")
        let second = MeekerSession(id: "two", title: "Re\u{301}sume\u{301}", rawText: "Cafe\u{301} visit")
        let unrelated = MeekerSession(id: "none", title: "Résumé", rawText: "No stop here")
        let sessions = [second, unrelated, first]
        let hits = ActionSyncMerger.filterSessions(sessions, query: " CAFE   resume ")
        #expect(hits == [second, first])
        #expect(ActionSyncMerger.filterSessions(sessions, query: "café résumé") == [second, first])
        #expect(ActionSyncMerger.filterSessions(sessions, query: "CAFE resume river").isEmpty)
        #expect(ActionSyncMerger.filterSessions(sessions, query: "old spelling").isEmpty)
        #expect(ActionSyncMerger.filterSessions(sessions, query: "\t ") == sessions)
    }

    @Test func matchAndHighlightKeepOriginalAccents() throws {
        let options = ActionSyncMerger.archiveSearchOptions
        for phrase in ["Café", "Cafe\u{301}"] {
            let text = "Stop at " + phrase + " before the meeting"
            let hit = try #require(text.range(of: "CAFE", options: options))
            #expect(Array(text[hit].utf8) == Array(phrase.utf8))
            let excerpt = AttributedString(text)
            let mark = try #require(excerpt.range(of: "CAFE", options: options))
            #expect(String(excerpt[mark].characters) == phrase)
        }
    }
}
