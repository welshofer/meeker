import Foundation
import Testing
@testable import MeekerCore

struct CaptureDayQuestionTests {
    @Test("Dictated and typed day questions use the selected local day rather than Memory")
    func recognizeDayQuestions() throws {
        let now = try #require(DateFormatting.parseISO("2026-12-15T17:52:00"))
        let examples: [(String, CaptureDayQuestion.Scope, String)] = [
            ("Tell me about my day tomorrow.", .day, "2026-12-16"),
            ("What’s my day like tomorrow?", .day, "2026-12-16"),
            ("Can you tell me what I have going on tomorrow?", .day, "2026-12-16"),
            ("What does tomorrow look like?", .day, "2026-12-16"),
            ("What do I have tomorrow", .day, "2026-12-16"),
            ("How does my day look today?", .day, "2026-12-15"),
            ("What’s on my calendar the day after tomorrow?", .calendar, "2026-12-17"),
            ("Show me my schedule for Friday", .calendar, "2026-12-18"),
            ("Do I have any meetings tomorrow?", .calendar, "2026-12-16"),
            ("What was on my calendar yesterday?", .calendar, "2026-12-14"),
            ("What's on my calendar December 18th?", .calendar, "2026-12-18"),
            ("What’s tomorrow’s schedule?", .calendar, "2026-12-16"),
            ("Can you show me my schedule on 12/18/26?", .calendar, "2026-12-18"),
            ("How’s tomorrow looking?", .day, "2026-12-16"),
            ("What appointments do I have on Dec 18, 2026?", .calendar, "2026-12-18"),
            ("Read my agenda for 2027-01-04", .calendar, "2027-01-04"),
            ("What reminders do I have tomorrow?", .reminders, "2026-12-16"),
            ("What's due today?", .reminders, "2026-12-15"),
            ("What reminders are overdue?", .reminders, "2026-12-15"),
        ]
        for (text, scope, day) in examples {
            let query = try #require(CaptureDayQuestion.parse(text, referenceDate: now), "\(text)")
            #expect(query.scope == scope)
            #expect(DateFormatting.ymdString(query.interval.start) == day)
        }
        let followup = try #require(CaptureDayQuestion.parse("What about Friday?", following: .reminders, referenceDate: now))
        #expect(followup.scope == .reminders)
        #expect(DateFormatting.ymdString(followup.interval.start) == "2026-12-18")
    }

    @Test("Ordinary commands, research and Memory questions keep their existing route")
    func doNotIntercept() {
        for text in [
            "Remind me to check my calendar tomorrow.",
            "Could you schedule a meeting for Friday?",
            "Actually, move my appointment to 3 PM.",
            "Research calendar apps",
            "What did we decide about our schedule?",
            "When is the dive?",
            "What's the weather tomorrow?",
            "What's on TV tomorrow?",
            "What is a calendar?",
            "Can you tell me about my research on calendars?",
            "What about tomorrow?",
            "What's on my calendar tomorrow and remind me to buy milk.",
        ] {
            #expect(CaptureDayQuestion.parse(text) == nil, "\(text)")
        }
    }

