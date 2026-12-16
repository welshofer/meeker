import Foundation
import MeekerCore
import Testing
@testable import MeekerArchive

struct ArchiveTests {
    private func fixture(_ data: Data) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        try data.write(to: url)
        return url
    }

    @Test func correctedTextAndLinksAreReadOnly() throws {
        var session = MeekerSession(id: "s", title: "Review", rawText: "superseded",
                                    correctedText: "Café notes", actionItemIds: ["a", "a", "b"])
        session.composerDraft = "unsent"
        session.captureAnswers = ["cached": "hidden"]
        let tasks = [
            ActionItem(id: "a", sessionId: "s", kind: .task, title: "Send notes"),
            ActionItem(id: "b", sessionId: "elsewhere", kind: .task, title: "Set deadline"),
            ActionItem(id: "a", sessionId: "s", kind: .task, title: "Removed", status: .dismissed),
            ActionItem(id: "c", kind: .task, title: "Unrelated")
        ]
        let bytes = try MeekerBackupCodec.encode(sessions: [session], actionItems: tasks, preferences: .init())
        let url = try fixture(bytes)
        defer { try? FileManager.default.removeItem(at: url) }
        let before = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let archive = try Archive(url: url)
        #expect(archive.entries.count == 2)
        #expect(archive.matching("cafe").first?.transcript == "Café notes")
        #expect(archive.matching("deadline").first?.actions.map(\.title) == ["Send notes", "Set deadline"])
        #expect(archive.matching("Unrelated").first?.title == "Other actions")
        for term in ["unsent", "superseded", "hidden", "Removed"] {
            #expect(archive.matching(term).isEmpty)
        }
        #expect(try Data(contentsOf: url) == bytes)
        #expect(try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate == before)
    }

    @MainActor @Test func failedOpenPreservesSelectionAndNewFileClearsSearch() async throws {
        let first = try fixture(MeekerBackupCodec.encode(
            sessions: [MeekerSession(rawText: "Spring")], actionItems: [], preferences: .init()))
        let other = try fixture(MeekerBackupCodec.encode(sessions: [], actionItems: [], preferences: .init()))
        let invalid = try fixture(Data("not JSON".utf8))
        defer { for url in [first, other, invalid] { try? FileManager.default.removeItem(at: url) } }
        let reader = ArchiveReader()
        await reader.open(first)
        reader.search = "Spring"
        await reader.open(invalid)
        #expect(reader.error != nil)
        #expect(reader.selection == 0)
        #expect(reader.search == "Spring")
        #expect(reader.archive?.entries.first?.transcript == "Spring")
        await reader.open(other)
        #expect(reader.error == nil && reader.archive?.entries.isEmpty == true)
        #expect(reader.selection == nil && reader.search.isEmpty)
        reader.close()
        #expect(reader.archive == nil)
    }

    @Test func rejectsUnrelatedDocumentsAndRemoteURLs() throws {
        for doc in [MeekerBackupDocument(schemaVersion: 99, sessions: [], actionItems: [], preferences: .init()),
                    MeekerBackupDocument(app: "Other", sessions: [], actionItems: [], preferences: .init())] {
            let url = try fixture(JSONEncoder().encode(doc))
            defer { try? FileManager.default.removeItem(at: url) }
            #expect(throws: MeekerBackupError.self) { try Archive(url: url) }
        }
        let remote = try #require(URL(string: "https://example.org/example.json"))
        #expect(throws: CocoaError.self) { try Archive(url: remote) }
    }
}
