import Foundation
import Testing
@testable import MeekerCore

struct DraftInsertionTests {
    @Test func appendsInOrderWithoutResubmittingOrTrimmingTheDraft() throws {
        let link = try #require(URL(string: "https://example.org/notes?day=2#key"))
        let items = [DraftInsertion(text: "  \n"), .init(text: "Zoë\n🍊"), .init(link: link)]
        #expect(DraftInsertion.appending(items, to: "List  \n") == "List  \nZoë\n🍊\nhttps://example.org/notes?day=2#key")
        #expect(DraftInsertion.appending([.init(text: "Next")], to: "First") == "First\nNext")
    }

    @Test func rejectsFilesAndUnsupportedURLRepresentations() throws {
        let custom = try #require(URL(string: "meeker://capture?autostart=true"))
        let items: [DraftInsertion] = [.init(link: custom), .init(link: URL(fileURLWithPath: "/tmp/example")),
                                       .init(text: " file:///tmp/example"), .init(text: " \t")]
        #expect(DraftInsertion.appending(items, to: "Keep this") == nil)
        #expect(DraftInsertion.appending([], to: "") == nil)
    }
}
