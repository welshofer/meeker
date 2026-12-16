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
