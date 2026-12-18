import Foundation

public struct ParsedQuickAdd: Equatable, Sendable {
    public let cleanTitle: String
    public let priority: ActionPriority?
    public let tags: [String]
    public let dueDate: Date?
    public let eventStart: Date?
    public let durationMinutes: Int?

    public init(
        cleanTitle: String,
        priority: ActionPriority? = nil,
        tags: [String] = [],
        dueDate: Date? = nil,
        eventStart: Date? = nil,
        durationMinutes: Int? = nil
    ) {
        self.cleanTitle = cleanTitle
        self.priority = priority
        self.tags = tags
        self.dueDate = dueDate
        self.eventStart = eventStart
        self.durationMinutes = durationMinutes
    }

    public var hasDetectedTokens: Bool {
        priority != nil || !tags.isEmpty || dueDate != nil || eventStart != nil || durationMinutes != nil
    }
}

/// Pure Swift natural-language shorthand parser for typed Quick Add inputs.
/// Recognizes `#tag`, `!urgent`/`!high`/`!low`, relative dates (`today`, `tomorrow`, weekdays, `+3d`),
/// clock times (`3pm`, `3 pm`, `14:30`, `9:15am`), and durations (`30m`, `45min`, `1h`, `2hr`).
public enum NaturalDateQuickParser {
    private static let weekdayMap: [String: Int] = [
        "sun": 1, "sunday": 1,
        "mon": 2, "monday": 2,
        "tue": 3, "tues": 3, "tuesday": 3,
        "wed": 4, "wednesday": 4,
        "thu": 5, "thur": 5, "thurs": 5, "thursday": 5,
        "fri": 6, "friday": 6,
        "sat": 7, "saturday": 7,
    ]

    public static func parse(
        _ raw: String,
        referenceDate: Date = Date(),
        calendar: Calendar = .current,
        extractTags: Bool = true
    ) -> ParsedQuickAdd {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return ParsedQuickAdd(cleanTitle: "")
        }

        let tokens = trimmed.split(whereSeparator: \.isWhitespace).map(String.init)
        var kept: [String] = []
        var tags: [String] = []
        var seenTags = Set<String>()
        var priority: ActionPriority?
        var resolvedDay: Date?
        var resolvedHourMinute: (hour: Int, minute: Int)?
        var durationMinutes: Int?

        let todayStart = calendar.startOfDay(for: referenceDate)
        var i = 0