    @Test("An answer draws from both sources and keeps open reminders on the requested date")
    func tomorrowSummary() throws {
        let now = try #require(DateFormatting.parseISO("2026-12-15T17:52:00"))
        let question = try #require(CaptureDayQuestion.parse("Tell me about my day tomorrow", referenceDate: now))
        let start = question.interval.start.addingTimeInterval(36000)
        let events = [
            CalendarAgendaEvent(eventIdentifier: "id", title: "Eye exam", start: start, end: start.addingTimeInterval(1800), location: "Clinic"),
            CalendarAgendaEvent(eventIdentifier: "other", title: "Holiday", start: question.interval.start, end: question.interval.end, allDay: true),
            CalendarAgendaEvent(eventIdentifier: "past", title: "Today's meeting", start: now, end: now.addingTimeInterval(1800)),
        ]
        let actions = [
            ActionItem(kind: .calendarEvent, title: "School pickup", status: .scheduled, start: "2026-12-16T15:15:00"),
            ActionItem(kind: .calendarEvent, title: "Proposal", start: "2026-12-16T16:00:00"),
            ActionItem(kind: .task, title: "Pay bill", status: .created, dueDate: "2026-12-14"),
            ActionItem(kind: .task, title: "Send invoice", status: .created, dueDate: "2026-12-16", appleEventId: "linked"),
        ]
        let reminders = [
            AppleReminderItem(id: "apple", title: "Get groceries", listId: "a", listName: "A", dueDate: "2026-12-16", dueTime: "15:30"),
            AppleReminderItem(id: "linked", title: "Send invoice", listId: "a", listName: "A", dueDate: "2026-12-16"),
        ]
        let answer = question.answer(actions: actions, events: events, reminders: reminders, calendarAccess: .available, reminderAccess: .available)
        #expect(answer.contains("Tomorrow"))
        #expect(answer.contains("All day · Holiday"))
        #expect(answer.contains("Eye exam · Clinic"))
        #expect(answer.contains("School pickup"))
        #expect(answer.contains("Get groceries"))
        #expect(answer.components(separatedBy: "Send invoice").count == 2)
        #expect(!answer.contains("Today's meeting"))
        #expect(!answer.contains("Proposal"))
        #expect(!answer.contains("Pay bill"))
        let today = try #require(CaptureDayQuestion.parse("What's due today?", referenceDate: now))
        let due = today.answer(actions: actions, events: events, reminders: reminders, calendarAccess: .available, reminderAccess: .available)
        #expect(due.contains("Overdue") && due.contains("Pay bill"))
        #expect(!due.contains("Eye exam") && !due.contains("Get groceries"))
    }

    @Test("Disabled or denied sources never leak cached device data or imply an empty calendar")
    func missingAccess() throws {
        let question = try #require(CaptureDayQuestion.parse("What’s on my calendar?"))
        let row = CalendarAgendaEvent(eventIdentifier: "id", title: "Private", start: question.interval.start, end: question.interval.end)
        for access in [CaptureDayQuestion.Access.disabled, .needsPermission] {
            let answer = question.answer(actions: [], events: [row], reminders: [], calendarAccess: access, reminderAccess: .disabled)
            #expect(answer.contains("Settings"))
            #expect(answer.contains("in Meeker"))
            #expect(!answer.contains("Private"))
            #expect(!answer.contains("No events scheduled."))
        }
    }

    @Test func dayAnswersExplainMissingRemindersWithoutExposingCachedRows() throws {
        let now = try #require(DateFormatting.parseISO("2026-12-15T17:52:00"))
        let day = try #require(CaptureDayQuestion.parse("Tell me about my day tomorrow", referenceDate: now))
        let calendar = try #require(CaptureDayQuestion.parse("What’s on my calendar?", referenceDate: now))
        let local = ActionItem(kind: .task, title: "Local task", status: .created, dueDate: "2026-12-16")
        let cached = AppleReminderItem(id: "private", title: "Private task", listId: "a", listName: "A",
                                       dueDate: "2026-12-16")
        func answer(_ question: CaptureDayQuestion, _ access: CaptureDayQuestion.Access) -> String {
            question.answer(actions: [local], events: [], reminders: [cached],
                            calendarAccess: .available, reminderAccess: access)
        }

        for (access, guidance) in [(CaptureDayQuestion.Access.disabled, "turn on sync"),
                                   (.needsPermission, "allow full Reminders access")] {
            let text = answer(day, access)
            #expect(text.components(separatedBy: "To include Apple Reminders").count == 2)
            #expect(text.contains(guidance))
            #expect(text.contains("Local task"))
            #expect(!text.contains("Private task"))
            #expect(!answer(calendar, access).contains("Reminders"))
            let empty = day.answer(actions: [], events: [], reminders: [cached],
                                   calendarAccess: .available, reminderAccess: access)
            #expect(empty.contains(guidance))
            #expect(!empty.contains("Private task"))
        }
        let restored = answer(day, .available)
        #expect(restored.contains("Private task"))
        #expect(!restored.contains("To include Apple Reminders"))
    }

    @Test("A question never receives an old action or turns into a proposal on the next offline turn")
    func readOnlyTurns() {
        let question = "What's on my calendar tomorrow?"
        let item = ActionItem(kind: .task, title: "Calendar")
        let turns = CaptureExchange.group(text: "Check calendar.\n\n" + question, actions: [item], answered: [question])
        #expect(turns.first?.items == [item])
        #expect(turns.last?.items.isEmpty == true)
        let plan = LocalFallbackParser.analyze(text: question + "\n\nWhat about Friday?\n\nRemind me to call Maya.", sessionId: "capture")
        #expect(plan.items.map(\.kind) == [.task])
    }
}
