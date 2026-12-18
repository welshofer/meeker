import Testing
@testable import MeekerCore

struct QuickTagTests {
    @Test func duplicatesAndUnicodeStayOutOfTheTitle() {
        let input = "Organize notes #Work #WORK, #Café #Cafe\u{301} #東京 #ندوة #किताब #home_2"
        let parsed = NaturalDateQuickParser.parse(input)
        #expect(parsed.tags == ["work", "café", "東京", "ندوة", "किताब", "home_2"])
        #expect(parsed.cleanTitle == "Organize notes")
    }

    @Test func invalidAndOverflowTokensRemainVisible() {
        let parsed = NaturalDateQuickParser.parse("Pack # #??? #a #b #c #d #e #f #A #g #g")
        #expect(parsed.tags == ["a", "b", "c", "d", "e", "f"])
        #expect(parsed.cleanTitle == "Pack # #??? #g #g")
    }

    @Test func offlineCaptureUsesTheSameTagRules() {
        let result = LocalFallbackParser.analyze(text: "Remind me to pack #Trip #trip #東京 #Café", sessionId: "tag")
        let task = result.items.first { $0.kind == .task }
        #expect(task?.title == "Pack")
        #expect(task?.tags == ["trip", "東京", "café"])
    }

    @Test func appleSuggestionsLeaveLiteralHashtagsInPlace() {
        let details = NaturalDateQuickParser.parse("Pack #東京 #Trip tomorrow !high", extractTags: false)
        #expect(details.cleanTitle == "Pack #東京 #Trip")
        #expect(details.tags.isEmpty)
        #expect(details.dueDate != nil)
        #expect(details.priority == .high)
        #expect(NaturalDateQuickParser.parse("Pack #Trip", extractTags: false).cleanTitle == "Pack #Trip")
    }

    @Test func switchingListsAndRetryingKeepsSeparateTagsExactlyOnce() {
        let details = NaturalDateQuickParser.parse("Pack #東京 #Trip tomorrow")
        #expect(details.cleanTitle == "Pack")
        let title = NaturalDateQuickParser.appleReminderTitle(details.cleanTitle, tags: details.tags)
        #expect(title == "Pack #東京 #trip")
        #expect(NaturalDateQuickParser.appleReminderTitle(title, tags: details.tags) == title)
        #expect(NaturalDateQuickParser.appleReminderTitle("Pack #TRIP", tags: details.tags) == "Pack #TRIP #東京")
        #expect(NaturalDateQuickParser.parse(title).tags == details.tags)
    }
}
