import Testing
@testable import MeekerCore

struct MemoryInstantTests {
    private func record(_ id: String, updated: String, edit: String? = nil, text: String = "Garden tools") -> MeekerSession {
        var session = MeekerSession(id: id, rawText: text, updatedAt: updated)
        session.memoryEditedAt = edit
        return session
    }

    @Test func newestInstantWinsInEitherInputOrder() throws {
        let earlier = "2026-12-18T11:00:00+05:00"
        let later = "2026-12-18T08:00:00Z"
        for (old, new) in [
            (record("a", updated: earlier), record("b", updated: later)),
            (record("a", updated: later, edit: earlier), record("b", updated: earlier, edit: later)),
            (record("a", updated: later), record("b", updated: "2026-12-18T08:00:00.250Z")),
            (record("a", updated: earlier, edit: "2026-12-18T10:00:00+02:00"),
             record("b", updated: later, edit: later))
        ] {
            for records in [[old, new], [new, old]] {
                let top = try #require(MemorySearch.matches(query: "garden", sessions: records, limit: 1).first)
                #expect(top.sessionId == new.id)
                #expect(top.timestamp == new.updatedAt)
                #expect(top.editedAt == new.memoryEditedAt)
            }
        }
    }

    @Test func relevanceAndCorrectionsStillComeFirst() {
        let old = "2020-01-01"
        let recent = "2026-12-01"
        let records = [
            record("c", updated: "unknown"), record("b", updated: recent),
            record("a", updated: recent), record("edited", updated: old, edit: old),
            record("specific", updated: old, text: "Garden spade")
        ]
        let hits = MemorySearch.matches(query: "garden spade", sessions: records)
        #expect(hits.map(\.sessionId) == ["specific", "edited", "a", "b", "c"])
    }
}
