import Darwin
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
        await reader.open(first).value
        reader.search = "Spring"
        await reader.open(invalid).value
        #expect(reader.error != nil)
        #expect(reader.selection == 0)
        #expect(reader.search == "Spring")
        #expect(reader.archive?.entries.first?.transcript == "Spring")
        await reader.open(other).value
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

    @Test func refusesDirectoriesPipesSymbolicLinksAndHugeFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let valid = root.appendingPathComponent("valid.json")
        let bytes = try MeekerBackupCodec.encode(sessions: [], actionItems: [], preferences: .init())
        try bytes.write(to: valid)
        let alias = root.appendingPathComponent("link.json")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: valid)
        let directory = root.appendingPathComponent("directory.json")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let pipe = root.appendingPathComponent("pipe.json")
        try #require(mkfifo(pipe.path, 0o600) == 0)
        let remote = try #require(URL(string: "file://other.invalid/test.json"))
        for item in [alias, directory, pipe, remote] {
            #expect(throws: CocoaError.self) { try ArchiveFile.read(item) }
        }
        #expect(try ArchiveFile.read(valid) == bytes)
        let file = try FileHandle(forWritingTo: valid)
        try file.truncate(atOffset: UInt64(ArchiveFile.maximumBytes + 1))
        try file.close()
        #expect(throws: ArchiveFile.Issue.tooLarge) { try ArchiveFile.read(valid) }
    }

    @Test func repeatedIDsCannotExpandWithoutLimit() throws {
        let session = MeekerSession(id: "repeated", rawText: "hello")
        let action = ActionItem(id: "duplicate", sessionId: "repeated", kind: .task, title: "One")
        let bytes = try MeekerBackupCodec.encode(
            sessions: Array(repeating: session, count: 500),
            actionItems: Array(repeating: action, count: 301), preferences: .init())
        let url = try fixture(bytes)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: ArchiveFile.Issue.tooManyLinks) { try Archive(url: url) }
    }

    @MainActor @Test func closeAndReplacementInvalidatePendingResults() async throws {
        let first = try fixture(MeekerBackupCodec.encode(
            sessions: [MeekerSession(rawText: "A")], actionItems: [], preferences: .init()))
        let second = try fixture(MeekerBackupCodec.encode(
            sessions: [MeekerSession(rawText: "B")], actionItems: [], preferences: .init()))
        defer { for url in [first, second] { try? FileManager.default.removeItem(at: url) } }
        let reader = ArchiveReader()
        let stale = reader.open(first)
        reader.close()
        await stale.value
        #expect(reader.archive == nil && reader.error == nil && !reader.loading)
        let previous = reader.open(first)
        await reader.open(second).value
        await previous.value
        #expect(reader.archive?.entries.first?.transcript == "B")
        reader.search = "B"
        let cancelled = reader.open(first)
        cancelled.cancel()
        await cancelled.value
        #expect(reader.archive?.entries.first?.transcript == "B")
        #expect(reader.search == "B" && !reader.loading && reader.error == nil)
    }

    @Test func limitsAmplifiedTitlesEvenWithFewLinks() throws {
        let action = ActionItem(id: "a", sessionId: "s", kind: .task, title: String(repeating: "x", count: 65_536))
        let bytes = try MeekerBackupCodec.encode(
            sessions: Array(repeating: MeekerSession(id: "s", rawText: "A"), count: 513),
            actionItems: [action], preferences: .init())
        let url = try fixture(bytes)
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: ArchiveFile.Issue.tooManyLinks) { try Archive(url: url) }
    }

    @Test func skipsUnsentAndUndoneButKeepsDistinctLegacyRows() throws {
        var draft = MeekerSession(id: "draft", title: "Unsent message", rawText: "")
        draft.composerDraft = "Private"
        let bytes = try MeekerBackupCodec.encode(
            sessions: [draft, MeekerSession(id: "s", rawText: "Spring"), MeekerSession(id: "s", rawText: "Fall")],
            actionItems: [ActionItem(id: "u", sessionId: "draft", kind: .task, title: "Undo", status: .undone)],
            preferences: .init())
        let url = try fixture(bytes)
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = try Archive(url: url)
        #expect(Set(archive.entries.map(\.id)) == [1, 2])
        #expect(archive.matching("  \n ").count == 2)
        #expect(archive.matching("Private").isEmpty)
        #expect(archive.matching("Undo").isEmpty)
    }

    @MainActor @Test func searchShowsOnlyCurrentDisplayFieldsAndKeepsRelevantSelection() async throws {
        var note = MeekerSession(id: "n", title: "Notebook", rawText: "superseded",
                                 correctedText: "A café\nby the sea", updatedAt: "2026-12-16T09:00:00Z")
        note.composerDraft = "Unsent"
        note.captureAnswers = ["q": "Hidden"]
        let titled = MeekerSession(id: "t", title: "Café", rawText: "Lunch", updatedAt: "2026-12-17T09:00:00Z")
        let task = ActionItem(id: "a", sessionId: "n", kind: .task, title: "Send the brochure")
        let hidden = ActionItem(id: "b", sessionId: "n", kind: .task, title: "Retired", status: .undone)
        let bytes = try MeekerBackupCodec.encode(sessions: [note, titled], actionItems: [task, hidden], preferences: .init())
        let url = try fixture(bytes)
        defer { try? FileManager.default.removeItem(at: url) }
        let reader = ArchiveReader()
        await reader.open(url).value
        defer { reader.close() }
        #expect(reader.results.map(\.id) == [1, 0])
        reader.selection = 0
        reader.search = "  CAFE\n"
        await reader.searchTask?.value
        #expect(reader.results.map(\.id) == [1, 0])
        #expect(reader.selection == 0)
        let first = try #require(reader.results.first)
        let second = try #require(reader.results.last)
        #expect(reader.match(for: first)?.source == .title)
        let hint = try #require(reader.match(for: second))
        #expect(hint.source == .note)
        #expect(hint.excerpt.match == "café")
        #expect(hint.excerpt.suffix == " by the sea")
        reader.search = "brochure"
        await reader.searchTask?.value
        #expect(reader.results.map(\.id) == [0])
        #expect(reader.match(for: second)?.source == .action)
        #expect(reader.match(for: first) == nil)
        for word in ["Unsent", "Hidden", "superseded", "Retired"] {
            reader.search = word
            await reader.searchTask?.value
            #expect(reader.results.isEmpty && reader.selection == nil)
        }
        reader.search = "\n   "
        #expect(!reader.hasQuery && reader.searchTask == nil)
        #expect(reader.results.count == 2 && reader.selection == 1)
        #expect(try Data(contentsOf: url) == bytes)
    }

    @MainActor @Test func rapidQueriesClearingReplacementAndCloseDiscardOldResults() async throws {
        let first = try fixture(MeekerBackupCodec.encode(
            sessions: [MeekerSession(rawText: "Harbor"), MeekerSession(rawText: "Orchard")],
            actionItems: [], preferences: .init()))
        let second = try fixture(MeekerBackupCodec.encode(
            sessions: [MeekerSession(rawText: "Canyon")], actionItems: [], preferences: .init()))
        defer { for url in [first, second] { try? FileManager.default.removeItem(at: url) } }
        let reader = ArchiveReader()
        await reader.open(first).value
        reader.search = "Harbor"
        let stale = reader.searchTask
        for query in ["orch", "no match", "har", "Orchard"] { reader.search = query }
        await reader.searchTask?.value
        await stale?.value
        #expect(reader.results.map(\.transcript) == ["Orchard"])
        #expect(reader.selection == 1)
        reader.search = "No"
        let cleared = reader.searchTask
        reader.search = ""
        await cleared?.value
        #expect(reader.results.count == 2 && reader.selection == 1)
        reader.search = "Harbor"
        let previous = reader.searchTask
        await reader.open(second).value
        await previous?.value
        #expect(reader.results.map(\.transcript) == ["Canyon"])
        #expect(reader.search.isEmpty && reader.searchTask == nil)
        reader.search = "Canyon"
        let last = reader.searchTask
        reader.close()
        await last?.value
        #expect(reader.results.isEmpty && reader.archive == nil && reader.selection == nil)
    }

    @Test func boundedExcerptPreservesGraphemesAndMarksBothEdges() throws {
        let word = String(repeating: "🌱", count: 60)
        let hit = try #require(ArchiveMatch(word, in: String(repeating: "Å", count: 72) + word + " trailing", source: .note))
        let part = hit.excerpt
        #expect(part.prefix.first == "…" && part.prefix.count == 25)
        #expect(part.match == String(repeating: "🌱", count: 44))
        #expect(part.suffix == "…")
    }
}
