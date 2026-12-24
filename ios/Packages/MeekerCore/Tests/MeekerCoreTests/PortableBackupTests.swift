import Foundation
import Testing
@testable import MeekerCore

struct PortableBackupTests {
    @Test func portableCopiesOmitOnlyPrivateConversationState() throws {
        var saved = MeekerSession(id: "saved", rawText: "Garden plan", correctedText: "Garden planning",
                                  liveSummary: "Seeds", actionItemIds: ["plant"])
        saved.composerDraft = "Garden plan draft-only"
        saved.captureAnswers = ["What is on my calendar?": "event-only"]
        var unsent = MeekerSession(id: "draft", rawText: "")
        unsent.composerDraft = "second-draft"
        let sessions = [saved, unsent]
        let actions = [ActionItem(id: "plant", kind: .task, title: "Plant seeds")]
        let preferences = UserPreferences(enableHaptics: false)
        let data = try MeekerBackupCodec.encode(sessions: sessions, actionItems: actions, preferences: preferences)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try MeekerBackupCodec.writeTemporaryBackupFile(
            sessions: sessions, actionItems: actions, preferences: preferences, directory: directory
        )

        for copy in [data, try Data(contentsOf: file)] {
            let json = String(decoding: copy, as: UTF8.self)
            for marker in ["composerDraft", "captureAnswers", "draft-only", "event-only", "second-draft"] {
                #expect(!json.contains(marker))
            }
            let decoded = try MeekerBackupCodec.decode(copy)
            #expect(decoded.sessions.count == 2)
            #expect(decoded.sessions.first?.memoryTranscript == "Garden planning")
            #expect(decoded.sessions.first?.rawText == "Garden plan")
            #expect(decoded.sessions.first?.liveSummary == "Seeds")
            #expect(decoded.sessions.first?.actionItemIds == ["plant"])
            #expect(decoded.actionItems == actions)
            #expect(decoded.preferences == preferences)
        }

        let persisted = try JSONEncoder().encode(sessions)
        let restored = try JSONDecoder().decode([MeekerSession].self, from: persisted)
        #expect(restored.first?.composerDraft == "Garden plan draft-only")
        #expect(restored.first?.captureAnswers == saved.captureAnswers)
        let legacy = MeekerBackupDocument(sessions: sessions, actionItems: actions, preferences: preferences)
        let oldData = try JSONEncoder().encode(legacy)
        let oldBackup = try MeekerBackupCodec.decode(oldData)
        #expect(oldBackup.sessions == sessions)
    }

    @Test func mirroredRecallAnswerIsRemovedFromSummary() throws {
        var session = MeekerSession(rawText: "What did I say?", liveSummary: "private-recall-result")
        session.captureAnswers = [session.rawText: session.liveSummary]
        let bytes = try MeekerBackupCodec.encode(sessions: [session], actionItems: [], preferences: UserPreferences())
        #expect(!String(decoding: bytes, as: UTF8.self).contains("private-recall-result"))
        let decoded = try MeekerBackupCodec.decode(bytes)
        #expect(decoded.sessions.first?.liveSummary == "")
        #expect(decoded.sessions.first?.rawText == session.rawText)
        #expect(session.liveSummary == "private-recall-result")
    }

    @Test func defaultTemporaryBackupsAreIsolatedAndExcludedFromBackup() throws {
        let fixedDate = Date(timeIntervalSince1970: 1_800_000_000)
        let first = try MeekerBackupCodec.writeTemporaryBackupFile(
            sessions: [MeekerSession(id: "s1", rawText: "First export")],
            actionItems: [],
            preferences: UserPreferences(),
            exportedAt: fixedDate
        )
        defer { try? FileManager.default.removeItem(at: first.deletingLastPathComponent()) }
        let second = try MeekerBackupCodec.writeTemporaryBackupFile(
            sessions: [MeekerSession(id: "s2", rawText: "Second export")],
            actionItems: [],
            preferences: UserPreferences(),
            exportedAt: fixedDate
        )
        defer { try? FileManager.default.removeItem(at: second.deletingLastPathComponent()) }

        #expect(first != second)
        #expect(first.lastPathComponent == second.lastPathComponent)
        #expect(first.path.hasPrefix(MeekerBackupCodec.backupsRootDirectory.path))
        #expect(try MeekerBackupCodec.decode(Data(contentsOf: first)).sessions.first?.id == "s1")
        #expect(try MeekerBackupCodec.decode(Data(contentsOf: second)).sessions.first?.id == "s2")
        let values = try first.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
    }
}
