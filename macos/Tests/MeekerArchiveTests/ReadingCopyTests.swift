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
}
