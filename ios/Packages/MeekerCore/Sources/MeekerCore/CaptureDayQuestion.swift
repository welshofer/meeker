import Foundation

/// A read-only request for one local day, shared by spoken and typed Capture turns.
public struct CaptureDayQuestion: Sendable {
    public enum Scope: Sendable { case day, calendar, reminders }
    public enum Access: Sendable { case available, disabled, needsPermission }

    public let scope: Scope
    public let interval: DateInterval
    private let offset: Int
    private let overdueOnly: Bool

    public static func parse(
        _ text: String, following previous: Scope? = nil,
        referenceDate: Date = .now, calendar: Calendar = .current
    ) -> Self? {
        guard text.count < 300, !text.contains("\n\n") else { return nil }
        var q = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .replacingOccurrences(of: "'s ", with: " is ")
            .split { $0.isWhitespace || ",.?!:;".contains($0) }.joined(separator: " ")
        q = q.replacing(/^(?:hey meeker |meeker )?(?:please )?(?:(?:can|could|would) you )?(?:please )?/, with: "")
        // Leave action requests, mixed commands, previous conversations and web research alone.
        guard !q.contains(/\b(?:remind me to|schedule (?:a|an|the) |add |book |cancel |move |reschedule |create |research |search |look up |remember |did (?:i|we) |last week|next week|this week)/) else { return nil }

        let today = calendar.startOfDay(for: referenceDate)
        var day = today
        // Prefer a specific date in phrases such as "Friday, December 18".
        let date = q.firstMatch(of: #/\b(?:\d{4}-\d{2}-\d{2}|\d{1,2}/\d{1,2}(?:/\d{2,4})?)\b/#)
            ?? q.firstMatch(of: /\b(?:jan(?:uary)?|feb(?:ruary)?|mar(?:ch)?|apr(?:il)?|may|jun(?:e)?|jul(?:y)?|aug(?:ust)?|sep(?:t(?:ember)?)?|oct(?:ober)?|nov(?:ember)?|dec(?:ember)?) \d{1,2}(?:st|nd|rd|th)?(?: \d{4})?\b/)
            ?? q.firstMatch(of: /\b(?:day after tomorrow|today|tomorrow|tmrw|yesterday|tonight|(?:next )?(?:sunday|monday|tuesday|wednesday|thursday|friday|saturday))\b/)
        if let match = date {
            let token = String(match.output)
            guard let date = resolve(token, today: today, calendar: calendar) else { return nil }
            day = date
            q.replaceSubrange(match.range, with: "date")
        }
        guard let interval = calendar.dateInterval(of: .day, for: day),
              let offset = calendar.dateComponents([.day], from: today, to: interval.start).day else { return nil }

        let scope: Scope
        if let previous, date != nil, q.wholeMatch(of: /(?:and |what about |how about |for |on )?date(?: please)?/) != nil {
            scope = previous
        } else {
            let requests = q.prefixMatch(of: /(?:what|when|which|how|do i|do we|am i|are we|is there|are there|have i|tell me|show me|show|give me|read|list|check|summarize|walk me through|brief me|remind me what)\b/) != nil
            let shorthand = q.wholeMatch(of: /(?:my |date is )?(?:day|calendar|schedule|agenda|meetings|events|reminders|tasks)(?: (?:for |on )?date)?(?: please)?/) != nil
            guard requests || shorthand else { return nil }

            let reminders = q.contains(/\b(?:reminders?|tasks?|to-do list|due|overdue)\b/)
            let schedule = q.contains(/\b(?:calendar|schedule|agenda|appointments?|meetings?|events?)\b/)
            let personal = q.contains(/\b(?:my day|our day|my plans|our plans|on my plate|on my docket|have planned|have scheduled|have going on)\b/)
            let aboutDate = date != nil && (
                q.contains(/\b(?:what is (?:happening|going on|on date|up|planned|scheduled|on tap)|what (?:am i|are we) doing|what do (?:i|we) (?:have|need to do))\b/)
                || q.contains(/\b(?:what have (?:i|we) got|do (?:i|we) have anything|how busy am i|what (?:does|is) date (?:look )?like|how (?:is|does) date look(?:ing)?)\b/)
                || q.contains(/\b(?:tell me about (?:the day )?date|show me date|rundown (?:of|for) date)\b/)
            )
            guard reminders || schedule || personal || aboutDate else { return nil }
            guard shorthand || personal || aboutDate || date != nil ||
                    q.contains(/\b(?:my|our|i|we|on the|due|overdue|any)\b/) else { return nil }
            scope = reminders && !schedule ? .reminders : (schedule && !reminders ? .calendar : .day)
        }
        return Self(scope: scope, interval: interval, offset: offset, overdueOnly: q.contains("overdue"))
    }

    private static func resolve(_ token: String, today: Date, calendar: Calendar) -> Date? {
        switch token {
        case "day after tomorrow": return calendar.date(byAdding: .day, value: 2, to: today)
        case "yesterday": return calendar.date(byAdding: .day, value: -1, to: today)
        case "tonight": return today
        default: break
        }
        if let day = NaturalDateQuickParser.parse(token, referenceDate: today, calendar: calendar).dueDate {
            return day
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.defaultDate = today
        let value = token.replacingOccurrences(of: #"(?<=\d)(?:st|nd|rd|th)\b"#, with: "", options: .regularExpression)
        let numeric = value.split(separator: "/")
        let hasYear = numeric.count == 3 || value.contains(/\b\d{4}\b/)
        if numeric.count > 1 {
            formatter.dateFormat = hasYear ? "M/d/yy" : "M/d"
        } else {
            formatter.dateFormat = value.contains("-") ? "yyyy-MM-dd" : (hasYear ? "MMM d yyyy" : "MMM d")
        }
        guard let date = formatter.date(from: value) else { return nil }
        if !hasYear && date < today { return calendar.date(byAdding: .year, value: 1, to: date) }
        return date
    }

    public func answer(
        actions: [ActionItem], events: [CalendarAgendaEvent], reminders: [AppleReminderItem],
        calendarAccess: Access, reminderAccess: Access
    ) -> String {
        let relative = [-1: "Yesterday", 0: "Today", 1: "Tomorrow"][offset]
        let date = interval.start.formatted(.dateTime.weekday(.wide).month().day())
        var sections = [[relative, date].compactMap { $0 }.joined(separator: " · ")]
        if scope != .reminders {
            let rows = CalendarAgendaEvent.merge(
                actions: actions, native: calendarAccess == .available ? events : [], in: interval
            )
            let lines = rows.map { row in
                let time = eventTime(row)
                return [time, row.item.title, row.location].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            }
            if !lines.isEmpty {
                sections.append(lines.joined(separator: "\n"))
            } else {
                sections.append(calendarAccess == .available ? "No events scheduled." : "No events scheduled in Meeker.")
            }
            if let guidance = accessMessage(calendarAccess, source: "Calendar") { sections.append(guidance) }
        }
        if scope != .calendar {
            let day = DateFormatting.ymdString(interval.start)
            let open = PlanReminder.open(actions: actions, apple: reminderAccess == .available ? reminders : [])
            let due = PlanReminder.sorted(open.filter {
                overdueOnly ? $0.isOverdue(on: day) : $0.isDue(on: day, includingOverdue: offset == 0)
            }, by: .dueDate)
            if !due.isEmpty {
                var lines = ["\(due.count) open reminder\(due.count == 1 ? "" : "s")"]
                for task in due.prefix(10) {
                    var when = task.timed ? task.date?.formatted(date: .omitted, time: .shortened) : nil
                    if task.isOverdue(on: day) {
                        when = ["Overdue", task.date?.formatted(.dateTime.month().day()), when].compactMap { $0 }.joined(separator: " ")
                    }
                    lines.append([when, task.title].compactMap { $0 }.joined(separator: " · "))
                }
                if due.count > 10 { lines.append("And \(due.count - 10) more in Reminders.") }
                sections.append(lines.joined(separator: "\n"))
            } else if scope == .reminders || reminderAccess == .available {
                let message = overdueOnly ? "No overdue reminders" : "No open reminders due"
                sections.append(message + (reminderAccess == .available ? "." : " in Meeker."))
            }
            if scope == .reminders, let guidance = accessMessage(reminderAccess, source: "Reminders") { sections.append(guidance) }
        }
        return sections.joined(separator: "\n\n")
    }

    private func eventTime(_ row: CalendarAgendaEvent) -> String {
        guard row.item.allDay != true, let start = row.start, let end = row.end else { return "All day" }
        let from = start < interval.start ? "Continues" : start.formatted(date: .omitted, time: .shortened)
        guard end > start else { return from }
        let until = end.formatted(date: end > interval.end ? .abbreviated : .omitted, time: .shortened)
        return "\(from) – \(until)"
    }

    private func accessMessage(_ access: Access, source: String) -> String? {
        switch access {
        case .available: return nil
        case .disabled: return "To include Apple \(source), turn on sync in Meeker Settings → Apple apps."
        case .needsPermission: return "To include Apple \(source), allow full \(source) access in iOS Settings → Meeker."
        }
    }
}
