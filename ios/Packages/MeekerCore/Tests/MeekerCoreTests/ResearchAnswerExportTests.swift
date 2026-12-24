import Foundation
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

    @Test func pdfDocumentBuilderPreparesAllFormatsOffMainActorAndRejectsBlankInputs() async throws {
        // Negative controls: blank/whitespace content throws .emptyContent instead of building stub HTML.
        let emptyBrief = ActionItem(kind: .searchQuery, title: "Blank", status: .completed, condensedAnswer: "  \n", detailedAnswer: "\t")
        #expect(throws: ResearchPDFDocumentError.emptyContent) {
            _ = try ResearchPDFDocumentBuilder.prepareBriefHTML(for: emptyBrief)
        }
        let emptyPaper = WhitePaperReport(id: "wp_empty", actionItemId: "act_empty", query: "empty", title: "Empty", markdown: "   \n ")
        #expect(throws: ResearchPDFDocumentError.emptyContent) {
            _ = try ResearchPDFDocumentBuilder.prepareWhitePaperHTML(report: emptyPaper, assetsByFileName: [:], style: .editorial)
        }
        #expect(throws: ResearchPDFDocumentError.emptyContent) {
            _ = try ResearchPDFDocumentBuilder.prepareSessionHTML(
                title: "Blank Session",
                transcript: "   ",
                liveSummary: "\n",
                ideasSummary: "\t",
                actionItems: [],
                capturedAt: Date()
            )
        }
        #expect(throws: ResearchPDFDocumentError.emptyContent) {
            _ = try ResearchPDFDocumentBuilder.prepareMarkdownHTML(
                kicker: "Meeting",
                title: "Empty Minutes",
                subtitle: "",
                markdownBody: "  \n\t "
            )
        }

        // Positive paths run cleanly on a detached background executor (Sendable) and produce expected metadata + HTML.
        let briefItem = ActionItem(
            kind: .searchQuery,
            title: "Apple Silicon Neural Engine",
            status: .completed,
            condensedAnswer: "High-efficiency on-device inference.",
            detailedAnswer: "## Architecture\n\nUnified memory accelerates Vision and Speech pipelines."
        )
        let report = WhitePaperReport(
            id: "wp_1",
            actionItemId: "act_1",
            query: "Q4 Platform Strategy",
            title: "Q4 Platform Strategy",
            markdown: "## Executive Summary\n\nSolid growth across iOS and macOS.\n\n![Architecture](arch.png)",
            assets: [
                WhitePaperAsset(
                    id: "a1",
                    kind: .diagram,
                    title: "Architecture",
                    caption: "System overview",
                    fileName: "arch.png",
                    mimeType: "image/png"
                ),
            ]
        )
        let pngPayload = WhitePaperAssetPayload(mimeType: "image/png", data: Data([0x89, 0x50, 0x4E, 0x47]))
        let referenceDate = try #require(DateFormatting.parseISO("2026-12-24T12:00:00Z"))
        let session = MeekerSession(
            id: "s1",
            userId: "u1",
            title: "Weekly Sync",
            rawText: "Reviewed milestones and TestFlight readiness.",
            updatedAt: "2026-12-24T10:00:00Z"
        )

        let prepared = try await Task.detached(priority: .userInitiated) {
            let brief = try ResearchPDFDocumentBuilder.prepareBriefHTML(for: briefItem, style: .editorial)
            let paper = try ResearchPDFDocumentBuilder.prepareWhitePaperHTML(
                report: report,
                assetsByFileName: ["arch.png": pngPayload],
                style: .consulting
            )
            let sessionDoc = try ResearchPDFDocumentBuilder.prepareSessionHTML(
                title: "",
                transcript: "Spoken notes from product review.",
                liveSummary: "",
                ideasSummary: "",
                actionItems: [briefItem],
                capturedAt: referenceDate
            )
            let digest = try ResearchPDFDocumentBuilder.prepareWeeklyDigestHTML(
                sessions: [session],
                actionItems: [briefItem],
                referenceDate: referenceDate
            )
            return (brief, paper, sessionDoc, digest)
        }.value

        #expect(prepared.0.headerLabel == "MEEKER RESEARCH BRIEF")
        #expect(prepared.0.filename.hasSuffix(".pdf"))
        #expect(prepared.0.html.contains("Apple Silicon Neural Engine"))

        #expect(prepared.1.headerLabel == "MEEKER WHITE PAPER")
        #expect(prepared.1.html.contains("data:image/png;base64,"))

        #expect(prepared.2.documentTitle == "Meeker Voice Session")
        #expect(prepared.2.headerLabel == "MEEKER VOICE SESSION")

        #expect(prepared.3.headerLabel == "MEEKER WEEKLY DIGEST")
        #expect(prepared.3.documentTitle.contains("2026-12-24"))
        #expect(ResearchPDFDocumentBuilder.suggestedBundleZipFilename(for: "Q4 Platform Strategy").hasSuffix("-whitepaper.zip"))
    }

    @Test("Standalone HTML comment source markers stay hidden across HTML and section splitters without dropping prose or fenced comments")
    func hidesStandaloneHTMLCommentMarkersInPDFHTML() {
        let md = """
        ## Attached Source: Architecture Notes
        <!-- meeker-source:src_hidden_pdf_1 -->

        Visible source paragraph with real evidence.

        <!-- a --> Preserved inline prose <!-- b -->

        ```html
        <!-- preserved-fenced-comment -->
        ```
        """
        let html = ResearchMarkdownHTMLConverter.renderMarkdownBlocks(md)
        #expect(html.contains("Visible source paragraph with real evidence."))
        #expect(!html.contains("meeker-source:src_hidden_pdf_1"))
        #expect(html.contains("Preserved inline prose"))
        #expect(html.contains("preserved-fenced-comment"))

        let sections = ResearchMarkdownHTMLConverter.splitSections(md)
        #expect(sections.count == 1)
        let sectionMd = sections[0].markdown
        #expect(!sectionMd.contains("meeker-source:src_hidden_pdf_1"))
        #expect(sectionMd.contains("Preserved inline prose"))
        #expect(sectionMd.contains("preserved-fenced-comment"))

        let blocks = ResearchMarkdownHTMLConverter.splitSectionContentBlocks(md, assets: [], sectionId: "sec-0")
        let combinedBlocks = blocks.compactMap { block -> String? in
            if case .markdown(_, let text) = block { return text }
            return nil
        }.joined(separator: "\n")
        #expect(!combinedBlocks.contains("meeker-source:src_hidden_pdf_1"))
        #expect(combinedBlocks.contains("Preserved inline prose"))
        #expect(combinedBlocks.contains("preserved-fenced-comment"))
    }
}
