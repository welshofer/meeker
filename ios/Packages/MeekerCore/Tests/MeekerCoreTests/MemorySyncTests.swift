import Foundation
import Testing
@testable import MeekerCore

struct MemorySyncTests {
    @Test func correctionWinsOverLocalCheckpointAndClearsStaleAnswer() throws {
        var local = MeekerSession(id: "conversation", rawText: "My friend is Sam.", updatedAt: "2026-04-01")
        local.composerDraft = "still typing"
        local.captureAnswers = ["Who is my friend?": "Sam"]
        var remote = MeekerSession(id: local.id, rawText: "My friend is Sam.",
                                   correctedText: "My friend is Sasha.", updatedAt: "2026-03-01")
        remote.memoryEditedAt = remote.updatedAt
        let merged = ActionSyncMerger.mergeSessions(local: [local], remote: [remote])
        let updated = try #require(merged.first)
        #expect(updated.memoryTranscript == "My friend is Sasha.")
        #expect(updated.composerDraft == local.composerDraft)
        #expect(updated.captureAnswers == nil)
        #expect(ActionSyncMerger.filterSessions(merged, query: "Sam").isEmpty)
        #expect(ActionSyncMerger.filterSessions(merged, query: "Sasha").count == 1)
    }

    @Test func pendingCaptureSurvivesRestartAndRefresh() throws {
        var pending = MeekerSession(id: "conversation", rawText: "New words")
        pending.pendingMemorySync = true
        let data = try JSONEncoder().encode(pending)
        let restored = try JSONDecoder().decode(MeekerSession.self, from: data)
        let stale = MeekerSession(id: pending.id, rawText: "Missing newer words", updatedAt: "2099-01-01")
        for remote in [[], [stale]] {
            let merged = ActionSyncMerger.mergeSessions(local: [restored], remote: remote, authoritativeRemote: true)
            #expect(merged == [pending])
        }
    }

    @Test func legacyAnswerStillDecodesAndStableSourceWins() throws {
        let legacy = Data(#"{"text":"An excerpt","timestamp":"now","author":"You"}"#.utf8)
        var match = try JSONDecoder().decode(MemoryMatch.self, from: legacy)
        #expect(match.sessionId == nil)
        match.sessionId = "source"
        #expect(match.id == "source")
    }
}
