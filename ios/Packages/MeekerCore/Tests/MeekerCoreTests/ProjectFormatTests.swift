import Testing
@testable import MeekerCore

struct ProjectFormatTests {
    @Test func explicitDestinationWinsOverSourceAndLaterReferences() {
        #expect(ProjectFormat("Turn this report into a video").target == .video)
        #expect(ProjectFormat("Turn these slides into a podcast").target == .audio)
        #expect(ProjectFormat("Convert this report INTO a short film using the slides").target == .video)
        let deck = ProjectFormat("Turn this report into ten slides")
        #expect(deck.target == .slides)
        #expect(Array(deck.words.suffix(2)) == ["ten", "slides"])
        #expect(!deck.isRevision)
    }

    @Test func questionsStayLocalAndSingleFormatsStillWork() {
        #expect(ProjectFormat("How do I convert this report into a video?").target == nil)
        #expect(ProjectFormat("Can I turn this report into a video?").target == nil)
        #expect(ProjectFormat("Can you turn this report into a video?").target == .video)
        #expect(ProjectFormat("Can this report be turned into ten slides?").target == nil)
        #expect(ProjectFormat("What does this video say about the report?").target == nil)
        #expect(ProjectFormat("Create an immersive podcast from my report").target == .audio)
        #expect(ProjectFormat("Make a poster").target == .infographic)
        #expect(ProjectFormat("Write a report").target == .whitePaper)
        #expect(ProjectFormat("Revise slide 3").isRevision)
        #expect(ProjectFormat("Revise slide 3").target == .slides)
    }
}
