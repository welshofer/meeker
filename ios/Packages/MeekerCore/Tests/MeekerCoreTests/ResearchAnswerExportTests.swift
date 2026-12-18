import Testing
@testable import MeekerCore

struct ResearchAnswerExportTests {
    @Test func contentsCountsAndConversationAgree() {
        let items = [
            ActionItem(kind: .searchQuery, title: "Detail", status: .completed,
                       condensedAnswer: " \n ", detailedAnswer: "  Evidence from the longer report.  "),
            ActionItem(kind: .searchQuery, title: "Blank", status: .completed, condensedAnswer: " \t", detailedAnswer: "\n"),
            ActionItem(kind: .searchQuery, title: "Both", status: .completed, condensedAnswer: " Short ", detailedAnswer: "More evidence"),
            ActionItem(kind: .searchQuery, title: "Hidden", status: .dismissed, detailedAnswer: "Deleted")
        ]
        let library = ResearchMarkdownHTMLConverter.formatResearchCompendium(items: items)
        #expect(library.contains("3 topics · 2 answered"))
        #expect(library.contains("**Detail** (Answered)"))
        #expect(library.contains("**Blank** (Pending)"))
        #expect(library.contains("**Both** (Answered)"))
        #expect(library.contains("More evidence"))
        let session = MarkdownExporter.formatSession(title: "Notes", transcript: "", actionItems: items)
        #expect(session.contains("**Detail**: Evidence from the longer report."))
        #expect(session.contains("**Both**: Short"))
        #expect(!session.contains("More evidence"))
        #expect(!session.contains("**Blank**:"))
        #expect(!session.contains("Hidden") && !library.contains("Hidden"))
    }

    @Test func fallbackIsBriefAndFullReportIsPreserved() {
        let body = String(repeating: "detail ", count: 100) + "End of evidence"
        let item = ActionItem(kind: .searchQuery, title: "Long", status: .completed, detailedAnswer: body)
        let note = MarkdownExporter.formatSession(title: "Notes", transcript: "", actionItems: [item])
        #expect(note.contains("detail"))
        #expect(!note.contains("End of evidence"))
        #expect(ResearchMarkdownHTMLConverter.formatResearchCompendium(items: [item]).contains(body))
    }
}
