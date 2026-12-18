import Foundation
import Testing
@testable import MeekerCore

struct RecallPrivacyTests {
    @Test func cachedReplyDoesNotBecomeNotesOrTopics() throws {
        let stamp = "2026-10-01T15:00:00Z"
        let now = try #require(DateFormatting.parseISO(stamp))
        let reply = "ConfidentialOrchid"
        var legacy = MeekerSession(id: "old", title: "Garden", rawText: "Where are my seeds?",
                                   liveSummary: reply, createdAt: stamp, updatedAt: stamp)
        legacy.captureAnswers = [legacy.rawText: reply]
        var note = MeekerSession(id: "new", title: "Seeds", rawText: "Start planting",
                                 liveSummary: "Plant by the fence", createdAt: stamp, updatedAt: stamp)
        note.captureAnswers = legacy.captureAnswers
        let data = try JSONEncoder().encode([legacy, note])
        let restored = try JSONDecoder().decode([MeekerSession].self, from: data)
        #expect(restored.first?.shareableSummary == "")
        #expect(restored.last?.shareableSummary == note.liveSummary)
        let archive = MemoryTopicExtractor.formatFullArchiveMarkdown(sessions: restored, actionItems: [])
        let digest = WeeklyDigestBuilder.build(sessions: restored, actionItems: [], referenceDate: now)
        for output in [archive, digest.markdownBody] {
            #expect(!output.localizedCaseInsensitiveContains(reply))
            #expect(output.contains(legacy.rawText))
            #expect(output.contains(note.liveSummary))
        }
        let topics = MemoryTopicExtractor.extractTopTopics(from: restored, limit: 100)
        #expect(!topics.contains { $0.id == reply.lowercased() })
        #expect(restored.first?.captureAnswers?[legacy.rawText] == reply)
        #expect(restored.first?.liveSummary == reply)
    }
}
