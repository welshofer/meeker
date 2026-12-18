import Foundation
import Testing
@testable import MeekerCore

struct ArchiveExportTests {
    @Test func indexMatchesTheOriginalFilterInOnePass() {
        let actions = (0..<2_000).map { i in
            ActionItem(id: "a\(i)", sessionId: "s\(i % 250)", kind: .task, title: "Task \(i)")
        }
        var indexed = 0
        let index = MemoryTopicExtractor.ArchiveActionIndex(actions: actions.lazy.map { action in
            indexed += 1
            return action
        })
        var visits = 0
        for i in 0..<250 {
            let links = i.isMultiple(of: 2) ? ["a\(i)", "a1", "a1", "missing"] : []
            let session = MeekerSession(id: "s\(i)", rawText: "", actionItemIds: links)
            let expected = actions.indices.filter { offset in
                visits += 1
                let item = actions[offset]
                return item.sessionId == session.id || links.contains(item.id)
            }
            #expect(index.offsets(for: session) == expected)
        }
        #expect(visits == 500_000)
        #expect(indexed == 2_000)
    }

    @Test func exportKeepsDistinctLegacyRowsInOrderWithoutRepeatingDualLinks() {
        let session = MeekerSession(id: "s", title: "Workshop", rawText: "Superseded",
                                    correctedText: "Revised", actionItemIds: ["x", "x", "missing"])
        let items = [
            ActionItem(id: "x", sessionId: "other", kind: .task, title: "First"),
            ActionItem(id: "y", sessionId: "s", kind: .task, title: "Second"),
            ActionItem(id: "x", sessionId: "s", kind: .task, title: "Third"),
            ActionItem(id: "x", sessionId: "other", kind: .task, title: "Hidden", status: .dismissed),
            ActionItem(id: "z", sessionId: "s", kind: .task, title: "Removed", status: .undone),
            ActionItem(id: "y", sessionId: "other", kind: .task, title: "Unrelated"),
        ]
        let markdown = MemoryTopicExtractor.formatFullArchiveMarkdown(sessions: [session], actionItems: items)
        let rows = markdown.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("- [") }.map(String.init)
        #expect(rows == ["- [ ] First", "- [ ] Second", "- [ ] Third"])
        #expect(markdown.contains("## Full Transcript\nRevised"))
        #expect(!markdown.contains("Superseded"))
    }

    @Test func archiveWordTotalMatchesTheExportedTranscripts() {
        let revised = MeekerSession(id: "edited", rawText: "Superseded", correctedText: "Three revised words",
                                    wordCount: 42)
        let original = MeekerSession(id: "raw", rawText: "Two\nwords", correctedText: "")
        let actions = [ActionItemStatus.created, .pending, .completed, .dismissed, .undone].map {
            ActionItem(kind: .task, title: $0.rawValue, status: $0)
        }
        let markdown = MemoryTopicExtractor.formatFullArchiveMarkdown(sessions: [revised, original], actionItems: actions)
        #expect(markdown.contains("2 sessions · 5 words · 2 open actions"))
        #expect(markdown.contains("3 words (~"))
        #expect(markdown.contains("2 words (~"))
        #expect(markdown.contains("Three revised words"))
        #expect(!markdown.contains("Superseded"))
    }
}
