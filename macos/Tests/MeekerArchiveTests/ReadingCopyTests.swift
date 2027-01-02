import CoreTransferable
import Foundation
import MeekerCore
import PDFKit
import Testing
import UniformTypeIdentifiers
@testable import MeekerArchive

struct ReadingCopyTests {
    private let action = Archive.Entry.Action(id: 4, title: "Check the map", symbol: "map", status: "Scheduled")

    @Test func exportIsTheReviewedNoteAndOnlyAPDF() async throws {
        var session = MeekerSession(id: "first", title: "Our walk", rawText: "Replaced draft",
                                    correctedText: "Café on the hill", updatedAt: "2026-05-01T12:00:00Z")
        session.composerDraft = "Unsent message"
        session.captureAnswers = ["question": "Cached answer"]
        let other = MeekerSession(id: "other", title: "Other note", rawText: "Private conversation")
        let items = [ActionItem(id: "a", sessionId: "first", kind: .task, title: "Pack a bag", status: .completed),
                     ActionItem(id: "b", sessionId: "first", kind: .task, title: "Hidden action", status: .dismissed)]
        let data = try MeekerBackupCodec.encode(sessions: [session, other], actionItems: items, preferences: .init())
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        try data.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let archive = try Archive(url: file)
        let entry = try #require(archive.entries.first { $0.title == "Our walk" })
        let copy = try await ReadingCopy.make(for: entry)
        let document = try #require(PDFDocument(data: copy.data))
        let page = try #require(document.page(at: 0))
        #expect(copy.pageCount == 1)
        #expect(document.pageCount == 1)
        #expect(page.bounds(for: .mediaBox) == CGRect(x: 0, y: 0, width: 612, height: 792))
        let text = try #require(page.string)
        for included in ["Our walk", "Café on the hill", "Completed", "Pack a bag", "Page 1", "Page 1 of 1"] {
            #expect(text.contains(included))
        }
        let footerMatches = document.findString("Page 1 of 1", withOptions: [])
        let footerBounds = try #require(footerMatches.first?.bounds(for: page))
        #expect(abs(footerBounds.maxX - 558) < 2.5)
        for excluded in ["Replaced", "Unsent", "Cached", "Hidden", "Other note", "Private", file.lastPathComponent] {
            #expect(!text.contains(excluded))
        }
        let provider = NSItemProvider()
        provider.register(copy)
        #expect(provider.registeredTypeIdentifiers == [UTType.pdf.identifier])
        if #available(macOS 15.2, *) {
            #expect(copy.suggestedFilename == "Meeker note.pdf")
            let shared = try await copy.exported(as: .pdf)
            #expect(shared == copy.data)
        }
        #expect(try Data(contentsOf: file) == data)
    }

    @Test func actionGroupWithoutATranscript() async throws {
        let group = Archive.Entry(id: -1, title: "Other actions", date: nil, transcript: "", actions: [action])
        let copy = try await ReadingCopy.make(for: group)
        let text = try #require(PDFDocument(data: copy.data)?.string)
        #expect(text.contains("Other actions"))
        #expect(text.contains("Check the map"))
        #expect(text.contains("Scheduled"))
    }

    @Test func pageBreaksPreserveOrderAndTail() async throws {
        let rows = (1001...1110).map { "Row \($0) of the walking guide." }
        let note = Archive.Entry(id: 0, title: "Promenade", date: nil,
                                 transcript: rows.joined(separator: "\n"), actions: [action])
        let copy = try await ReadingCopy.make(for: note)
        let doc = try #require(PDFDocument(data: copy.data))
        #expect(copy.pageCount > 1)
        #expect(doc.pageCount == copy.pageCount)
        var transcript: [String] = []
        for index in 0..<doc.pageCount {
            let page = try #require(doc.page(at: index))
            let text = try #require(page.string)
            let expectedFooter = "Page \(index + 1) of \(copy.pageCount)"
            #expect(text.contains(expectedFooter))
            let footerMatches = doc.findString(expectedFooter, withOptions: [])
            let bounds = try #require(footerMatches.first { $0.pages.contains(page) }?.bounds(for: page))
            #expect(abs(bounds.maxX - 558) < 2.5)
            transcript += text.components(separatedBy: .newlines).filter { $0.hasPrefix("Row ") }
        }
        #expect(transcript == rows)
        let end = try #require(doc.page(at: doc.pageCount - 1)?.string)
        #expect(end.contains("Check the map"))
    }

    @Test func rejectsExcessiveContentInsteadOfReturningPartOfANote() async throws {
        let cases = [
            Archive.Entry(id: 0, title: "Long", date: nil,
                          transcript: String(repeating: "x", count: 131_073), actions: []),
            Archive.Entry(id: 1, title: "List", date: nil, transcript: "",
                          actions: Array(repeating: action, count: 501)),
            Archive.Entry(id: 2, title: "Many pages", date: nil,
                          transcript: String(repeating: "A\n", count: 8_000), actions: [])
        ]
        for item in cases {
            await #expect(throws: ReadingCopy.Issue.tooLarge) {
                try await ReadingCopy.make(for: item)
            }
        }
    }

    @Test func cancelledRequestDoesNotExport() async {
        let note = Archive.Entry(id: 1, title: "Trip", date: nil, transcript: "Walk", actions: [action])
        let job = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ReadingCopy.make(for: note)
        }
        await #expect(throws: CancellationError.self) { try await job.value }
    }

    @MainActor @Test func nativePrintOperationSanitizesTitleAndBuildsFromPDF() async throws {
        let note = Archive.Entry(id: 9, title: "  Q4/Plan:\nRoadmap  ", date: nil,
                                 transcript: "Print verification note.", actions: [action])
        let copy = try await ReadingCopy.make(for: note)
        let op = try copy.makePrintOperation(title: note.title)
        #expect(op.jobTitle == "Q4 Plan Roadmap")
        #expect(op.showsPrintPanel == true)
        #expect(ReadingCopy.sanitizedPrintJobTitle(for: "   \n\t ") == "Meeker note")
        #expect(ReadingCopy.sanitizedPrintJobTitle(for: String(repeating: "a", count: 120)).count == 80)
    }

    @Test func pdfIncludesDistinctSummaryAndActionDetailsAndEnforcesSizeGuard() async throws {
        let detailedAction = Archive.Entry.Action(
            id: 7,
            title: "Compare grid battery chemistry",
            symbol: "magnifyingglass",
            status: "Completed",
            notes: "Focus on LFP cycle longevity.",
            scheduleLabel: "Due May 12",
            tags: ["energy", "research"],
            answer: "LFP cells exceed 4,000 cycles at 80% depth of discharge."
        )
        let richNote = Archive.Entry(
            id: 10,
            title: "Storage Review",
            date: nil,
            summary: "Executive recap of stationary storage trade-offs.",
            transcript: "We reviewed stationary storage options in today's meeting.",
            actions: [detailedAction]
        )
        let copy = try await ReadingCopy.make(for: richNote)
        let text = try #require(PDFDocument(data: copy.data)?.string)
        for expected in [
            "Summary",
            "Executive recap of stationary storage trade-offs.",
            "Compare grid battery chemistry",
            "Due May 12",
            "#energy #research",
            "Focus on LFP cycle longevity.",
            "LFP cells exceed 4,000 cycles at 80% depth of discharge."
        ] {
            #expect(text.contains(expected))
        }

        // Negative control: identical summary == transcript is deduplicated in PDF output.
        let duplicate = Archive.Entry(
            id: 11,
            title: "Quick Note",
            date: nil,
            summary: "Pick up espresso beans",
            transcript: "Pick up espresso beans",
            actions: []
        )
        let dupCopy = try await ReadingCopy.make(for: duplicate)
        let dupText = try #require(PDFDocument(data: dupCopy.data)?.string)
        #expect(!dupText.contains("Summary"))
        let occurrences = dupText.components(separatedBy: "Pick up espresso beans").count - 1
        #expect(occurrences == 1)

        // Negative control: oversized summary or action answer is caught by the 128 KiB byte-budget guard.
        let hugeSummary = Archive.Entry(
            id: 12,
            title: "Huge Summary",
            date: nil,
            summary: String(repeating: "s", count: 131_073),
            transcript: "",
            actions: []
        )
        let hugeAnswerAction = Archive.Entry.Action(
            id: 13,
            title: "Big Answer",
            symbol: "magnifyingglass",
            status: "Completed",
            answer: String(repeating: "a", count: 131_073)
        )
        let hugeAnswerNote = Archive.Entry(
            id: 14,
            title: "Huge Answer",
            date: nil,
            transcript: "",
            actions: [hugeAnswerAction]
        )
        let hugeNotesNote = Archive.Entry(
            id: 15,
            title: "Huge Notes",
            date: nil,
            transcript: "",
            actions: [Archive.Entry.Action(
                id: 15,
                title: "Big Notes",
                symbol: "note.text",
                status: "Pending",
                notes: String(repeating: "n", count: 131_073)
            )]
        )
        let hugeScheduleNote = Archive.Entry(
            id: 16,
            title: "Huge Schedule",
            date: nil,
            transcript: "",
            actions: [Archive.Entry.Action(
                id: 16,
                title: "Big Schedule",
                symbol: "calendar",
                status: "Scheduled",
                scheduleLabel: String(repeating: "d", count: 131_073)
            )]
        )
        let hugeTagsNote = Archive.Entry(
            id: 17,
            title: "Huge Tags",
            date: nil,
            transcript: "",
            actions: [Archive.Entry.Action(
                id: 17,
                title: "Big Tags",
                symbol: "tag",
                status: "Pending",
                tags: Array(repeating: "x", count: 44_000) // "#x " = 3 bytes * 44k = 132 KiB > 128 KiB
            )]
        )
        for oversized in [hugeSummary, hugeAnswerNote, hugeNotesNote, hugeScheduleNote, hugeTagsNote] {
            await #expect(throws: ReadingCopy.Issue.tooLarge) {
                try await ReadingCopy.make(for: oversized)
            }
        }
    }

    @Test func printFailureMessageSurfacesLocalizedIssueDescriptionsAndGenericFallback() {
        #expect(ReadingCopy.printFailureMessage(for: ReadingCopy.Issue.tooLarge) == ReadingCopy.Issue.tooLarge.errorDescription)
        #expect(ReadingCopy.printFailureMessage(for: ReadingCopy.Issue.layout) == ReadingCopy.Issue.layout.errorDescription)
        struct EmptyError: LocalizedError {
            var errorDescription: String? { "   " }
        }
        #expect(ReadingCopy.printFailureMessage(for: EmptyError()).contains("couldn’t be printed"))
    }

    private final class CancellationCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var countsByEntry: [Int: Int] = [:]
        private var totalCount = 0

        func record(entryID: Int) {
            lock.withLock {
                countsByEntry[entryID, default: 0] += 1
                totalCount += 1
            }
        }

        var total: Int {
            lock.withLock { totalCount }
        }

        func count(for entryID: Int) -> Int {
            lock.withLock { countsByEntry[entryID, default: 0] }
        }
    }

    @MainActor
    private final class StubReadingEngine: ReadingEngine {
        var plays: [String] = []
        var stops = 0

        func begin(_ text: String, pace: ReadingPace, receive: @escaping (ReadingEvent) -> Void) -> Bool {
            plays.append(text)
            return true
        }

        func pause() -> Bool { true }
        func resume() -> Bool { true }
        func stop() { stops += 1 }
    }

    @MainActor
    private final class PrintTestHarness {
        struct PendingRender {
            let entry: Archive.Entry
            private let continuation: CheckedContinuation<ReadingCopy, Error>

            init(entry: Archive.Entry, continuation: CheckedContinuation<ReadingCopy, Error>) {
                self.entry = entry
                self.continuation = continuation
            }

            func succeed(with copy: ReadingCopy = ReadingCopy(data: Data("%PDF-1.4\n".utf8), pageCount: 1)) {
                continuation.resume(returning: copy)
            }

            func fail(with error: Error) {
                continuation.resume(throwing: error)
            }
        }

        let cancellations = CancellationCounter()
        var isCurrent = true
        private(set) var startedEntries: [Archive.Entry] = []
        private(set) var presented: [(copy: ReadingCopy, title: String)] = []
        private(set) var presentedErrors: [Error] = []
        private var pending: [PendingRender] = []
        private var waiters: [CheckedContinuation<PendingRender, Never>] = []

        func render(_ entry: Archive.Entry) async throws -> ReadingCopy {
            startedEntries.append(entry)
            let entryID = entry.id
            let cancellations = self.cancellations
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    let item = PendingRender(entry: entry, continuation: continuation)
                    if !waiters.isEmpty {
                        let waiter = waiters.removeFirst()
                        waiter.resume(returning: item)
                    } else {
                        pending.append(item)
                    }
                }
            } onCancel: {
                cancellations.record(entryID: entryID)
            }
        }

        func nextPendingRender() async -> PendingRender {
            if !pending.isEmpty {
                return pending.removeFirst()
            }
            return await withCheckedContinuation { continuation in
                waiters.append(continuation)
            }
        }

        func present(_ copy: ReadingCopy, title: String) throws {
            presented.append((copy, title))
        }

        func presentError(_ error: Error) {
            presentedErrors.append(error)
        }
    }

    private func writeBackupFixture(sessions: [MeekerSession]) throws -> URL {
        let data = try MeekerBackupCodec.encode(sessions: sessions, actionItems: [], preferences: .init())
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        try data.write(to: url)
        return url
    }

    @MainActor
    private func withIsolatedDefaults(_ verify: @MainActor (UserDefaults) async throws -> Void) async throws {
        let suiteName = "reading-copy-print-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        try await verify(defaults)
    }

    @MainActor @Test func printCancellationInvalidatesPendingRenderOnCloseSelectionReplacementAndPreview() async throws {
        let primaryURL = try writeBackupFixture(sessions: [
            MeekerSession(id: "a", title: "Note A", rawText: "First note", updatedAt: "2026-06-02T12:00:00Z"),
            MeekerSession(id: "b", title: "Note B", rawText: "Second note", updatedAt: "2026-06-01T12:00:00Z")
        ])
        let replacementURL = try writeBackupFixture(sessions: [
            MeekerSession(id: "c", title: "Replacement Note", rawText: "Other backup", updatedAt: "2026-06-03T12:00:00Z")
        ])
        defer {
            try? FileManager.default.removeItem(at: primaryURL)
            try? FileManager.default.removeItem(at: replacementURL)
        }

        enum InterruptTrigger: CaseIterable {
            case close
            case selectionChange
            case replacementOpen
            case previewCancel
        }

        enum StaleOutcome {
            case succeed
            case fail(ReadingCopy.Issue)
        }

        let scenarios: [(InterruptTrigger, StaleOutcome)] = [
            (.close, .succeed),
            (.close, .fail(.tooLarge)),
            (.selectionChange, .succeed),
            (.selectionChange, .fail(.layout)),
            (.replacementOpen, .succeed),
            (.replacementOpen, .fail(.tooLarge)),
            (.previewCancel, .succeed),
            (.previewCancel, .fail(.layout))
        ]

        try await withIsolatedDefaults { defaults in
            for (trigger, outcome) in scenarios {
                let harness = PrintTestHarness()
                let reader = ArchiveReader(
                    defaults: defaults,
                    renderPrintCopy: { try await harness.render($0) },
                    presentPrintCopy: { try harness.present($0, title: $1) },
                    presentPrintError: { harness.presentError($0) }
                )
                await reader.open(primaryURL).value
                let noteA = try #require(reader.results.first { $0.title == "Note A" })
                let noteB = try #require(reader.results.first { $0.title == "Note B" })
                #expect(reader.selection == noteA.id)

                let task = reader.printEntry(noteA)
                let pending = await harness.nextPendingRender()
                #expect(pending.entry.id == noteA.id)
                #expect(harness.cancellations.total == 0)

                switch trigger {
                case .close:
                    reader.close()
                case .selectionChange:
                    reader.selection = noteB.id
                case .replacementOpen:
                    // Replacement backup also selects entry id 0, verifying open(.success)
                    // cancels pending print even when the selected row id does not change.
                    await reader.open(replacementURL).value
                    #expect(reader.selection == noteA.id)
                    #expect(reader.selectedEntry?.title == "Replacement Note")
                case .previewCancel:
                    reader.cancelPendingPrint()
                }

                #expect(harness.cancellations.count(for: noteA.id) == 1)
                #expect(reader.printTask == nil)

                switch outcome {
                case .succeed:
                    pending.succeed()
                case .fail(let issue):
                    pending.fail(with: issue)
                }
                await task.value

                #expect(harness.presented.isEmpty)
                #expect(harness.presentedErrors.isEmpty)
                reader.close()
            }

            // Re-assigning the identical selection id must not spuriously cancel an active print.
            let harness = PrintTestHarness()
            let reader = ArchiveReader(
                defaults: defaults,
                renderPrintCopy: { try await harness.render($0) },
                presentPrintCopy: { try harness.present($0, title: $1) },
                presentPrintError: { harness.presentError($0) }
            )
            await reader.open(primaryURL).value
            let noteA = try #require(reader.results.first { $0.title == "Note A" })
            let task = reader.printEntry(noteA)
            let pending = await harness.nextPendingRender()
            reader.selection = noteA.id
            #expect(harness.cancellations.total == 0)
            pending.succeed()
            await task.value
            #expect(harness.presented.map(\.title) == ["Note A"])
            #expect(harness.presentedErrors.isEmpty)
            reader.close()
        }
    }

    @MainActor @Test func singleFlightPrintCancelsSupersededRequestAndPresentsOnlyLatest() async throws {
        let backupURL = try writeBackupFixture(sessions: [
            MeekerSession(id: "a", title: "Note A", rawText: "Alpha body", updatedAt: "2026-06-02T12:00:00Z"),
            MeekerSession(id: "b", title: "Note B", rawText: "Beta body", updatedAt: "2026-06-01T12:00:00Z")
        ])
        defer { try? FileManager.default.removeItem(at: backupURL) }

        try await withIsolatedDefaults { defaults in
            // 1. Superseded first request later succeeds -> suppressed; second request presents once.
            let harness = PrintTestHarness()
            let reader = ArchiveReader(
                defaults: defaults,
                renderPrintCopy: { try await harness.render($0) },
                presentPrintCopy: { try harness.present($0, title: $1) },
                presentPrintError: { harness.presentError($0) }
            )
            await reader.open(backupURL).value
            let noteA = try #require(reader.results.first { $0.title == "Note A" })
            let noteB = try #require(reader.results.first { $0.title == "Note B" })

            let first = reader.printEntry(noteA)
            let pendingA = await harness.nextPendingRender()
            #expect(pendingA.entry.title == "Note A")

            let second = reader.printEntry(noteB)
            #expect(harness.cancellations.count(for: noteA.id) == 1)
            #expect(harness.cancellations.count(for: noteB.id) == 0)

            let pendingB = await harness.nextPendingRender()
            #expect(pendingB.entry.title == "Note B")

            let staleCopy = ReadingCopy(data: Data("stale-a".utf8), pageCount: 1)
            let freshCopy = ReadingCopy(data: Data("fresh-b".utf8), pageCount: 2)
            pendingA.succeed(with: staleCopy)
            await first.value
            #expect(harness.presented.isEmpty)
            #expect(harness.presentedErrors.isEmpty)

            pendingB.succeed(with: freshCopy)
            await second.value
            #expect(harness.presented.count == 1)
            #expect(harness.presented.first?.title == "Note B")
            #expect(harness.presented.first?.copy.data == freshCopy.data)
            #expect(harness.presented.first?.copy.pageCount == 2)
            #expect(harness.presentedErrors.isEmpty)
            #expect(reader.printTask == nil)

            // 2. Superseded first request fails with non-cancellation error -> suppressed; second presents once.
            let third = reader.printEntry(noteA)
            let pendingA2 = await harness.nextPendingRender()
            let fourth = reader.printEntry(noteB)
            #expect(harness.cancellations.count(for: noteA.id) == 2)
            let pendingB2 = await harness.nextPendingRender()

            pendingA2.fail(with: ReadingCopy.Issue.tooLarge)
            await third.value
            #expect(harness.presentedErrors.isEmpty)

            pendingB2.succeed(with: freshCopy)
            await fourth.value
            #expect(harness.presented.count == 2)
            #expect(harness.presented.last?.title == "Note B")
            #expect(harness.presentedErrors.isEmpty)
            #expect(reader.printTask == nil)

            // 3. Synchronous back-to-back calls cancel the first before it even begins rendering.
            let rapidHarness = PrintTestHarness()
            let rapidReader = ArchiveReader(
                defaults: defaults,
                renderPrintCopy: { try await rapidHarness.render($0) },
                presentPrintCopy: { try rapidHarness.present($0, title: $1) },
                presentPrintError: { rapidHarness.presentError($0) }
            )
            await rapidReader.open(backupURL).value
            let dropped = rapidReader.printEntry(noteA)
            let kept = rapidReader.printEntry(noteB)
            let pendingKept = await rapidHarness.nextPendingRender()
            await dropped.value
            #expect(rapidHarness.startedEntries.map(\.title) == ["Note B"])
            pendingKept.succeed(with: freshCopy)
            await kept.value
            #expect(rapidHarness.presented.map(\.title) == ["Note B"])
            #expect(rapidHarness.presentedErrors.isEmpty)

            reader.close()
            rapidReader.close()
        }
    }

    @MainActor @Test func printEntryStopsNarrationSupportsUnselectedContextPrintSurfacesTooLargeAndSurvivesFailedOpen() async throws {
        let backupURL = try writeBackupFixture(sessions: [
            MeekerSession(id: "a", title: "Note A", rawText: "Selected transcript", updatedAt: "2026-06-02T12:00:00Z"),
            MeekerSession(id: "b", title: "Note B", rawText: "Unselected context-menu note", updatedAt: "2026-06-01T12:00:00Z")
        ])
        let invalidURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        try Data("not valid json".utf8).write(to: invalidURL)
        defer {
            try? FileManager.default.removeItem(at: backupURL)
            try? FileManager.default.removeItem(at: invalidURL)
        }

        try await withIsolatedDefaults { defaults in
            // 1. End-to-end real ReadingCopy.make render: narration stops, context-menu Print prints unselected row without changing selection, and oversized note presents Issue.tooLarge.
            let engine = StubReadingEngine()
            let narration = ReadAloud(defaults: defaults) { engine }
            let recorder = PrintTestHarness()
            let reader = ArchiveReader(
                narration: narration,
                defaults: defaults,
                presentPrintCopy: { try recorder.present($0, title: $1) },
                presentPrintError: { recorder.presentError($0) }
            )
            await reader.open(backupURL).value
            let archive = try #require(reader.archive)
            let noteA = try #require(reader.results.first { $0.title == "Note A" })
            let noteB = try #require(reader.results.first { $0.title == "Note B" })
            #expect(reader.selection == noteA.id)

            reader.toggleNarration(archiveID: archive.id, entryID: noteA.id)
            #expect(narration.phase == .reading)
            #expect(engine.stops == 0)

            let unselectedPrint = reader.printEntry(noteB)
            #expect(narration.phase == .idle)
            #expect(engine.stops == 1)
            #expect(reader.selection == noteA.id)
            await unselectedPrint.value

            #expect(reader.selection == noteA.id)
            #expect(recorder.presented.count == 1)
            #expect(recorder.presented.first?.title == "Note B")
            #expect(recorder.presented.first?.copy.pageCount == 1)
            #expect(recorder.presentedErrors.isEmpty)
            #expect(reader.printTask == nil)

            let oversized = Archive.Entry(
                id: 99,
                title: "Oversized Note",
                date: nil,
                transcript: String(repeating: "z", count: 131_073),
                actions: []
            )
            await reader.printEntry(oversized).value
            #expect(recorder.presented.count == 1)
            #expect(recorder.presentedErrors.count == 1)
            #expect((recorder.presentedErrors.first as? ReadingCopy.Issue) == .tooLarge)
            #expect(reader.printTask == nil)
            reader.close()

            // 2. Failed replacement open preserves archive, selection, search, AND active print.
            let harness = PrintTestHarness()
            let resilientReader = ArchiveReader(
                defaults: defaults,
                renderPrintCopy: { try await harness.render($0) },
                presentPrintCopy: { try harness.present($0, title: $1) },
                presentPrintError: { harness.presentError($0) }
            )
            await resilientReader.open(backupURL).value
            let originalArchiveID = try #require(resilientReader.archive?.id)
            let activeNote = try #require(resilientReader.results.first { $0.title == "Note A" })
            resilientReader.search = "Selected"
            await resilientReader.searchTask?.value
            #expect(resilientReader.selection == activeNote.id)

            let activePrint = resilientReader.printEntry(activeNote)
            let pending = await harness.nextPendingRender()
            await resilientReader.open(invalidURL).value

            #expect(resilientReader.error != nil)
            #expect(resilientReader.archive?.id == originalArchiveID)
            #expect(resilientReader.selection == activeNote.id)
            #expect(resilientReader.search == "Selected")
            #expect(harness.cancellations.total == 0)
            #expect(resilientReader.printTask != nil)

            pending.succeed()
            await activePrint.value
            #expect(harness.presented.map(\.title) == ["Note A"])
            #expect(harness.presentedErrors.isEmpty)
            #expect(resilientReader.printTask == nil)
            resilientReader.close()
        }
    }

    @MainActor @Test func readingCopyPrintEntryHonorsDirectCancellationTicketAndPresentFailureGuards() async {
        let entry = Archive.Entry(id: 50, title: "Direct Guard", date: nil, transcript: "Body", actions: [])

        // 1. Stale generation ticket suppresses both success and error even without Task cancellation.
        let ticketHarness = PrintTestHarness()
        ticketHarness.isCurrent = true
        let staleSuccessTask = ReadingCopy.printEntry(
            entry,
            isCurrent: { ticketHarness.isCurrent },
            render: { try await ticketHarness.render($0) },
            present: { try ticketHarness.present($0, title: $1) },
            presentError: { ticketHarness.presentError($0) }
        )
        let pendingSuccess = await ticketHarness.nextPendingRender()
        ticketHarness.isCurrent = false
        pendingSuccess.succeed()
        await staleSuccessTask.value
        #expect(ticketHarness.presented.isEmpty)
        #expect(ticketHarness.presentedErrors.isEmpty)

        ticketHarness.isCurrent = true
        let staleErrorTask = ReadingCopy.printEntry(
            entry,
            isCurrent: { ticketHarness.isCurrent },
            render: { try await ticketHarness.render($0) },
            present: { try ticketHarness.present($0, title: $1) },
            presentError: { ticketHarness.presentError($0) }
        )
        let pendingError = await ticketHarness.nextPendingRender()
        ticketHarness.isCurrent = false
        pendingError.fail(with: ReadingCopy.Issue.tooLarge)
        await staleErrorTask.value
        #expect(ticketHarness.presented.isEmpty)
        #expect(ticketHarness.presentedErrors.isEmpty)

        // 2. Direct Task cancellation suppresses both success and error even when ticket stays current.
        let cancelHarness = PrintTestHarness()
        let cancelledSuccessTask = ReadingCopy.printEntry(
            entry,
            isCurrent: { true },
            render: { try await cancelHarness.render($0) },
            present: { try cancelHarness.present($0, title: $1) },
            presentError: { cancelHarness.presentError($0) }
        )
        let pendingCancelledSuccess = await cancelHarness.nextPendingRender()
        cancelledSuccessTask.cancel()
        #expect(cancelHarness.cancellations.count(for: entry.id) == 1)
        pendingCancelledSuccess.succeed()
        await cancelledSuccessTask.value
        #expect(cancelHarness.presented.isEmpty)
        #expect(cancelHarness.presentedErrors.isEmpty)

        let cancelledErrorTask = ReadingCopy.printEntry(
            entry,
            isCurrent: { true },
            render: { try await cancelHarness.render($0) },
            present: { try cancelHarness.present($0, title: $1) },
            presentError: { cancelHarness.presentError($0) }
        )
        let pendingCancelledError = await cancelHarness.nextPendingRender()
        cancelledErrorTask.cancel()
        #expect(cancelHarness.cancellations.count(for: entry.id) == 2)
        pendingCancelledError.fail(with: ReadingCopy.Issue.layout)
        await cancelledErrorTask.value
        #expect(cancelHarness.presented.isEmpty)
        #expect(cancelHarness.presentedErrors.isEmpty)

        // 3. When presentation throws while active and uncancelled, presentError receives the error once.
        let presentFailHarness = PrintTestHarness()
        let presentFailTask = ReadingCopy.printEntry(
            entry,
            isCurrent: { true },
            render: { _ in ReadingCopy(data: Data("%PDF-1.4\n".utf8), pageCount: 1) },
            present: { _, _ in throw ReadingCopy.Issue.layout },
            presentError: { presentFailHarness.presentError($0) }
        )
        await presentFailTask.value
        #expect(presentFailHarness.presentedErrors.count == 1)
        #expect((presentFailHarness.presentedErrors.first as? ReadingCopy.Issue) == .layout)
    }
}
