import Foundation
import Testing
@testable import MeekerCore

struct CaptureAttachmentIntentTests {
    @Test func slideDeckPromptsResolveToSlidesWithOptions() {
        let basic = CaptureAttachmentIntent.parse("create a slide deck based on this pdf")
        #expect(basic.artifact == .slides)
        #expect(basic.requestedArtifactKind == .slides)
        #expect(basic.instructions == "create a slide deck based on this pdf")
        #expect(basic.slideCount == nil)
        #expect(basic.slideDeckMode == nil)
        #expect(basic.composerBadgeLabel == "New project · Google Slides")

        let counted = CaptureAttachmentIntent.parse("Make a 10-slide keynote deck from these PDFs")
        #expect(counted.artifact == .slides)
        #expect(counted.slideCount == 10)
        #expect(counted.slideDeckMode == .keynote)
        #expect(counted.composerBadgeLabel == "New project · 10-slide deck")

        let spelled = CaptureAttachmentIntent.parse("Build six executive slides based on this research paper")
        #expect(spelled.artifact == .slides)
        #expect(spelled.slideCount == 6)
        #expect(spelled.slideDeckMode == .executive)

        let polite = CaptureAttachmentIntent.parse("Can you create a slide deck based on this pdf?")
        #expect(polite.artifact == .slides)

        let shorthand = CaptureAttachmentIntent.parse("slide deck")
        #expect(shorthand.artifact == .slides)

        let definiteArticle = CaptureAttachmentIntent.parse("Create the slide deck for the leadership review")
        #expect(definiteArticle.artifact == .slides)

        let summarizeIntoSlides = CaptureAttachmentIntent.parse("Summarize this pdf into a 12 executive slides deck")
        #expect(summarizeIntoSlides.artifact == .slides)
        #expect(summarizeIntoSlides.slideCount == 12)
        #expect(summarizeIntoSlides.slideDeckMode == .executive)
    }

    @Test func sourceFormatNeverShadowsTargetArtifact() {
        #expect(CaptureAttachmentIntent.parse("Create a slide deck based on this research report pdf").artifact == .slides)
        #expect(CaptureAttachmentIntent.parse("Create a slide deck from the white paper").artifact == .slides)
        #expect(CaptureAttachmentIntent.parse("Make an infographic from this slide deck").artifact == .infographic)
        #expect(CaptureAttachmentIntent.parse("Build a study deck from these lecture slides").artifact == .studyDeck)
        #expect(CaptureAttachmentIntent.parse("Turn this slide deck into a podcast").artifact == .audio)
        #expect(CaptureAttachmentIntent.parse("Turn this report into a 12-slide presentation").artifact == .slides)
        #expect(CaptureAttachmentIntent.parse("Based on this pdf, create a slide deck").artifact == .slides)
    }

    @Test func allStudioArtifactTypesAreRecognized() {
        let whitePaper = CaptureAttachmentIntent.parse("Write a white paper based on this pdf")
        #expect(whitePaper.artifact == .whitePaper)
        #expect(whitePaper.requestedArtifactKind == .whitepaper)

        let studyDeck = CaptureAttachmentIntent.parse("Make flashcards from these pdfs")
        #expect(studyDeck.artifact == .studyDeck)
        #expect(studyDeck.requestedArtifactKind == .studyDeck)

        let quizMe = CaptureAttachmentIntent.parse("Quiz me on this pdf")
        #expect(quizMe.artifact == .studyDeck)

        let tutorial = CaptureAttachmentIntent.parse("Create a step-by-step tutorial from this pdf")
        #expect(tutorial.artifact == .tutorial)
        #expect(tutorial.requestedArtifactKind == .tutorial)

        let tutorMe = CaptureAttachmentIntent.parse("Tutor me on this pdf")
        #expect(tutorMe.artifact == .tutorial)

        let video = CaptureAttachmentIntent.parse("Turn this pdf into a vertical explainer video")
        #expect(video.artifact == .video)
        #expect(video.videoAspectRatio == .portrait)

        let cinematic = CaptureAttachmentIntent.parse("Create a cinematic video overview from this pdf")
        #expect(cinematic.artifact == .video)
        #expect(cinematic.videoMode == .cinematic)

        let story = CaptureAttachmentIntent.parse("Make an interactive 2.5D parallax story from this pdf")
        #expect(story.artifact == .parallaxStory)
        #expect(story.requestedArtifactKind == .parallaxStory)

        let infographic = CaptureAttachmentIntent.parse("Create a landscape infographic based on this pdf")
        #expect(infographic.artifact == .infographic)
        #expect(infographic.infographicOrientation == .landscape)

        let podcast = CaptureAttachmentIntent.parse("Turn this pdf into a podcast")
        #expect(podcast.artifact == .audio)
        #expect(podcast.audioFormat == .podcast)

        let immersive = CaptureAttachmentIntent.parse("Make an immersive podcast from these pdfs")
        #expect(immersive.artifact == .audio)
        #expect(immersive.audioFormat == .immersive)

        let audiobook = CaptureAttachmentIntent.parse("Narrate this pdf as an audiobook")
        #expect(audiobook.artifact == .audio)
        #expect(audiobook.audioFormat == .audiobook)

        let sheet = CaptureAttachmentIntent.parse("Extract these tables into a Google Sheet")
        #expect(sheet.artifact == .googleSheet)
        #expect(sheet.requestedArtifactKind == .sheet)

        let doc = CaptureAttachmentIntent.parse("Export this pdf to a Google Doc")
        #expect(doc.artifact == .googleDoc)
        #expect(doc.requestedArtifactKind == nil)
    }

