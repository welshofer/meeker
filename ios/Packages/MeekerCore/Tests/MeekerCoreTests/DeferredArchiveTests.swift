import Foundation
import Synchronization
import Testing
@testable import MeekerCore

struct DeferredArchiveTests {
    @Test func prepareTenSharesAndRequestOneSnapshot() throws {
        let calls = Mutex(0)
        let now = Date()
        var sessions = (0..<200).map { MeekerSession(id: String($0), title: "Entry \($0)", rawText: "Plant an oak tree.") }
        var actions = [ActionItem(sessionId: "199", kind: .task, title: "Water the oak", status: .created)]
        let shares = (0..<10).map { _ in
            ArchiveMarkdownExport(sessions: sessions, actionItems: actions, exportedAt: now) { rows, items, date in
                calls.withLock { $0 += 1 }
                return MemoryTopicExtractor.formatFullArchiveMarkdown(sessions: rows, actionItems: items, exportedAt: date)
            }
        }
        #expect(calls.withLock { $0 } == 0)
        let expected = MemoryTopicExtractor.formatFullArchiveMarkdown(sessions: sessions, actionItems: actions, exportedAt: now)
        let original = ArchiveMarkdownExport(sessions: sessions, actionItems: actions, exportedAt: now)
        sessions.removeAll()
        actions.removeAll()
        let payload = try #require(shares.last).markdown()
        #expect(calls.withLock { $0 } == 1)
        #expect(payload.utf8.elementsEqual(expected.utf8))
        #expect(original.markdown() == expected)
        #expect(payload.contains("Water the oak"))
    }
}
