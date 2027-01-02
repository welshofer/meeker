import Darwin
import Foundation
import MeekerCore
import SwiftUI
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
        let missing = root.appendingPathComponent("missing.json")
        #expect(throws: ArchiveFile.Issue.symlinkNotAllowed) { try ArchiveFile.read(alias) }
        do {
            _ = try ArchiveFile.read(missing)
            Issue.record("Expected missing file to throw fileReadNoSuchFile")
        } catch let error as CocoaError {
            #expect(error.code == .fileReadNoSuchFile)
        }
        for item in [directory, pipe, remote] {
            #expect(throws: CocoaError.self) { try ArchiveFile.read(item) }
        }
        if let permissionError = ArchiveFile.openError(for: EACCES) as? CocoaError {
            #expect(permissionError.code == .fileReadNoPermission)
        } else {
            Issue.record("Expected EACCES to map to CocoaError(.fileReadNoPermission)")
        }
        if let permError = ArchiveFile.openError(for: EPERM) as? CocoaError {
            #expect(permError.code == .fileReadNoPermission)
        } else {
            Issue.record("Expected EPERM to map to CocoaError(.fileReadNoPermission)")
        }
        if let missingError = ArchiveFile.openError(for: ENOENT) as? CocoaError {
            #expect(missingError.code == .fileReadNoSuchFile)
        } else {
            Issue.record("Expected ENOENT to map to CocoaError(.fileReadNoSuchFile)")
        }
        #expect((ArchiveFile.openError(for: ELOOP) as? ArchiveFile.Issue) == .symlinkNotAllowed)
        if let posix = ArchiveFile.openError(for: EIO) as? POSIXError {
            #expect(posix.code == .EIO)
        } else {
            Issue.record("Expected other errno to map to POSIXError")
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

    @MainActor @Test func multiWordSearchSurfacesSummaryActionMetadataAndCaptureDateFallback() async throws {
        let passportSession = MeekerSession(
            id: "trip",
            title: "Travel prep",
            rawText: "Superseded raw text",
            correctedText: "Remind me to renew my passport by tomorrow morning.",
            liveSummary: "Passport renewal checklist before departure.",
            actionItemIds: ["rem_1", "evt_1", "res_1", "res_2", "hidden_1"],
            createdAt: "2026-08-14T15:30:00Z",
            updatedAt: "not-a-valid-date"
        )
        let ideasOnly = MeekerSession(
            id: "ideas",
            title: "Coffee notes",
            rawText: "Try light roast beans from Tokyo.",
            liveSummary: "",
            ideasSummary: "Explore Tokyo pour-over roasters",
            createdAt: "2026-08-10T10:00:00Z",
            updatedAt: "2026-08-10T10:00:00Z"
        )
        let duplicateSummary = MeekerSession(
            id: "dup",
            title: "Quick thought",
            rawText: "Pick up oat milk",
            liveSummary: "Pick up oat milk",
            updatedAt: "2026-08-09T10:00:00Z"
        )
        let items = [
            ActionItem(
                id: "rem_1",
                sessionId: "trip",
                kind: .task,
                title: "Renew passport",
                notes: "Bring two biometric photos",
                status: .pending,
                dueDate: "2026-08-15",
                tags: ["#Travel", "urgent", "travel"]
            ),
            ActionItem(
                id: "evt_1",
                sessionId: "trip",
                kind: .calendarEvent,
                title: "Embassy appointment",
                status: .scheduled,
                start: "2026-08-15",
                allDay: true
            ),
            ActionItem(
                id: "res_1",
                sessionId: "trip",
                kind: .searchQuery,
                title: "Embassy processing times",
                status: .completed,
                condensedAnswer: "Short answer",
                detailedAnswer: "Expedited processing takes 2-3 business days with proof of travel."
            ),
            ActionItem(
                id: "res_2",
                sessionId: "trip",
                kind: .searchQuery,
                title: "Passport photo specs",
                status: .completed,
                condensedAnswer: "2x2 inches on plain white background."
            ),
            ActionItem(
                id: "hidden_1",
                sessionId: "trip",
                kind: .searchQuery,
                title: "Dismissed research",
                notes: "Secret dismissed note",
                status: .dismissed,
                detailedAnswer: "Secret dismissed answer"
            )
        ]

        let bytes = try MeekerBackupCodec.encode(
            sessions: [passportSession, ideasOnly, duplicateSummary],
            actionItems: items,
            preferences: .init()
        )
        let url = try fixture(bytes)
        defer { try? FileManager.default.removeItem(at: url) }

        let archive = try Archive(url: url)
        let trip = try #require(archive.entries.first { $0.title == "Travel prep" })
        #expect(trip.date == DateFormatting.parseISO("2026-08-14T15:30:00Z"))
        #expect(trip.summary == "Passport renewal checklist before departure.")
        #expect(trip.actions.count == 4)

        let reminder = try #require(trip.actions.first { $0.title == "Renew passport" })
        #expect(reminder.notes == "Bring two biometric photos")
        #expect(reminder.scheduleLabel == "Due 2026-08-15")
        #expect(reminder.tags == ["Travel", "urgent"])

        let event = try #require(trip.actions.first { $0.title == "Embassy appointment" })
        #expect(event.scheduleLabel == "2026-08-15 · All day")

        let detailedResearch = try #require(trip.actions.first { $0.title == "Embassy processing times" })
        #expect(detailedResearch.answer == "Expedited processing takes 2-3 business days with proof of travel.")

        let condensedResearch = try #require(trip.actions.first { $0.title == "Passport photo specs" })
        #expect(condensedResearch.answer == "2x2 inches on plain white background.")

        let ideasEntry = try #require(archive.entries.first { $0.title == "Coffee notes" })
        #expect(ideasEntry.summary == "Explore Tokyo pour-over roasters")

        let dupEntry = try #require(archive.entries.first { $0.title == "Quick thought" })
        #expect(dupEntry.summary.isEmpty)

        // Multi-word AND search across non-adjacent words and fields.
        #expect(archive.matching("passport tomorrow").map(\.title) == ["Travel prep"])
        #expect(archive.matching("passport biometric").map(\.title) == ["Travel prep"])
        #expect(archive.matching("checklist #travel").map(\.title) == ["Travel prep"])
        #expect(archive.matching("expedited 2026-08-15").map(\.title) == ["Travel prep"])
        #expect(archive.matching("roasters tokyo").map(\.title) == ["Coffee notes"])
        #expect(archive.matching("passport roasters").isEmpty)
        #expect(archive.matching("Superseded").isEmpty)
        #expect(archive.matching("Secret").isEmpty)

        let reader = ArchiveReader()
        await reader.open(url).value
        defer { reader.close() }

        reader.search = "passport tomorrow"
        await reader.searchTask?.value
        #expect(reader.results.map(\.title) == ["Travel prep"])
        let noteHit = try #require(reader.match(for: trip))
        #expect(noteHit.source == .note)
        #expect(noteHit.excerpt.match.lowercased() == "passport")

        reader.search = "checklist departure"
        await reader.searchTask?.value
        #expect(reader.results.map(\.title) == ["Travel prep"])
        #expect(reader.match(for: trip)?.source == .summary)

        reader.search = "biometric expedited"
        await reader.searchTask?.value
        #expect(reader.results.map(\.title) == ["Travel prep"])
        #expect(reader.match(for: trip)?.source == .action)
    }

    @Test func rawBackupStillExcludesCachedCaptureAnswersFromSummary() throws {
        var legacy = MeekerSession(
            id: "legacy",
            title: "Recall session",
            rawText: "Where did I put my keys?",
            liveSummary: "Cached recall reply",
            ideasSummary: "Cached recall reply"
        )
        legacy.composerDraft = "Unsent draft"
        legacy.captureAnswers = ["q": "Cached recall reply"]
        let doc = MeekerBackupDocument(sessions: [legacy], actionItems: [], preferences: .init())
        let url = try fixture(JSONEncoder().encode(doc))
        defer { try? FileManager.default.removeItem(at: url) }

        let archive = try Archive(url: url)
        let entry = try #require(archive.entries.first)
        #expect(entry.summary.isEmpty)
        #expect(archive.matching("Cached").isEmpty)
        #expect(archive.matching("Unsent").isEmpty)
    }

    @Test func transcriptHighlightingMatchesMultipleTermsAndMergesOverlaps() {
        let text = "Remind me to renew my Café passport by tomorrow for passport control."
        let ranges = Archive.highlightRanges(in: text, query: "cafe pass passport tomorrow")
        let fragments = ranges.map { String(text[$0]) }
        #expect(fragments == ["Café", "passport", "tomorrow", "passport"])
        #expect(Archive.highlightRanges(in: text, query: "   \n ").isEmpty)

        let attributed = TranscriptHighlighting.attributed(text, query: "cafe pass passport tomorrow", highlightColor: .yellow)
        let highlightedRuns = attributed.runs.compactMap { run -> String? in
            run.backgroundColor == .yellow ? String(attributed[run.range].characters) : nil
        }
        #expect(highlightedRuns == ["Café", "passport", "tomorrow", "passport"])
    }

    @MainActor @Test func recentBackupsTrackValidOpensDeduplicateCapAndClearCleanly() async throws {
        let suiteName = "recent-backups-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let valid1 = try fixture(MeekerBackupCodec.encode(
            sessions: [MeekerSession(rawText: "First")], actionItems: [], preferences: .init()))
        let valid2 = try fixture(MeekerBackupCodec.encode(
            sessions: [MeekerSession(rawText: "Second")], actionItems: [], preferences: .init()))
        let invalid = try fixture(Data("{broken".utf8))
        defer { for url in [valid1, valid2, invalid] { try? FileManager.default.removeItem(at: url) } }

        let reader = ArchiveReader(defaults: defaults)
        #expect(reader.recentBackups.isEmpty)
        await reader.open(valid1).value
        #expect(reader.currentURL?.resolvingSymlinksInPath() == valid1.resolvingSymlinksInPath())
        #expect(reader.recentBackups.map { $0.resolvingSymlinksInPath() } == [valid1.resolvingSymlinksInPath()])

        await reader.open(invalid).value
        #expect(reader.recentBackups.map { $0.resolvingSymlinksInPath() } == [valid1.resolvingSymlinksInPath()])

        await reader.open(valid2).value
        #expect(reader.recentBackups.map { $0.resolvingSymlinksInPath() } == [valid2.resolvingSymlinksInPath(), valid1.resolvingSymlinksInPath()])

        // Re-opening valid1 moves it to the top without duplicating.
        await reader.open(valid1).value
        #expect(reader.recentBackups.map { $0.resolvingSymlinksInPath() } == [valid1.resolvingSymlinksInPath(), valid2.resolvingSymlinksInPath()])

        // Store enforces maxItems cap and rejects non-JSON URLs.
        let store = RecentBackupsStore(defaults: defaults, isSandboxed: false)
        _ = store.record(URL(fileURLWithPath: "/tmp/ignored.txt"))
        for i in 1...12 {
            _ = store.record(URL(fileURLWithPath: "/tmp/backup-\(i).json"))
        }
        #expect(store.load().count == RecentBackupsStore.maxItems)
        #expect(store.load().first?.lastPathComponent == "backup-12.json")

        reader.clearRecentBackups()
        #expect(reader.recentBackups.isEmpty)
        reader.close()
        #expect(reader.currentURL == nil)
    }

    @Test func archiveEntitlementsEnableAppScopedBookmarksReadOnlyWithoutNetwork() throws {
        let testFile = URL(fileURLWithPath: #filePath)
        // .../macos/Tests/MeekerArchiveTests/ArchiveTests.swift -> .../macos/Archive.entitlements
        let entitlementsURL = testFile
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appendingPathComponent("Archive.entitlements")
        let data = try Data(contentsOf: entitlementsURL)
        let plist = try #require(
            PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
            "Failed to parse macos/Archive.entitlements"
        )
        #expect((plist["com.apple.security.app-sandbox"] as? Bool) == true)
        #expect((plist["com.apple.security.files.user-selected.read-only"] as? Bool) == true)
        #expect((plist["com.apple.security.files.bookmarks.app-scope"] as? Bool) == true)
        #expect(plist["com.apple.security.network.client"] == nil)
        #expect(plist["com.apple.security.files.user-selected.read-write"] == nil)
    }

    @Test func recentBackupsPersistSecurityScopedBookmarksAndPruneMissingOrNonJSONTargets() throws {
        let suiteName = "recent-bookmarks-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-bookmarks-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let keepURL = dir.appendingPathComponent("keep.json")
        let deleteLaterURL = dir.appendingPathComponent("ephemeral.json")
        let renameToTxtURL = dir.appendingPathComponent("renamed.json")
        let bytes = try MeekerBackupCodec.encode(
            sessions: [MeekerSession(rawText: "Bookmark round-trip")],
            actionItems: [],
            preferences: .init()
        )
        try bytes.write(to: keepURL)
        try bytes.write(to: deleteLaterURL)
        try bytes.write(to: renameToTxtURL)

        let store = RecentBackupsStore(defaults: defaults, isSandboxed: true)
        _ = store.record(keepURL)
        _ = store.record(deleteLaterURL)
        _ = store.record(renameToTxtURL)

        // All 3 real files must persist non-empty bookmark data (never raw-only paths in sandboxed mode).
        let persisted = store.storedEntries()
        #expect(persisted.count == 3)
        #expect(persisted.allSatisfy { ($0.bookmarkData?.isEmpty == false) })

        // Re-instantiating store simulates relaunch: resolves bookmark URLs readable by ArchiveFile.read.
        let relaunched = RecentBackupsStore(defaults: defaults, isSandboxed: true)
        let loadedBeforeMutation = relaunched.load()
        #expect(loadedBeforeMutation.count == 3)
        let resolvedKeep = try #require(loadedBeforeMutation.last)
        #expect(try ArchiveFile.read(resolvedKeep) == bytes)

        // Delete one target and rename another to .txt: load() must prune both cleanly and retain keep.json.
        try FileManager.default.removeItem(at: deleteLaterURL)
        let txtURL = dir.appendingPathComponent("renamed.txt")
        try FileManager.default.moveItem(at: renameToTxtURL, to: txtURL)

        let loadedAfterMutation = relaunched.load()
        #expect(loadedAfterMutation.count == 1)
        #expect(loadedAfterMutation[0].resolvingSymlinksInPath() == keepURL.resolvingSymlinksInPath())
        #expect(relaunched.storedEntries().count == 1)

        // Sandboxed mode must also prune un-bookmarked legacy raw path arrays.
        let legacySuite = "recent-legacy-\(UUID().uuidString)"
        let legacyDefaults = try #require(UserDefaults(suiteName: legacySuite))
        defer { legacyDefaults.removePersistentDomain(forName: legacySuite) }
        legacyDefaults.set([keepURL.path], forKey: RecentBackupsStore.legacyPathsKey)
        let sandboxedLegacy = RecentBackupsStore(defaults: legacyDefaults, isSandboxed: true)
        #expect(sandboxedLegacy.load().isEmpty)
        #expect(legacyDefaults.stringArray(forKey: RecentBackupsStore.legacyPathsKey) == nil)
    }

    @Test func markdownExportFormatsSummaryTranscriptAndActionChecklistWithoutLeakingDrafts() {
        let entry = Archive.Entry(
            id: 7,
            title: "Design Review",
            date: Date(timeIntervalSince1970: 1_760_000_000),
            summary: "Agreed on Catalyst toolbar layout.",
            transcript: "Let's ship the macOS proxy icon and Markdown export.",
            actions: [
                .init(id: 1, title: "Add representedURL", symbol: "checklist", status: "Completed", notes: "Verified on Sequoia", scheduleLabel: "Today", tags: ["macos", "catalyst"]),
                .init(id: 2, title: "Test AirDrop", symbol: "checklist", status: "Created")
            ]
        )
        let md = entry.markdownExport()
        #expect(md.contains("# Design Review"))
        #expect(md.contains("## Summary"))
        #expect(md.contains("Agreed on Catalyst toolbar layout."))
        #expect(md.contains("## Transcript"))
        #expect(md.contains("- [x] Add representedURL (Today · #macos #catalyst)"))
        #expect(md.contains("  Verified on Sequoia"))
        #expect(md.contains("- [ ] Test AirDrop"))
    }

    @MainActor @Test func noteStatisticsAndAdjacentNavigationWorkDeterministically() async throws {
        let s1 = MeekerSession(
            id: "s1",
            title: "Cupertino Visit",
            rawText: "Meet Tim Cook at Apple Park in Cupertino to review the Mac Catalyst architecture.",
            updatedAt: "2026-06-03T12:00:00Z"
        )
        let s2 = MeekerSession(
            id: "s2",
            title: "Morning Standup",
            rawText: "Ship TestFlight build for macOS and iOS today.",
            updatedAt: "2026-06-02T12:00:00Z"
        )
        let actions = [
            ActionItem(id: "a1", sessionId: "s1", kind: .task, title: "Verify entitlements", status: .completed, tags: ["macos", "security"]),
            ActionItem(id: "a2", sessionId: "s1", kind: .task, title: "Upload archive", status: .created, tags: ["TestFlight", "macos"])
        ]
        let file = try fixture(MeekerBackupCodec.encode(sessions: [s1, s2], actionItems: actions, preferences: .init()))
        defer { try? FileManager.default.removeItem(at: file) }

        let suiteName = "inspector-nav-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let reader = ArchiveReader(defaults: defaults)
        await reader.open(file).value
        let first = try #require(reader.selectedEntry)
        #expect(first.title == "Cupertino Visit")

        let stats = first.statistics()
        #expect(stats.wordCount >= 14)
        #expect(stats.estimatedReadingMinutes == 1)
        #expect(stats.completedActionCount == 1)
        #expect(stats.openActionCount == 1)
        #expect(stats.uniqueTags == ["macos", "security", "TestFlight"])
        #expect(stats.detectedLanguageName != nil)
        #expect(!stats.detectedEntities.isEmpty)

        // Stepping back at index 0 clamps safely to index 0.
        #expect(reader.selectAdjacentEntry(offset: -1) == first.id)
        // Stepping forward moves to second entry, then clamps at the end.
        let nextID = reader.selectAdjacentEntry(offset: 1)
        #expect(nextID != first.id)
        #expect(reader.selectedEntry?.title == "Morning Standup")
        #expect(reader.selectAdjacentEntry(offset: 1) == nextID)
        #expect(reader.selectAdjacentEntry(offset: -1) == first.id)
    }

    @Test func statisticsCacheReusesResultsInvalidatesOnEditAndEnforcesLRUCap() {
        let cache = Archive.Entry.StatisticsCache(maxEntries: 2)
        let entry1 = Archive.Entry(id: 1, title: "Alpha", date: nil, transcript: "One two three", actions: [])
        let entry2 = Archive.Entry(id: 2, title: "Beta", date: nil, transcript: "Four five", actions: [])
        let entry3 = Archive.Entry(id: 3, title: "Gamma", date: nil, transcript: "Six", actions: [])
        let entry1Edited = Archive.Entry(id: 1, title: "Alpha", date: nil, transcript: "One two three four", actions: [])

        var computeCount = 0
        func compute(_ e: Archive.Entry) -> Archive.Entry.Statistics {
            computeCount += 1
            return e.statistics()
        }

        let s1a = cache.statistics(for: entry1, compute: compute)
        let s1b = cache.statistics(for: entry1, compute: compute)
        #expect(s1a == s1b)
        #expect(computeCount == 1)

        // Content edit invalidates cache and recomputes accurately.
        let s1Edited = cache.statistics(for: entry1Edited, compute: compute)
        #expect(s1Edited.wordCount == s1a.wordCount + 1)
        #expect(computeCount == 2)

        // LRU cap of 2 evicts least-recently-used entry when a 3rd distinct entry is inserted.
        _ = cache.statistics(for: entry2, compute: compute)
        #expect(cache.cachedStatistics(for: entry1) == nil)
        #expect(cache.cachedStatistics(for: entry1Edited) != nil)
        #expect(cache.cachedStatistics(for: entry2) != nil)

        // Touch entry1Edited so entry2 becomes LRU, then insert entry3 -> entry2 evicted.
        _ = cache.cachedStatistics(for: entry1Edited)
        _ = cache.statistics(for: entry3, compute: compute)
        #expect(cache.cachedStatistics(for: entry2) == nil)
        #expect(cache.cachedStatistics(for: entry1Edited) != nil)
        #expect(cache.cachedStatistics(for: entry3) != nil)
    }

    @Test func spokenHighlightOverlayPreservesSearchHighlightsAndIgnoresInvalidRanges() {
        let content = "Discuss Cupertino roadmap with Tim"
        let base = TranscriptHighlighting.searchHighlighted(content, query: "roadmap", highlightColor: .yellow)

        // Negative controls: nil, empty, negative location, NSNotFound, and out-of-bounds ranges leave base unchanged.
        #expect(TranscriptHighlighting.applyingSpokenRange(nil, to: base, in: content, spokenColor: .blue) == base)
        #expect(TranscriptHighlighting.applyingSpokenRange(NSRange(location: 0, length: 0), to: base, in: content, spokenColor: .blue) == base)
        #expect(TranscriptHighlighting.applyingSpokenRange(NSRange(location: -1, length: 4), to: base, in: content, spokenColor: .blue) == base)
        #expect(TranscriptHighlighting.applyingSpokenRange(NSRange(location: NSNotFound, length: 4), to: base, in: content, spokenColor: .blue) == base)
        #expect(TranscriptHighlighting.applyingSpokenRange(NSRange(location: 0, length: 999), to: base, in: content, spokenColor: .blue) == base)

        // Negative control: stale/mismatched base attributed string must never be highlighted using indices from another transcript.
        let staleBase = TranscriptHighlighting.searchHighlighted("Old note with different words here", query: "", highlightColor: .yellow)
        #expect(TranscriptHighlighting.applyingSpokenRange(NSRange(location: 0, length: 7), to: staleBase, in: content, spokenColor: .blue) == staleBase)

        // Negative control: split UTF-16 surrogate pair leaves base unchanged.
        let emojiContent = "Launch 🚀 plan"
        let emojiBase = TranscriptHighlighting.searchHighlighted(emojiContent, query: "plan", highlightColor: .yellow)
        #expect(TranscriptHighlighting.applyingSpokenRange(NSRange(location: 7, length: 1), to: emojiBase, in: emojiContent, spokenColor: .blue) == emojiBase)

        // Valid spoken word overlays without losing search highlights elsewhere in the transcript.
        let spoken = NSRange(location: 8, length: 9) // "Cupertino"
        let combined = TranscriptHighlighting.applyingSpokenRange(spoken, to: base, in: content, spokenColor: .blue)
        #expect(combined != base)
        let direct = TranscriptHighlighting.attributed(
            content,
            query: "roadmap",
            highlightColor: .yellow,
            spokenRange: spoken,
            spokenColor: .blue
        )
        #expect(combined == direct)
    }

    @Test @MainActor func archiveReaderCloseClearsSharedStatisticsCache() {
        let entry = Archive.Entry(id: 99, title: "Close Test", date: nil, transcript: "Release cached memory on close", actions: [])
        _ = Archive.Entry.StatisticsCache.shared.statistics(for: entry)
        #expect(Archive.Entry.StatisticsCache.shared.cachedStatistics(for: entry) != nil)

        let reader = ArchiveReader()
        reader.close()
        #expect(Archive.Entry.StatisticsCache.shared.cachedStatistics(for: entry) == nil)
    }

    @Test func entryExportCapabilitiesChecklistAndStatusTones() {
        let doneAction = Archive.Entry.Action(
            id: 1,
            title: "File taxes",
            symbol: "checkmark.circle",
            status: "Completed",
            notes: "Confirmed receipt",
            scheduleLabel: "Apr 15",
            tags: ["finance"]
        )
        let pendingAction = Archive.Entry.Action(
            id: 2,
            title: "Book dentist",
            symbol: "circle",
            status: "Pending"
        )
        let scheduledAction = Archive.Entry.Action(
            id: 3,
            title: "Design sync",
            symbol: "calendar",
            status: "Scheduled"
        )
        let unknownAction = Archive.Entry.Action(
            id: 4,
            title: "Custom",
            symbol: "circle",
            status: "ArchivedCustom"
        )

        #expect(doneAction.statusTone == .completed)
        #expect(pendingAction.statusTone == .pending)
        #expect(scheduledAction.statusTone == .active)
        #expect(unknownAction.statusTone == .neutral)

        // Transcript-less entry with actions still supports Markdown export & checklist copy.
        let actionsOnly = Archive.Entry(
            id: 101,
            title: "Other actions",
            date: nil,
            summary: "",
            transcript: "   \n ",
            actions: [doneAction, pendingAction]
        )
        #expect(!actionsOnly.canCopyTranscript)
        #expect(actionsOnly.canExportMarkdown)
        let checklist = actionsOnly.actionsChecklistMarkdown()
        #expect(checklist.contains("- [x] File taxes (Apr 15 · #finance)"))
        #expect(checklist.contains("  Confirmed receipt"))
        #expect(checklist.contains("- [ ] Book dentist"))

        let doneStatsNote = Archive.Entry(
            id: 102,
            title: "Done Status Stats",
            date: nil,
            transcript: "Wrap up",
            actions: [
                Archive.Entry.Action(id: 5, title: "Ship build", symbol: "checkmark", status: " Done "),
                pendingAction,
            ]
        )
        let doneStats = doneStatsNote.statistics()
        #expect(doneStats.completedActionCount == 1)
        #expect(doneStats.openActionCount == 1)

        // Negative control: empty/whitespace-only entry disables both copy & markdown export.
        let blankEntry = Archive.Entry(id: 102, title: "Empty", date: nil, summary: "  ", transcript: "\n", actions: [])
        #expect(!blankEntry.canCopyTranscript)
        #expect(!blankEntry.canExportMarkdown)
        #expect(blankEntry.distinctSummary == nil)

        // Negative control: summary matching transcript is deduplicated.
        let same = Archive.Entry(id: 103, title: "Note", date: nil, summary: "Same line", transcript: " Same line ", actions: [])
        #expect(same.distinctSummary == nil)
        #expect(same.canCopyTranscript)
        #expect(same.canExportMarkdown)
    }

    @Test func archiveSearchCancelsMidTermBeforeFieldsExactPhraseAndActionFields() async throws {
        let search = ArchiveSearch()
        let query = "alpha beta gamma"
        let terms = Archive.searchTerms(in: query)
        #expect(terms == ["alpha", "beta", "gamma"])

        let richEntry = Archive.Entry(
            id: 1,
            title: "alpha kickoff",
            date: nil,
            summary: "beta summary",
            transcript: "First sentence notes gamma. Second sentence keeps alpha and beta separate.",
            actions: [
                .init(
                    id: 10,
                    title: "Action alpha step",
                    symbol: "checklist",
                    status: "Pending",
                    notes: "Action beta note",
                    scheduleLabel: "Due gamma",
                    tags: ["Travel", "urgent"],
                    answer: "Research answer with alpha beta gamma"
                ),
                .init(
                    id: 11,
                    title: "Second action alpha beta gamma",
                    symbol: "checklist",
                    status: "Pending"
                )
            ]
        )

        // 1. Cancel before entry.title: zero scans, distinct .cancelled outcome.
        do {
            var scans: [(ArchiveSearch.ScanField, String, Bool)] = []
            let outcome = search.matchEntry(
                richEntry,
                query: query,
                terms: terms,
                isCancelled: { true },
                onScan: { scans.append(($0, $1, $2)) }
            )
            guard case .cancelled = outcome else {
                Issue.record("Expected .cancelled before entry.title")
                return
            }
            #expect(scans.isEmpty)
        }

        // 2. Cancel inside multi-term loop after 1st term scan (even though term 0 hit title).
        do {
            var scans: [(ArchiveSearch.ScanField, String, Bool)] = []
            let outcome = search.matchEntry(
                richEntry,
                query: query,
                terms: terms,
                isCancelled: { scans.count >= 1 },
                onScan: { scans.append(($0, $1, $2)) }
            )
            guard case .cancelled = outcome else {
                Issue.record("Expected .cancelled after first term scan")
                return
            }
            #expect(scans.count == 1)
            #expect(scans[0].0 == .title)
            #expect(scans[0].1 == "alpha")
            #expect(scans[0].2 == false)
        }

        // 3. Cancel before entry.summary after title completes (never returns partial title hit).
        do {
            var scans: [(ArchiveSearch.ScanField, String, Bool)] = []
            let outcome = search.matchEntry(
                richEntry,
                query: query,
                terms: terms,
                isCancelled: { scans.count >= 3 },
                onScan: { scans.append(($0, $1, $2)) }
            )
            guard case .cancelled = outcome else {
                Issue.record("Expected .cancelled before entry.summary")
                return
            }
            #expect(scans.count == 3)
            #expect(scans.allSatisfy { $0.0 == .title })
        }

        // 4. Cancel before entry.transcript even when title + summary already matched all 3 terms
        //    (must return .cancelled, never an earlier scattered partial match).
        do {
            let earlyMatchEntry = Archive.Entry(
                id: 2,
                title: "alpha and beta",
                date: nil,
                summary: "mentions gamma",
                transcript: "Full alpha beta gamma phrase here.",
                actions: richEntry.actions
            )
            var scans: [(ArchiveSearch.ScanField, String, Bool)] = []
            let outcome = search.matchEntry(
                earlyMatchEntry,
                query: query,
                terms: terms,
                isCancelled: { scans.count >= 6 },
                onScan: { scans.append(($0, $1, $2)) }
            )
            guard case .cancelled = outcome else {
                Issue.record("Expected .cancelled before entry.transcript despite earlier hits")
                return
            }
            #expect(scans.count == 6)
            #expect(scans.filter { $0.0 == .title }.count == 3)
            #expect(scans.filter { $0.0 == .summary }.count == 3)
            #expect(!scans.contains { $0.0 == .transcript })
        }

        // 5. Cancel right before conditional exact-phrase scan when all 3 terms matched a field.
        do {
            let phraseEntry = Archive.Entry(
                id: 3,
                title: "Exact alpha beta gamma title",
                date: nil,
                summary: "unused",
                transcript: "unused",
                actions: []
            )
            var scans: [(ArchiveSearch.ScanField, String, Bool)] = []
            let outcome = search.matchEntry(
                phraseEntry,
                query: query,
                terms: terms,
                isCancelled: { scans.count >= 3 },
                onScan: { scans.append(($0, $1, $2)) }
            )
            guard case .cancelled = outcome else {
                Issue.record("Expected .cancelled before conditional exact-phrase scan")
                return
            }
            #expect(scans.count == 3)
            #expect(scans.allSatisfy { !$0.2 })
        }

        // 6. Cancel between action fields (before notes, scheduleLabel, tags, mid-tags, answer, and next action).
        let entryForActions = Archive.Entry(
            id: 4,
            title: "alpha kickoff",
            date: nil,
            summary: "beta summary",
            transcript: "gamma transcript without exact phrase",
            actions: [
                .init(
                    id: 20,
                    title: "Action alpha",
                    symbol: "checklist",
                    status: "Pending",
                    notes: "Action beta",
                    scheduleLabel: "Due gamma",
                    tags: ["Travel", "urgent"],
                    answer: "Only alpha here"
                ),
                .init(
                    id: 21,
                    title: "Second action alpha beta gamma",
                    symbol: "checklist",
                    status: "Pending"
                )
            ]
        )

        // Entry fields: title (3) + summary (3) + transcript (3) = 9 scans.
        // Action 0 fields: title (3 -> 12), notes (3 -> 15), scheduleLabel (3 -> 18),
        // tags (3 terms * 2 tags = 6 -> 24), answer (3 -> 27).
        let stopPoints: [(limit: Int, forbidden: ArchiveSearch.ScanField)] = [
            (9, .actionTitle(0)),
            (12, .actionNotes(0)),
            (15, .actionScheduleLabel(0)),
            (18, .actionTags(0)),
            (19, .actionAnswer(0)),
            (24, .actionAnswer(0)),
            (27, .actionTitle(1)),
        ]
        for stop in stopPoints {
            var scans: [(ArchiveSearch.ScanField, String, Bool)] = []
            var tagFormats = 0
            let outcome = search.matchEntry(
                entryForActions,
                query: query,
                terms: terms,
                isCancelled: { scans.count >= stop.limit },
                onScan: { scans.append(($0, $1, $2)) },
                onFormatTags: { tagFormats += 1 }
            )
            guard case .cancelled = outcome else {
                Issue.record("Expected .cancelled at scan limit \(stop.limit)")
                return
            }
            #expect(scans.count == stop.limit)
            #expect(!scans.contains { $0.0 == stop.forbidden })
            #expect(tagFormats == 0)
        }

        // 7. ArchiveSearch.find(_:in:) respects Task cancellation and returns nil.
        let bytes = try MeekerBackupCodec.encode(
            sessions: [MeekerSession(id: "s1", title: "alpha beta gamma", rawText: "alpha beta gamma")],
            actionItems: [],
            preferences: .init()
        )
        let url = try fixture(bytes)
        defer { try? FileManager.default.removeItem(at: url) }
        let archive = try Archive(url: url)

        let cancelledTask = Task<ArchiveSearch.Page?, Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            return await search.find(query, in: archive)
        }
        #expect(await cancelledTask.value == nil)
        let livePage = await search.find(query, in: archive)
        #expect(livePage?.entries.count == 1)
    }

    @Test func archiveSearchSkipsExactPhraseScanOnMissingTermsWhilePreservingExactPhrasePriority() throws {
        let search = ArchiveSearch()
        let query = "alpha beta gamma"
        let terms = Archive.searchTerms(in: query)
        #expect(terms.count == 3)

        // Entry 1: every field is missing at least one term (though all 3 appear across the entry).
        let scatteredEntry = Archive.Entry(
            id: 1,
            title: "alpha only",
            date: nil,
            summary: "beta only",
            transcript: "alpha and gamma together without second word",
            actions: [
                .init(
                    id: 1,
                    title: "no hits here",
                    symbol: "checklist",
                    status: "Pending",
                    notes: "beta notes",
                    scheduleLabel: "Due tomorrow",
                    tags: ["Travel", "urgent"],
                    answer: "gamma and beta answer"
                )
            ]
        )

        var scatteredScans: [(field: ArchiveSearch.ScanField, needle: String, isExactPhrase: Bool)] = []
        var scatteredTagFormats = 0
        let scatteredOutcome = search.matchEntry(
            scatteredEntry,
            query: query,
            terms: terms,
            onScan: { scatteredScans.append(($0, $1, $2)) },
            onFormatTags: { scatteredTagFormats += 1 }
        )

        guard case .match(let scatteredMatch) = scatteredOutcome else {
            Issue.record("Expected scattered multi-field match")
            return
        }
        // transcript and actionAnswer each have 2 hits; transcript has higher priority (2 < 3).
        #expect(scatteredMatch.source == .note)
        #expect(scatteredTagFormats == 0)
        #expect(scatteredScans.allSatisfy { !$0.isExactPhrase })

        let checkedFields: [ArchiveSearch.ScanField] = [
            .title, .summary, .transcript,
            .actionTitle(0), .actionNotes(0), .actionScheduleLabel(0), .actionAnswer(0)
        ]
        for field in checkedFields {
            let count = scatteredScans.filter { $0.field == field }.count
            #expect(count == terms.count, "Expected exactly \(terms.count) scans for \(field), got \(count)")
        }

        // Entry 2a: scattered 3-term hits in title and summary, exact contiguous phrase in transcript.
        let transcriptExactEntry = Archive.Entry(
            id: 2,
            title: "gamma before alpha then beta",
            date: nil,
            summary: "beta with alpha and gamma",
            transcript: "Confirmed: alpha beta gamma is verbatim in transcript.",
            actions: [
                .init(id: 2, title: "alpha beta gamma", symbol: "checklist", status: "Pending")
            ]
        )
        var transcriptScans: [(field: ArchiveSearch.ScanField, needle: String, isExactPhrase: Bool)] = []
        let transcriptOutcome = search.matchEntry(
            transcriptExactEntry,
            query: query,
            terms: terms,
            onScan: { transcriptScans.append(($0, $1, $2)) }
        )
        guard case .match(let transcriptMatch) = transcriptOutcome else {
            Issue.record("Expected exact-phrase transcript match")
            return
        }
        #expect(transcriptMatch.source == .note)
        #expect(transcriptMatch.excerpt.match == "alpha beta gamma")
        #expect(transcriptScans.filter { $0.field == .title && $0.isExactPhrase }.count == 1)
        #expect(transcriptScans.filter { $0.field == .summary && $0.isExactPhrase }.count == 1)
        #expect(transcriptScans.filter { $0.field == .transcript && $0.isExactPhrase }.count == 1)
        // Exact match in transcript stops before scanning actions.
        #expect(!transcriptScans.contains { $0.field == .actionTitle(0) })

        // Entry 2b: scattered 3-term hit in title, partial hits in summary/transcript, exact phrase in action answer.
        let actionAnswerExactEntry = Archive.Entry(
            id: 3,
            title: "gamma before alpha then beta",
            date: nil,
            summary: "only alpha here",
            transcript: "only beta and gamma here",
            actions: [
                .init(
                    id: 3,
                    title: "Verify itinerary",
                    symbol: "checklist",
                    status: "Completed",
                    notes: "alpha only",
                    scheduleLabel: "Tomorrow",
                    tags: ["Travel", "urgent"],
                    answer: "Research confirmed alpha beta gamma works."
                )
            ]
        )
        var actionScans: [(field: ArchiveSearch.ScanField, needle: String, isExactPhrase: Bool)] = []
        var actionTagFormats = 0
        let actionOutcome = search.matchEntry(
            actionAnswerExactEntry,
            query: query,
            terms: terms,
            onScan: { actionScans.append(($0, $1, $2)) },
            onFormatTags: { actionTagFormats += 1 }
        )
        guard case .match(let actionMatch) = actionOutcome else {
            Issue.record("Expected exact-phrase action answer match")
            return
        }
        #expect(actionMatch.source == .action)
        #expect(actionMatch.excerpt.match == "alpha beta gamma")
        #expect(actionTagFormats == 0)

        // Fields missing at least one term run exactly 3 scans (never 4).
        for field: ArchiveSearch.ScanField in [.summary, .transcript, .actionTitle(0), .actionNotes(0), .actionScheduleLabel(0)] {
            let fieldEvents = actionScans.filter { $0.field == field }
            #expect(fieldEvents.count == 3)
            #expect(fieldEvents.allSatisfy { !$0.isExactPhrase })
        }
        // Title (all 3 scattered) and actionAnswer (all 3 + exact phrase) each run 4 scans.
        #expect(actionScans.filter { $0.field == .title }.count == 4)
        #expect(actionScans.filter { $0.field == .actionAnswer(0) }.count == 4)
        #expect(actionScans.filter { $0.field == .actionAnswer(0) && $0.isExactPhrase }.count == 1)
    }

    @MainActor @Test func actionTagMatchingAvoidsFormattingOnMissesAndPreservesHashAndDiacriticQueries() async throws {
        let session = MeekerSession(
            id: "trip",
            title: "Itinerary check",
            rawText: "Prepare documents before flight.",
            liveSummary: "Checklist for departure.",
            actionItemIds: ["a1", "a2"],
            updatedAt: "2026-08-14T15:30:00Z"
        )
        let prefixOnlySession = MeekerSession(
            id: "prefix",
            title: "Other note",
            rawText: "Nothing about flights.",
            actionItemIds: ["a3"],
            updatedAt: "2026-08-13T15:30:00Z"
        )
        let items = [
            ActionItem(
                id: "a1",
                sessionId: "trip",
                kind: .task,
                title: "Renew passport",
                notes: "Bring two biometric photos",
                status: .pending,
                dueDate: "2026-08-15",
                tags: ["#Travel", "urgent", "Café"]
            ),
            ActionItem(
                id: "a2",
                sessionId: "trip",
                kind: .searchQuery,
                title: "Compiler note",
                status: .completed,
                detailedAnswer: "Use strict concurrency.",
                tags: ["C#dev"]
            ),
            ActionItem(
                id: "a3",
                sessionId: "prefix",
                kind: .task,
                title: "Pack charger",
                status: .pending,
                tags: ["pretravel"]
            )
        ]

        let bytes = try MeekerBackupCodec.encode(
            sessions: [session, prefixOnlySession],
            actionItems: items,
            preferences: .init()
        )
        let url = try fixture(bytes)
        defer { try? FileManager.default.removeItem(at: url) }

        let archive = try Archive(url: url)
        let trip = try #require(archive.entries.first { $0.title == "Itinerary check" })
        let prefixOnly = try #require(archive.entries.first { $0.title == "Other note" })
        let search = ArchiveSearch()

        // 1. Non-matching queries without '#' perform zero tag-string formatting/joining work.
        for missQuery in ["nonexistent", "nonexistent missing absent"] {
            var matchingTagFormats = 0
            #expect(archive.matching(missQuery, onFormatTag: { matchingTagFormats += 1 }).isEmpty)
            #expect(matchingTagFormats == 0)

            var searchTagFormats = 0
            let outcome = search.matchEntry(
                trip,
                query: missQuery,
                terms: Archive.searchTerms(in: missQuery),
                onFormatTags: { searchTagFormats += 1 }
            )
            guard case .noMatch = outcome else {
                Issue.record("Expected .noMatch for \(missQuery)")
                return
            }
            #expect(searchTagFormats == 0)
        }

        // 2. Non-matching '#' queries also avoid tag formatting/joining work.
        for hashMiss in ["#nonexistent", "#nonexistent #missing"] {
            var matchingTagFormats = 0
            #expect(archive.matching(hashMiss, onFormatTag: { matchingTagFormats += 1 }).isEmpty)
            #expect(matchingTagFormats == 0)

            var searchTagFormats = 0
            let outcome = search.matchEntry(
                trip,
                query: hashMiss,
                terms: Archive.searchTerms(in: hashMiss),
                onFormatTags: { searchTagFormats += 1 }
            )
            guard case .noMatch = outcome else {
                Issue.record("Expected .noMatch for \(hashMiss)")
                return
            }
            #expect(searchTagFormats == 0)
        }

        // 3. Negative control: '#travel' must NOT match 'pretravel', while 'travel' does.
        #expect(archive.matching("#travel").map(\.title) == ["Itinerary check"])
        #expect(archive.matching("travel").map(\.title) == ["Itinerary check", "Other note"])
        if case .match = search.matchEntry(prefixOnly, query: "#travel", terms: ["#travel"]) {
            Issue.record("Expected '#travel' not to match tag 'pretravel'")
        }

        // 4. Case/diacritic variants without '#' match tags without formatting in Archive.matching(_:).
        var cafeMatchFormats = 0
        #expect(archive.matching("cafe", onFormatTag: { cafeMatchFormats += 1 }).map(\.title) == ["Itinerary check"])
        #expect(cafeMatchFormats == 0)

        var csharpMatchFormats = 0
        #expect(archive.matching("c#dev", onFormatTag: { csharpMatchFormats += 1 }).map(\.title) == ["Itinerary check"])
        #expect(csharpMatchFormats == 0)

        // 4b. Partial multi-word hit on tags formats tags once and skips exact-phrase scan.
        do {
            var tagPartialScans: [(ArchiveSearch.ScanField, String, Bool)] = []
            var tagPartialFormats = 0
            let outcome = search.matchEntry(
                trip,
                query: "travel missing",
                terms: Archive.searchTerms(in: "travel missing"),
                onScan: { tagPartialScans.append(($0, $1, $2)) },
                onFormatTags: { tagPartialFormats += 1 }
            )
            guard case .noMatch = outcome else {
                Issue.record("Expected .noMatch for 'travel missing'")
                return
            }
            #expect(tagPartialFormats == 1)
            #expect(tagPartialScans.allSatisfy { !$0.2 })
        }

        // 4c. Cancellation before exact-phrase scan on multi-tag hit returns .cancelled (never partial match).
        do {
            let tagOnlyEntry = Archive.Entry(
                id: 100,
                title: "",
                date: nil,
                summary: "",
                transcript: "",
                actions: [
                    .init(id: 1, title: "", symbol: "checklist", status: "Pending", tags: ["Travel", "urgent"])
                ]
            )
            var scans: [(ArchiveSearch.ScanField, String, Bool)] = []
            let outcome = search.matchEntry(
                tagOnlyEntry,
                query: "#travel #urgent",
                terms: Archive.searchTerms(in: "#travel #urgent"),
                isCancelled: { scans.count >= 2 },
                onScan: { scans.append(($0, $1, $2)) }
            )
            guard case .cancelled = outcome else {
                Issue.record("Expected .cancelled before multi-tag exact-phrase scan")
                return
            }
            #expect(scans.count == 2)
            #expect(scans.allSatisfy { !$0.2 })
        }

        // 5. Multi-tag and single-tag queries through Archive.matching(_:).
        #expect(archive.matching("#travel #urgent").map(\.title) == ["Itinerary check"])
        #expect(archive.matching("#urgent #travel").map(\.title) == ["Itinerary check"])
        #expect(archive.matching("#cafe").map(\.title) == ["Itinerary check"])
        #expect(archive.matching("#").count == 2)

        // 6. ArchiveReader end-to-end verification of '#Travel' excerpts and multi-tag exact phrase.
        let reader = ArchiveReader()
        await reader.open(url).value
        defer { reader.close() }

        reader.search = "#travel"
        await reader.searchTask?.value
        #expect(reader.results.map(\.title) == ["Itinerary check"])
        let singleTagMatch = try #require(reader.match(for: trip))
        #expect(singleTagMatch.source == .action)
        #expect(singleTagMatch.excerpt.match == "#Travel")

        reader.search = "cafe"
        await reader.searchTask?.value
        #expect(reader.results.map(\.title) == ["Itinerary check"])
        let cafeMatch = try #require(reader.match(for: trip))
        #expect(cafeMatch.source == .action)
        #expect(cafeMatch.excerpt.match == "Café")
        #expect(cafeMatch.excerpt.prefix.hasSuffix("#"))

        reader.search = "#travel #urgent"
        await reader.searchTask?.value
        #expect(reader.results.map(\.title) == ["Itinerary check"])
        let multiTagMatch = try #require(reader.match(for: trip))
        #expect(multiTagMatch.source == .action)
        #expect(multiTagMatch.excerpt.match == "#Travel #urgent")

        reader.search = "#urgent #travel"
        await reader.searchTask?.value
        #expect(reader.results.map(\.title) == ["Itinerary check"])
        let reversedTagMatch = try #require(reader.match(for: trip))
        #expect(reversedTagMatch.source == .action)
        #expect(reversedTagMatch.excerpt.match == "#Travel")

        // 7. Exact multi-tag phrase in action tags outranks scattered '#urgent ... #travel' in title.
        let tagPhrasePriorityEntry = Archive.Entry(
            id: 99,
            title: "Plan #urgent details for #travel",
            date: nil,
            summary: "",
            transcript: "",
            actions: [
                .init(id: 1, title: "Book flight", symbol: "checklist", status: "Pending", tags: ["Travel", "urgent"])
            ]
        )
        let priorityOutcome = search.matchEntry(
            tagPhrasePriorityEntry,
            query: "#travel #urgent",
            terms: Archive.searchTerms(in: "#travel #urgent")
        )
        guard case .match(let winningTagMatch) = priorityOutcome else {
            Issue.record("Expected exact multi-tag phrase to win")
            return
        }
        #expect(winningTagMatch.source == .action)
        #expect(winningTagMatch.excerpt.match == "#Travel #urgent")
    }
}