    @Test func questionsSummariesAndEmptyPromptsCreateProjectWithoutAutoArtifact() {
        #expect(CaptureAttachmentIntent.parse("").artifact == nil)
        #expect(CaptureAttachmentIntent.parse("   ").instructions == nil)
        #expect(CaptureAttachmentIntent.parse("Summarize this pdf").artifact == nil)
        #expect(CaptureAttachmentIntent.parse("Summarize this white paper").artifact == nil)
        #expect(CaptureAttachmentIntent.parse("Explain this slide deck").artifact == nil)
        #expect(CaptureAttachmentIntent.parse("What does this pdf say about slide decks?").artifact == nil)
        #expect(CaptureAttachmentIntent.parse("How do I create a slide deck from this?").artifact == nil)
        #expect(CaptureAttachmentIntent.parse("Can I turn this report into a video?").artifact == nil)

        let summarize = CaptureAttachmentIntent.parse("Summarize this pdf for Monday's review")
        #expect(summarize.artifact == nil)
        #expect(summarize.instructions == "Summarize this pdf for Monday's review")
        #expect(summarize.composerBadgeLabel == "New project")
    }

    @Test func transcriptFormattingAnchorsProjectItemInCaptureExchange() {
        let turn = CaptureAttachmentIntent.formatTurnTranscript(
            prompt: "create a slide deck based on this pdf",
            fileNames: ["Q4-Strategy.pdf", "Appendix.pdf"]
        )
        #expect(turn == "create a slide deck based on this pdf\nAttached: Q4-Strategy.pdf, Appendix.pdf")

        let noPromptTurn = CaptureAttachmentIntent.formatTurnTranscript(
            prompt: "   ",
            fileNames: ["Q4-Strategy.pdf"]
        )
        #expect(noPromptTurn == "Attached Q4-Strategy.pdf")

        let projectItem = ActionItem(
            id: "act_src_1",
            sessionId: "src_1",
            kind: .searchQuery,
            title: "Q4 Strategy Outlook",
            status: .completed,
            sourceText: "Q4-Strategy.pdf",
            requestedArtifact: .slides
        )
        let exchanges = CaptureExchange.group(
            text: "Earlier note.\n\n\(turn)",
            actions: [projectItem],
            answered: [turn]
        )
        #expect(exchanges.count == 2)
        #expect(exchanges[0].items.isEmpty)
        #expect(exchanges[1].items.map(\.id) == ["act_src_1"])
    }

    @Test func stagedAttachmentLoaderValidatesPDFsTextAndLimits() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-capture-attach-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        // 1. Valid PDF
        let pdfURL = tempDir.appendingPathComponent("Quarterly Report.pdf")
        let validPDFData = Data("%PDF-1.7\n1 0 obj\n<<>>\nendobj\n".utf8)
        try validPDFData.write(to: pdfURL)

        let pdf = try CaptureStagedAttachmentLoader.load(from: pdfURL)
        #expect(pdf.kind == .pdf)
        #expect(pdf.fileName == "Quarterly Report.pdf")
        #expect(pdf.mimeType == "application/pdf")
        #expect(pdf.byteSize == validPDFData.count)
        let payload = pdf.apiPayload
        #expect(payload.kind == .pdf)
        #expect(payload.dataBase64 == validPDFData.base64EncodedString())
        #expect(payload.text == nil)

