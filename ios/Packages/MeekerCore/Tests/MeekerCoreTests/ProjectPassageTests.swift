import Testing
@testable import MeekerCore

struct ProjectPassageTests {
    @Test func boundedRankingKeepsLateMatchesAndStableTies() {
        for _ in 0..<2 {
            var search = ProjectPassageSearch(keywords: ["tides", "glacier"])
            var peak = 0
            for index in 0..<2000 {
                search.include("The tides changed at sample \(index)", source: "Report")
                peak = max(peak, search.results.count)
            }
            search.include(String(repeating: "z", count: 600) + " tides glacier", source: "Field notes")
            let results = search.results
            #expect(peak == 3)
            #expect(results.count == 3)
            #expect(results.first?.hasPrefix("Field notes\n…") == true)
            #expect(results.first?.hasSuffix("tides glacier") == true)
            #expect(Array(results.dropFirst()) == ["Report\nThe tides changed at sample 0", "Report\nThe tides changed at sample 1"])
        }
    }

    @Test func shortResultsPreserveOrderAndSourceAndIgnoreMarkup() {
        let one = "The tides are changing this year."
        let two = "The glacier affects the TIDES here."
        let three = "This glacier has receded over time."
        var search = ProjectPassageSearch(keywords: ["tides", "glacier"])
        search.include("![\(one)](image)\n| \(two) |\ntides\nNo relevant words here.", source: "Skip")
        #expect(search.results.isEmpty)
        search.include([one, one, three, two].joined(separator: "\n"), source: "Brief")
        search.include(one, source: "Later")
        #expect(search.results == ["Brief\n" + two, "Brief\n" + one, "Brief\n" + three])

        var summary = ProjectPassageSearch(keywords: [])
        summary.include(one, source: "Brief")
        summary.include(one, source: "Source")
        #expect(summary.results == ["Brief\n" + one, "Source\n" + one])
    }

    @Test func keywordCrossingTheCutoffRemainsWhole() {
        var search = ProjectPassageSearch(keywords: ["glacier"])
        search.include(String(repeating: "🌿", count: 447) + "Glacier" + String(repeating: "a", count: 700), source: "Notes")
        #expect(search.results.first?.contains("Glacier") == true)
        #expect(search.results.first?.hasSuffix("…") == true)
    }
}
