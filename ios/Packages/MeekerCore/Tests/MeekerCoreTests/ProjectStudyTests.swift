import Testing
@testable import MeekerCore

struct ProjectStudyTests {
    private let text = "The north site recovered first."
    private let samples: [WhitePaperMetric] = [
        .init(label: "Depth", value: "3 m", note: "Measured at low tide."),
        .init(label: "Visibility", value: "3 m")
    ]

    @Test func usesOnlyBriefTextAndKeepsMatchingValuesWithDifferentMeanings() {
        let cards = ProjectStudyCard.deck(title: " Kelp recovery ", summary: " \(text) ",
            findings: [("Duplicate", text.uppercased()), ("Autumn", "Growth slowed.")], metrics: samples)
        #expect(cards.map(\.source) == [.summary, .finding, .metric, .metric])
        #expect(cards.map(\.answer) == [text, "Growth slowed.", "3 m\nMeasured at low tide.", "3 m"])
        #expect(cards.first?.prompt.contains("Kelp recovery") == true)
        #expect(cards.allSatisfy { !$0.prompt.contains($0.answer) })
    }

    @Test func repeatedCuesAndMissingLabelsUseASeparatePartialHint() {
        let cards = ProjectStudyCard.deck(title: "A", summary: "", findings: [
            ("Summer", "First visit."), ("Summer", text), (nil, "A new patch grew here."),
            ("Rain", "Rain"), ("夏", "湾の水は澄んでいた。")
        ], metrics: [])
        #expect(cards.map(\.answer) == ["First visit.", text, "A new patch grew here.", "湾の水は澄んでいた。"])
        #expect(Set(cards.map(\.prompt)).count == cards.count)
        #expect(cards[1].prompt.contains("The north"))
        #expect(!cards[1].prompt.contains("first"))
    }

    @Test func skipsEmptyUnusableAndVeryLargeInputsWithoutCuttingAnAnswer() {
        let huge = String(repeating: "\u{0301}", count: 10_000)
        let cards = ProjectStudyCard.deck(title: "", summary: "\n  ", findings: [
            ("  ", ""), (nil, "ok"), ("Growth", huge), (nil, String(repeating: "a", count: 601))
        ], metrics: [.init(label: "", value: "10"), .init(label: "Depth", value: "  "),
                     .init(label: "Depth 3 m", value: "3 m"), .init(label: "Depth", value: "1", note: huge)])
        #expect(cards.isEmpty)
        #expect(ProjectStudySession(cards: cards) == nil)
    }

    @Test func capsNumberAndLengthOfCandidates() {
        let findings: [(heading: String?, detail: String)] = (1...50).map { ("Takeaway \($0)", "Value \($0)") }
        let metrics = (1...50).map { WhitePaperMetric(label: "Site \($0)", value: "low") }
        let cards = ProjectStudyCard.deck(title: "", summary: text, findings: findings, metrics: metrics)
        #expect(cards.count == 12)
        #expect(cards.last?.prompt.contains("Site 5") == true)
    }

    @Test func eachRevealAllowsOneGradeAndOnlyMissesCanRepeat() throws {
        let cards = ProjectStudyCard.deck(title: "Kelp", summary: text, findings: [], metrics: samples)
        var session = try #require(ProjectStudySession(cards: cards))
        session.grade(remembered: false)
        #expect(session.graded == 0 && session.retryCount == 0)
        for index in cards.indices {
            #expect(session.current == cards[index])
            session.reveal()
            session.reveal()
            session.grade(remembered: index == 1)
            session.grade(remembered: false)
            #expect(!session.revealed && session.graded == index + 1)
            if index == 0 { session.retryMissed() }
        }
        session.reveal()
        #expect(session.current == nil && session.retryCount == 2 && !session.revealed)
        session.retryMissed()
        #expect(session.count == 2 && session.retryCount == 0)
        for index in [0, 2] {
            #expect(session.current == cards[index])
            session.reveal()
            session.grade(remembered: true)
        }
        session.retryMissed()
        #expect(session.current == nil)
        session.restart()
        #expect(session.count == 3 && session.graded == 0 && session.current == cards.first)
        session.reveal()
        session.restart()
        #expect(!session.revealed)
    }
}
