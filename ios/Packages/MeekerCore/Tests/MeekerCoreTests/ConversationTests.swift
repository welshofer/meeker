import Foundation
import Testing
@testable import MeekerCore

struct CaptureExchangeTests {
    @Test func liveStoryDoesNotBreakActionSync() throws {
        let payload = Data(#"[{"id":"act_live_ps_1","userId":"u","sessionId":"s","kind":"searchQuery","title":"Kelp","notes":"","status":"pending","requestedArtifact":"parallax_story","parallaxStoryStatus":"queued","uncertain":false,"explicitCommand":true,"createdAt":"2026-12-15","updatedAt":"2026-12-15"}]"#.utf8)
        let items = try JSONDecoder().decode([ActionItem].self, from: payload)
        let story = try #require(items.first)
        #expect(story.requestedArtifact == .parallaxStory)
        #expect(story.isAnyBackgroundJobActive)
        #expect(!story.canApproveInConversation)
    }

    @Test func conversationSupportIsOptIn() throws {
        for advertised in [false, true] {
            var config: [String: Any] = ["service": "meeker-cloud", "model": "model", "store": "firestore", "firebaseReady": true]
            if advertised { config["conversationV1"] = true }
            let payload = try JSONSerialization.data(withJSONObject: config)
            let decoded = try JSONDecoder().decode(CloudConfigResponse.self, from: payload)
            #expect((decoded.conversationV1 == true) == advertised)
        }
    }

    @Test func oneRequestProducesThreeIndependentActions() {
        let result = LocalFallbackParser.analyze(
            text: "Remind me to call Maya tomorrow, book a dive today at 2pm, and research kelp recovery.",
            sessionId: "capture"
        )
        #expect(result.items.map(\.kind) == [.task, .calendarEvent, .searchQuery])
        #expect(result.items.map { $0.title.lowercased() } == ["call maya", "dive", "kelp recovery"])
        #expect(result.items.allSatisfy { $0.canApproveInConversation })
    }

    @Test func timedReminderStaysAReminder() throws {
        let result = LocalFallbackParser.analyze(text: "Remind me to call Maya tomorrow at 10 AM.", sessionId: "a")
        let reminder = try #require(result.items.first)
        #expect(reminder.kind == .task)
        let due = try #require(reminder.dueDate.flatMap(DateFormatting.parseISO))
        #expect(Calendar.current.component(.hour, from: due) == 10)
    }

    @Test func mixedResultsRemainInTheirOwnTurn() {
        let actions = [
            ActionItem(kind: .task, title: "Call Maya", status: .created),
            ActionItem(kind: .searchQuery, title: "Regrowth", sourceText: "research kelp"),
            ActionItem(kind: .task, title: "Omitted", status: .dismissed),
        ]
        let thread = CaptureExchange.group(text: "Remind me to call Maya.\n\nResearch kelp.", actions: actions)
        #expect(thread.map { $0.items.map(\.title) } == [["Call Maya"], ["Regrowth"]])
        #expect(!thread[0].items[0].canApproveInConversation)
    }

    @Test func conflictOrMissingStartBlocksSelection() {
        var pending = ActionItem(kind: .calendarEvent, title: "Dive")
        #expect(!pending.canApproveInConversation)
        pending.start = "2026-12-15T14:00:00-08:00"
        #expect(pending.canApproveInConversation)
        pending.conflictWarning = "Site visit"
        #expect(!pending.canApproveInConversation)
        pending.status = .scheduled
        pending.conflictWarning = nil
        #expect(!pending.canApproveInConversation)
    }

    @Test func followUpProtectsEarlierEditsAndCommittedItems() {
        let saved = ActionItem(kind: .task, title: "Call Maya", status: .created, dueDate: "2027-01-15")
        let pending = ActionItem(kind: .searchQuery, title: "Coral", notes: "Use original sources")
        let revised = ActionItem(kind: .task, title: "Call Maya", dueDate: "2026-12-10")
        let new = ActionItem(kind: .task, title: "Send invite")
        let previous = [saved, pending]
        let next = CaptureExchange.merge(incoming: [revised, new], previous: previous, editing: false)
        #expect(next == [saved, new, pending])
        let edited = CaptureExchange.merge(incoming: [], previous: previous, editing: true)
        #expect(edited == [saved])
    }

    @Test func spokenCorrectionRequiresOnePendingMatchAndKeepsDuration() throws {
        let input = LocalFallbackParser.analyze(text: "Book a dive tomorrow at 2 45m.", sessionId: "a")
        var dive = try #require(input.items.first)
        let original = try #require(dive.start.flatMap(DateFormatting.parseISO))
        #expect(Calendar.current.component(.hour, from: original) == 14)
        let correction = "Actually, move the dive to 3."
        let moved = try #require(CaptureIntent.retimedEvent(correction, among: [dive]))
        #expect(moved.id == dive.id)
        let text = "Book a dive tomorrow at 2 45m.\n\n" + correction
        #expect(CaptureExchange.group(text: text, actions: [dive]).first?.items == [dive])
        #expect(CaptureExchange.group(text: text, actions: [moved]).last?.items == [moved])
        let start = try #require(moved.start.flatMap(DateFormatting.parseISO))
        let end = try #require(moved.end.flatMap(DateFormatting.parseISO))
        #expect(start.timeIntervalSince(original) == 3600)
        #expect(end.timeIntervalSince(start) == 2700)
        #expect(moved.status == .pending)
        #expect(CaptureIntent.retimedEvent(correction, among: [dive, moved]) == nil)
        dive.status = .scheduled
        #expect(CaptureIntent.retimedEvent(correction, among: [dive]) == nil)
    }

    @Test func incompleteEventDoesNotInventStartTime() throws {
        let input = LocalFallbackParser.analyze(text: "Book a dive on Friday.", sessionId: "a")
        let dive = try #require(input.items.first)
        #expect(dive.kind == .calendarEvent)
        #expect(dive.needsStartTime)
        #expect(!dive.canApproveInConversation)
    }

    @Test func recallDoesNotLaunchAWebSearch() {
        #expect(CaptureIntent.isRecall("When is the dive?"))
        #expect(!CaptureIntent.isRecall("Research kelp recovery"))
        #expect(LocalFallbackParser.analyze(text: "What did we decide about the dive?", sessionId: "s").items.isEmpty)
    }
}
