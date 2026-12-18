import Testing
@testable import MeekerCore

struct ProjectDirectionTests {
    @Test func explicitTargetWinsOverCompetingSourceNames() {
        #expect(ProjectFormat("Convert these slides to a video").target == .video)
        #expect(ProjectFormat("I want to convert my report to a short film using the slides").target == .video)
        #expect(ProjectFormat("Transform the deck to an immersive podcast").target == .audio)
        #expect(ProjectFormat("Make a report from my slides").target == .whitePaper)
        #expect(ProjectFormat("Create a video from the PDF report").target == .video)
        #expect(ProjectFormat("From this deck, write a document").target == .googleDoc)
        #expect(ProjectFormat("Turn my report into a poster from the slides").target == .infographic)
        let proposal = ProjectFormat("Convert this document to ten slides from the brief")
        #expect(proposal.target == .slides)
        #expect(proposal.words.contains("ten"))
    }

    @Test func questionsAndOtherPrepositionsKeepTheirMeaning() {
        #expect(ProjectFormat("How do I convert slides to a podcast?").target == nil)
        #expect(ProjectFormat("Could I make a video from this report?").target == nil)
        #expect(ProjectFormat("Can you convert these slides to an audio brief?").target == .audio)
        #expect(ProjectFormat("Update the deck to mention the report").target == .slides)
        #expect(ProjectFormat("Revise a slide from the video").isRevision)
        #expect(ProjectFormat("Make a poster").target == .infographic)
    }
}