        while i < tokens.count {
            let tok = tokens[i]
            let lower = tok.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",.;"))

            // 1. #tag
            if extractTags, tok.hasPrefix("#"), tok.count > 1 {
                let cleanTag = String(tok.dropFirst())
                    .lowercased()
                    .replacingOccurrences(of: #"[^\p{L}\p{M}\p{N}_-]"#, with: "", options: .regularExpression)
                // Consume repeats even at the limit, leaving any new overflow tags visible.
                if !cleanTag.isEmpty && (tags.count < 6 || seenTags.contains(cleanTag)) {
                    if seenTags.insert(cleanTag).inserted { tags.append(cleanTag) }
                    i += 1
                    continue
                }
            }

            // 2. !priority
            if lower == "!urgent" || lower == "!p1" || lower == "!!!" {
                priority = .urgent
                i += 1
                continue
            } else if lower == "!high" || lower == "!p2" || lower == "!!" {
                priority = .high
                i += 1
                continue
            } else if lower == "!low" || lower == "!p4" {
                priority = .low
                i += 1
                continue
            }

            // 3. Relative offset +Nd (e.g. +3d)
            if lower.hasPrefix("+"), lower.hasSuffix("d"), lower.count >= 3,
               let days = Int(lower.dropFirst().dropLast()), days >= 0 && days <= 365 {
                resolvedDay = calendar.date(byAdding: .day, value: days, to: todayStart)
                i += 1
                continue
            }

            // 4. Consume the full phrase before its final word can resolve to just one day.
            if lower == "day", i + 2 < tokens.count,
               tokens[i + 1].lowercased() == "after",
               tokens[i + 2].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",.;")) == "tomorrow" {
                if i > 0, tokens[i - 1].lowercased() == "the" { kept.removeLast() }
                resolvedDay = calendar.date(byAdding: .day, value: 2, to: todayStart)
                i += 3
                continue
            }
            if lower == "today" {
                resolvedDay = todayStart
                i += 1
                continue
            } else if lower == "tomorrow" || lower == "tmrw" || lower == "tmr" {
                resolvedDay = calendar.date(byAdding: .day, value: 1, to: todayStart)
                i += 1
                continue
            }

            // 5. "next <weekday>" or bare "<weekday>"
            if lower == "next", i + 1 < tokens.count {
                let nextLower = tokens[i + 1].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",.;"))
                if let targetWd = weekdayMap[nextLower] {
                    resolvedDay = nextWeekday(targetWd, from: todayStart, forceNextWeek: true, calendar: calendar)
                    i += 2
                    continue
                }
            } else if let targetWd = weekdayMap[lower] {
                resolvedDay = nextWeekday(targetWd, from: todayStart, forceNextWeek: false, calendar: calendar)
                i += 1
                continue
            }

            // 6. Duration: 15m, 45min, 1h, 2hr, 2hrs
            if durationMinutes == nil, let mins = parseDurationToken(lower) {
                durationMinutes = mins
                i += 1
                continue
            }

            // Read a separate meridiem before interpreting 9:30 as a 24-hour clock.
            if resolvedHourMinute == nil, lower.first?.isNumber == true {
                var clock = lower
                var consumed = 1
                if i + 1 < tokens.count, lower.last?.isNumber == true {
                    let next = tokens[i + 1].lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",.;"))
                    if next == "am" || next == "pm" {
                        clock += next
                        consumed = 2
                    }
                }
                if let hm = parseTimeToken(clock) {
                    if kept.last?.lowercased() == "at" { kept.removeLast() }
                    resolvedHourMinute = hm
                    i += consumed
                    continue
                }
            }

            kept.append(tok)
            i += 1
        }

        // Trim trailing dangling prepositions like "on" or "by" when dates were stripped
        while let last = kept.last?.lowercased(), ["on", "by", "at", "for"].contains(last), kept.count > 1 {
            if resolvedDay != nil || resolvedHourMinute != nil || durationMinutes != nil {
                kept.removeLast()
            } else {
                break
            }
        }

        let cleanTitle = kept.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        let finalTitle = cleanTitle.isEmpty ? trimmed : cleanTitle

        var eventStart: Date?
        if let hm = resolvedHourMinute {
            let baseDay = resolvedDay ?? todayStart
            eventStart = calendar.date(bySettingHour: hm.hour, minute: hm.minute, second: 0, of: baseDay)
            if resolvedDay == nil, let start = eventStart, start < referenceDate {
                // If user typed "9am" at 2pm without a day, advance to tomorrow 9am
                eventStart = calendar.date(byAdding: .day, value: 1, to: start)
            }
        }

        return ParsedQuickAdd(
            cleanTitle: finalTitle,
            priority: priority,
            tags: tags,
            dueDate: resolvedDay ?? eventStart,
            eventStart: eventStart,
            durationMinutes: durationMinutes
        )
    }

    /// EventKit has no writable tag field. Preserve tags entered before a list switch
    /// without changing the editable title or notes on a failed save.
    public static func appleReminderTitle(_ title: String, tags: [String]) -> String {
        var seen = Set(title.split(whereSeparator: \.isWhitespace).map {
            $0.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ",.;"))
        })
        var parts = [title]
        for tag in tags where !tag.isEmpty {
            let token = "#" + tag
            if seen.insert(token.lowercased()).inserted { parts.append(token) }
        }
        return parts.joined(separator: " ")
    }

    private static func nextWeekday(
        _ targetWeekday: Int,
        from todayStart: Date,
        forceNextWeek: Bool,
        calendar: Calendar
    ) -> Date {
        let current = calendar.component(.weekday, from: todayStart)
        var delta = (targetWeekday - current + 7) % 7
        if delta == 0 || forceNextWeek {
            delta = delta == 0 ? 7 : delta
        }
        return calendar.date(byAdding: .day, value: delta, to: todayStart) ?? todayStart
    }

    private static func parseDurationToken(_ lower: String) -> Int? {
        if let m = lower.range(of: #"^(\d{1,3})(m|min|mins)$"#, options: .regularExpression) {
            let digits = lower[m].prefix { $0.isNumber }
            if let val = Int(digits), val >= 5 && val <= 480 { return val }
        }
        if let m = lower.range(of: #"^(\d{1,2})(h|hr|hrs)$"#, options: .regularExpression) {
            let digits = lower[m].prefix { $0.isNumber }
            if let val = Int(digits), val >= 1 && val <= 12 { return val * 60 }
        }
        return nil
    }

    private static func parseTimeToken(_ lower: String) -> (hour: Int, minute: Int)? {
        // 12-hour format: 3pm, 9:30am, 12:15pm
        if let ampmMatch = lower.range(of: #"^(\d{1,2})(?::(\d{2}))?(am|pm)$"#, options: .regularExpression) {
            let str = String(lower[ampmMatch])
            let isPM = str.hasSuffix("pm")
            let body = String(str.dropLast(2))
            let parts = body.split(separator: ":")
            guard let rawHour = Int(parts[0]), (1...12).contains(rawHour) else { return nil }
            let minute = parts.count > 1 ? (Int(parts[1]) ?? -1) : 0
            guard (0...59).contains(minute) else { return nil }
            var hour24 = rawHour % 12
            if isPM { hour24 += 12 }
            return (hour24, minute)
        }
        // 24-hour format: 14:30, 08:15
        if let h24Match = lower.range(of: #"^([01]?\d|2[0-3]):([0-5]\d)$"#, options: .regularExpression) {
            let parts = String(lower[h24Match]).split(separator: ":")
            guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]) else { return nil }
            return (h, m)
        }
        return nil
    }
}
