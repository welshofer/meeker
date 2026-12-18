import Testing
@testable import MeekerCore

struct ProjectIdentifierTests {
    private func search(_ prompt: String) -> ProjectPassageSearch {
        ProjectPassageSearch(keywords: ProjectPassageSearch.keywords(in: prompt))
    }

    @Test func shortTermsFindOnlyIndependentTokens() {
        for term in ["GDP", "AI", "Q3", "EBV"] {
            var query = search("What about \(term)?")
            for index in 1...4 {
                query.include("They said sample\(term)extra and \(term)2 in item \(index).", source: "Noise")
            }
            let line = "The report explains (\(term.lowercased())) here."
            query.include(line, source: "Findings")
            #expect(query.results == ["Findings\n" + line])
        }
    }

    @Test func skipInternalHitsAndKeepTheRightExcerpt() throws {
        var query = search("AI")
        let line = "They said " + String(repeating: "study ", count: 110) + "AI research."
        query.include(line, source: "Notes")
        let match = try #require(query.results.first)
        #expect(match.contains("AI research."))
        #expect(!match.contains("said"))
        var absent = search("q3")
        absent.include("The launch moved to Q4 of the following year.", source: "Dates")
        #expect(absent.results.isEmpty)
    }

    @Test func summaryQueriesStillReturnTheOpeningPassage() {
        var query = search("WHAT IS THE SUMMARY?")
        let opening = "A detailed opening passage about tides."
        query.include(opening, source: "Brief")
        #expect(query.results == ["Brief\n" + opening])
    }
}
