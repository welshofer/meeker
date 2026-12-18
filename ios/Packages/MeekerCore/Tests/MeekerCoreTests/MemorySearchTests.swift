import Foundation
import Testing
@testable import MeekerCore

struct MemorySearchTests {
    @Test func naturalPersonalQuestionsRouteToRecall() {
        for question in [
            "What kind of kitchen knives do I have?", "What's my wife's name?", "Who’s my doctor?",
            "What is the name of my mentor?", "Where did I put the folder?", "Do you remember my bike?"
        ] {
            #expect(CaptureIntent.isRecall(question))
            #expect(LocalFallbackParser.analyze(text: question, sessionId: "s").items.isEmpty)
        }
        for message in ["Remember that I have a blue bike.", "What kind of bike should I buy?",
                        "Remind me to call my dentist.", "Research the local library."] {
            #expect(!CaptureIntent.isRecall(message))
        }
    }

    @Test func retrievesCameraAnswerInMiddleOfLongConversation() throws {
        let filler = String(repeating: "You: I have some other things to discuss.\nMeeker: Of course.\n", count: 150)
        let transcript = filler + """
            You: What kind of kitchen mugs are these?
            Meeker: [Camera active] Those look like speckled blue stoneware.

            """ + filler
        let live = MeekerSession(id: "sess_live_example", rawText: transcript, ideasSummary: "Other topics")
        let recent = MeekerSession(id: "recent", rawText: "I have a kitchen renovation planned.")
        let matches = MemorySearch.matches(query: "What kind of kitchen mug do I have?", sessions: [recent, live])
        let first = try #require(matches.first)
        #expect(first.sessionId == live.id)
        #expect(first.author == "Live conversation")
        #expect(first.text.contains("Meeker: [Camera active] Those look like speckled blue stoneware."))
        #expect(first.text.contains("kitchen mugs"))
        #expect(!first.text.contains("other things"))
        #expect(MemorySearch.excerptAnswer(first).contains("stoneware"))
    }

    @Test func questionFillerCannotTurnIntoAnAnimalMatch() {
        let animal = MeekerSession(id: "animal", rawText: "A doe crossed the meadow.")
        let verb = MeekerSession(id: "verb", rawText: "The radio does work.")
        let unrelated = [animal, verb]
        let query = "DOES my telescope have a case?"
        #expect(MemorySearch.keywords(in: "Does it?").isEmpty)
        #expect(MemorySearch.matches(query: query, sessions: unrelated).isEmpty)
        #expect(MemorySearch.matches(query: "doe", sessions: unrelated).map(\.sessionId) == [animal.id])
        let answer = MeekerSession(id: "answer", rawText: "The telescope has a padded case.")
        #expect(MemorySearch.matches(query: query, sessions: unrelated + [answer]).map(\.sessionId) == [answer.id])
    }

    @Test func normalizesPluralAndPossessiveWordsAcrossBoundaries() {
        let message = String(repeating: "filler ", count: 39) + "Maya’s shelves are oak."
        let saved = MeekerSession(id: "s", rawText: message)
        let hits = MemorySearch.matches(query: "Maya shelf?", sessions: [saved])
        #expect(hits.first?.text.contains("Maya’s shelves are oak.") == true)
    }

    @Test func prefersCorrectedTranscriptAndExplicitEdits() throws {
        var corrected = MeekerSession(
            id: "corrected", rawText: "My wife's name is Pat.",
            correctedText: "My wife's name is Paige.", ideasSummary: "My wife's name is Pat.",
            updatedAt: "2026-01-01"
        )
        corrected.memoryEditedAt = "2026-01-01"
        let echo = MeekerSession(id: "echo", rawText: "Meeker: Your wife is Pat.", updatedAt: "2026-09-01")
        let sessions = [echo, corrected]
        let hits = MemorySearch.matches(query: "What’s my wife’s name?", sessions: sessions, limit: 1)
        #expect(hits.count == 1)
        let match = try #require(hits.first)
        #expect(match.sessionId == corrected.id)
        #expect(match.editedAt == corrected.memoryEditedAt)
        #expect(match.text == "My wife's name is Paige.")
        #expect(MemorySearch.matches(query: "Pat", sessions: [corrected]).isEmpty)
        #expect(MemorySearch.matches(query: "Pat", sessions: [MeekerSession(rawText: "Patrick")]).isEmpty)
    }

    @Test func excludesQuestionsDraftsAndCachedAnswers() {
        var pending = MeekerSession(id: "draft", title: "Jazz", rawText: "")
        pending.composerDraft = "I love jazz."
        pending.captureAnswers = ["What music do I like?": "Jazz"]
        let question = MeekerSession(id: "asked", rawText: "You: Do I like jazz?\n\nWhat jazz records do I own")
        let sessions = [pending, question]
        #expect(MemorySearch.matches(query: "jazz", sessions: sessions).isEmpty)
        #expect(MemorySearch.matches(query: "What do I have?", sessions: sessions).isEmpty)
    }

    @Test func keepsPassageAndAttributionForImportedText() throws {
        let filler = String(repeating: "other words ", count: 80)
        let source = MeekerSession(id: "src_test", rawText: filler + "Café receipts for May. " + filler)
        let hit = try #require(MemorySearch.matches(query: "CAFE receipt?", sessions: [source]).first)
        #expect(hit.text.contains("Café receipts for May."))
        #expect(hit.text.count < 400)
        #expect(MemorySearch.excerptAnswer(hit).contains("imported source"))
        #expect(MemorySearch.matches(query: "Café", sessions: [source], limit: 0).isEmpty)
    }
}
