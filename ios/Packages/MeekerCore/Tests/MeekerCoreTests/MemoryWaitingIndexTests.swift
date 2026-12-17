import Foundation
import Testing
@testable import MeekerCore

struct MemoryWaitingIndexTests {
    @Test func matchesTheArchivePredicateWithOnePass() {
        let sessions = (0..<250).map { i in
            MeekerSession(id: "s\(i)", rawText: "", actionItemIds: ["a\(i)", "a1", "a1", "missing"])
        }
        let actions = (0..<2_000).map { i in
            ActionItem(id: "a\(i)", sessionId: "s\(i % 250)", kind: .task, title: "Fixture",
                       status: i.isMultiple(of: 3) ? .completed : .pending,
                       updatedAt: "2026-01-01T00:00:00Z")
        }
        var scans = 0
        var indexed = 0
        let index = MemoryWaitingIndex(actions: actions.lazy.map { item in
            indexed += 1
            return item
        })
        for session in sessions {
            let links = Set(session.actionItemIds)
            let expected = actions.filter { item in
                scans += 1
                return (item.sessionId == session.id || links.contains(item.id)) &&
                    item.status == .pending && !item.isAnyBackgroundJobActive
            }.count
            #expect(index.count(for: session) == expected)
        }
        #expect(scans == 500_000)
        #expect(indexed == 2_000)
    }

    @Test func countsEachImportedRecordOnlyOnceEvenWhenIDsCollide() {
        let session = MeekerSession(id: "a", rawText: "", actionItemIds: ["x", "x", "absent"])
        let actions = ["a", "a", "b", "c", "b"].map {
            ActionItem(id: "x", sessionId: $0, kind: .task, title: "Imported")
        }
        let index = MemoryWaitingIndex(actions: actions)
        #expect(index.count(for: session) == 5)
        #expect(index.count(for: MeekerSession(id: "a", rawText: "")) == 2)
        #expect(index.count(for: MeekerSession(id: "b", rawText: "", actionItemIds: ["x"])) == 5)
        #expect(index.count(for: MeekerSession(id: "d", rawText: "")) == 0)
    }

    @Test func combinedTopicAndTextMatchTwoFiltersInArchiveOrder() {
        let archive = ["Orchids in spring", "SPRING", "Orchids", "Spring orchids in bloom"]
            .enumerated().map { MeekerSession(id: String($0.offset), rawText: $0.element) }
        for topic in ["", "ORCHIDS", "absent"] {
            for search in ["", "  spring\n", "spr IN", "IN bloom"] {
                let first = ActionSyncMerger.filterSessions(archive, query: topic)
                let expected = ActionSyncMerger.filterSessions(first, query: search)
                let actual = ActionSyncMerger.filterSessions(archive, query: "\(topic) \(search)")
                #expect(actual.map(\.id) == expected.map(\.id))
            }
        }
    }

    @Test func handlesJobCompletionDismissalAndRepeatedLinks() {
        let session = MeekerSession(id: "s", rawText: "", actionItemIds: ["job", "job"])
        var job = ActionItem(id: "job", sessionId: "other", kind: .searchQuery,
                             title: "Job", whitePaperStatus: .researching)
        #expect(MemoryWaitingIndex(actions: [job]).count(for: session) == 0)
        job.whitePaperStatus = .completed
        #expect(MemoryWaitingIndex(actions: [job]).count(for: session) == 1)
        job.status = .dismissed
        #expect(MemoryWaitingIndex(actions: [job]).count(for: session) == 0)
    }
}
