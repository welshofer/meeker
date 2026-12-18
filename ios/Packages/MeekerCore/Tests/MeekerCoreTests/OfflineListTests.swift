import Testing
@testable import MeekerCore

struct OfflineListTests {
    @Test func shoppingListStaysInOneReminder() throws {
        let phrase = "Remind me to buy apples, pears, and bananas"
        let result = LocalFallbackParser.analyze(text: phrase + ".", sessionId: "list")
        #expect(result.items.count == 1)
        let task = try #require(result.items.first)
        #expect(task.kind == .task)
        #expect(task.sourceText == phrase)
        #expect(task.title.hasSuffix("and bananas"))
    }

    @Test func researchListKeepsItsLastNounAndSeparateCommandsKeepTheirSources() {
        let result = LocalFallbackParser.analyze(
            text: "Research tides, wind, and waves, AND Schedule a meeting tomorrow at 2pm, and call Jules.",
            sessionId: "trip"
        )
        #expect(result.items.map(\.kind) == [.searchQuery, .calendarEvent, .task])
        #expect(result.items.map(\.sourceText) == [
            "Research tides, wind, and waves", "Schedule a meeting tomorrow at 2pm", "call Jules"
        ])
    }

    @Test func personalFollowUpStaysSeparateFromShopping() {
        for prefix in ["I should", "we should"] {
            let result = LocalFallbackParser.analyze(text: "Buy milk, and \(prefix) call Jules.", sessionId: "tasks")
            #expect(result.items.map(\.title) == ["Buy milk", "Call Jules"])
        }
    }
}