        // 2. Bogus non-PDF renamed to .pdf is rejected cleanly
        let bogusPDFURL = tempDir.appendingPathComponent("fake.pdf")
        try Data("not a real pdf".utf8).write(to: bogusPDFURL)
        #expect(throws: CaptureAttachmentValidationError.invalidPDF(fileName: "fake.pdf")) {
            _ = try CaptureStagedAttachmentLoader.load(from: bogusPDFURL)
        }

        // 3. Empty file is rejected
        let emptyURL = tempDir.appendingPathComponent("empty.pdf")
        try Data().write(to: emptyURL)
        #expect(throws: CaptureAttachmentValidationError.emptyFile(fileName: "empty.pdf")) {
            _ = try CaptureStagedAttachmentLoader.load(from: emptyURL)
        }

        // 4. Unsupported archive extension is rejected
        let zipURL = tempDir.appendingPathComponent("bundle.zip")
        try Data([0x50, 0x4B, 0x03, 0x04]).write(to: zipURL)
        #expect(throws: CaptureAttachmentValidationError.unsupportedFileType(fileName: "bundle.zip")) {
            _ = try CaptureStagedAttachmentLoader.load(from: zipURL)
        }

        // 5. Directory is rejected
        let subDir = tempDir.appendingPathComponent("SlidesFolder", isDirectory: true)
        try FileManager.default.createDirectory(at: subDir, withIntermediateDirectories: true)
        #expect(throws: CaptureAttachmentValidationError.directoryNotSupported(fileName: "SlidesFolder")) {
            _ = try CaptureStagedAttachmentLoader.load(from: subDir)
        }

        // 6. Markdown file decodes UTF-8 inline payload
        let mdURL = tempDir.appendingPathComponent("notes.md")
        try Data("# Heading\n- Point 1".utf8).write(to: mdURL)
        let md = try CaptureStagedAttachmentLoader.load(from: mdURL)
        #expect(md.kind == .markdown)
        #expect(md.apiPayload.text == "# Heading\n- Point 1")
        #expect(md.apiPayload.dataBase64 == nil)

        // 7. Deduplication and attachment cap enforcement
        let pdfDuplicate = try CaptureStagedAttachmentLoader.load(from: pdfURL)
        var extras: [CaptureStagedAttachment] = [pdfDuplicate]
        for idx in 1...7 {
            let extraData = Data("%PDF-1.7\n% file \(idx)\n".utf8)
            let extra = try CaptureStagedAttachmentLoader.build(
                data: extraData,
                fileName: "doc-\(idx).pdf",
                kind: .pdf,
                mimeType: "application/pdf",
                isTextBased: false
            )
            extras.append(extra)
        }
        let merged = CaptureStagedAttachmentLoader.merge(existing: [pdf], incoming: extras)
        #expect(merged.merged.count == CaptureStagedAttachment.maxAttachments)
        #expect(merged.addedCount == CaptureStagedAttachment.maxAttachments - 1)
        #expect(merged.skippedDuplicates == 1)
        #expect(merged.droppedForCap == 2)
    }

    @Test func studyDeckGenerationCountsAsActiveBackgroundJob() {
        let item = ActionItem(
            id: "act_deck_1",
            sessionId: "sess_1",
            kind: .searchQuery,
            title: "Cell Biology Notes",
            status: .completed,
            studyDeckStatus: WhitePaperStudyDeckStatus.generating.rawValue
        )
        #expect(item.isGeneratingStudyDeck)
        #expect(item.isAnyBackgroundJobActive)
    }

    @Test func documentStudioTemplatesAndV3CaptureChatRouting() {
        let memo = CaptureAttachmentIntent.parse("Draft an executive memo based on this pdf")
        #expect(memo.artifact == .googleDoc)
        #expect(memo.documentTemplate == .executiveMemo)
        #expect(memo.composerBadgeLabel == "New project · Executive Memo")

        let prd = CaptureAttachmentIntent.parse("Write a PRD from these pdfs")
        #expect(prd.artifact == .googleDoc)
        #expect(prd.documentTemplate == .prdRfc)

        let lab = CaptureAttachmentIntent.parse("Create a lab report based on this pdf")
        #expect(lab.artifact == .googleDoc)
        #expect(lab.documentTemplate == .labReport)

        let lit = CaptureAttachmentIntent.parse("Build a literature review from these pdfs")
        #expect(lit.artifact == .googleDoc)
        #expect(lit.documentTemplate == .literatureReview)

        // Text-only Capture prompts for all 4 v3.0.0 studios route to action planner (nil),
        // never getting hijacked by math ("matrix") or visual ("graph").
        #expect(CaptureIntent.directAssistantMode("Create a decision matrix comparing EVs") == nil)
        #expect(CaptureIntent.directAssistantMode("Build a knowledge map of thermodynamics") == nil)
        #expect(CaptureIntent.directAssistantMode("Create a concept graph for cell biology") == nil)
        #expect(CaptureIntent.directAssistantMode("Make a practice exam for organic chemistry") == nil)
        #expect(CaptureIntent.directAssistantMode("Build an interactive explainer for supply and demand") == nil)
        #expect(CaptureIntent.directAssistantMode("Make flashcards for polyatomic ions") == nil)
    }

    @Test func sourceReferringPrepositionsParticiplesAndLabReportsDoNotAddSpuriousArtifacts() {
        #expect(CaptureAttachmentIntent.parse("Create a slide deck for my report").artifacts == [.slides])
        #expect(CaptureAttachmentIntent.parse("Create a slide deck for the white paper").artifacts == [.slides])
        #expect(CaptureAttachmentIntent.parse("Create flashcards for my lecture slides").artifacts == [.studyDeck])
        #expect(CaptureAttachmentIntent.parse("Create a practice exam covering my lecture slides").artifacts == [.practiceExam])
        #expect(CaptureAttachmentIntent.parse("Make an infographic summarizing my research report").artifacts == [.infographic])
        #expect(CaptureAttachmentIntent.parse("Build a study guide reviewing our paper").artifacts == [.tutorial])
        #expect(CaptureAttachmentIntent.parse("Make a video explaining the report").artifacts == [.video])
        #expect(CaptureAttachmentIntent.parse("Create a podcast on my paper").artifacts == [.audio])
        #expect(CaptureAttachmentIntent.parse("Create a decision matrix for the report").artifacts == [.decisionMatrix])
        #expect(CaptureAttachmentIntent.parse("Create a slide deck with my report").artifacts == [.slides])
        #expect(CaptureAttachmentIntent.parse("Create a knowledge map covering the course slides").artifacts == [.knowledgeMap])
        #expect(CaptureAttachmentIntent.parse("Create a tutorial for my lab report").artifacts == [.tutorial])
        #expect(CaptureAttachmentIntent.parse("Create a slide deck from this lab report").artifacts == [.slides])
        #expect(CaptureAttachmentIntent.parse("Create a slide deck for this lab report").artifacts == [.slides])

        let memo = CaptureAttachmentIntent.parse("Draft an executive memo summarizing our report")
        #expect(memo.artifacts == [.googleDoc])
        #expect(memo.documentTemplate == .executiveMemo)

        // Additional prepositions and participles stripped when anchored to the/my/our
        #expect(CaptureAttachmentIntent.parse("Create flashcards over my lecture slides").artifacts == [.studyDeck])
        #expect(CaptureAttachmentIntent.parse("Make an infographic summarising my research report").artifacts == [.infographic])
        #expect(CaptureAttachmentIntent.parse("Create a decision matrix analyzing the report").artifacts == [.decisionMatrix])
        #expect(CaptureAttachmentIntent.parse("Create a decision matrix analysing our paper").artifacts == [.decisionMatrix])
        #expect(CaptureAttachmentIntent.parse("Create a slide deck outlining my report").artifacts == [.slides])
        #expect(CaptureAttachmentIntent.parse("Make a video highlighting the white paper").artifacts == [.video])
        #expect(CaptureAttachmentIntent.parse("Create a podcast distilling our research report").artifacts == [.audio])
        #expect(CaptureAttachmentIntent.parse("Build a study guide recapping the course slides").artifacts == [.tutorial])
    }

    @Test func multiArtifactPromptsStripSourceReferencesWhilePreservingExplicitArtifacts() {
        #expect(
            CaptureAttachmentIntent.parse("Create a slide deck and a podcast summarizing my white paper").artifacts
                == [.slides, .audio]
        )
        #expect(
            CaptureAttachmentIntent.parse("Create a slide deck covering the report and a podcast").artifacts
                == [.slides, .audio]
        )

        let labFromPaper = CaptureAttachmentIntent.parse("Create a lab report for my research paper")
        #expect(labFromPaper.artifacts == [.googleDoc])
        #expect(labFromPaper.documentTemplate == .labReport)

        #expect(
            CaptureAttachmentIntent.parse("Create a slide deck and a white paper from this pdf").artifacts
                == [.slides, .whitePaper]
        )

        let studyAndLab = CaptureAttachmentIntent.parse("Create a study deck and a lab report from these notes")
        #expect(studyAndLab.artifacts == [.studyDeck, .googleDoc])
        #expect(studyAndLab.documentTemplate == .labReport)

        #expect(
            CaptureAttachmentIntent.parse("Create a slide deck and a practice exam from this lab report").artifacts
                == [.slides, .practiceExam]
        )
        #expect(
            CaptureAttachmentIntent.parse("Write a white paper and a slide deck").artifacts
                == [.whitePaper, .slides]
        )
        #expect(
            CaptureAttachmentIntent.parse("Create the slide deck for the leadership review").artifacts
                == [.slides]
        )
    }
}
