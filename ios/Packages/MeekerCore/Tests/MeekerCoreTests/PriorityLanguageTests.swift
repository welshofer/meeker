import Testing
@testable import MeekerCore

struct PriorityLanguageTests {
    @Test(arguments: ["Not urgent", "Unimportant reminder", "This isn’t critical", "Non-urgent",
                      "This is not an emergency", "Not urgent right now", "Not important", "Not a high priority"])
    func quietPhrases(_ text: String) {
        #expect(ActionPriority.infer(from: text) == .low)
    }

    @Test func localNegationAndWholeWords() {
        #expect(ActionPriority.infer(from: "Not urgent but this is important") == .high)
        #expect(ActionPriority.infer(from: "Not urgent now but urgent tomorrow") == .urgent)
        #expect(ActionPriority.infer(from: "Unimportant detail but call ASAP") == .urgent)
        #expect(ActionPriority.infer(from: "This is urgently needed") == .urgent)
        #expect(ActionPriority.infer(from: "Resurgent demand for mustard") == .normal)
        #expect(ActionPriority.infer(from: "Try the geode kit") == .normal)
    }

    @Test func offlineCaptureUsesExplicitTokensFirst() {
        func priority(_ phrase: String) -> ActionPriority? {
            LocalFallbackParser.analyze(text: "Remind me to water plants \(phrase)", sessionId: "priority")
                .items.first { $0.kind == .task }?.priority
        }
        #expect(priority("not urgent") == .low)
        #expect(priority("not urgent !urgent") == .urgent)
        #expect(priority("ASAP !low") == .low)
    }
}
