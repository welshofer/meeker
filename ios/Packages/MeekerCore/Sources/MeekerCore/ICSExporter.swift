import Foundation

/// RFC 5545-compliant iCalendar (.ics) serializer for sharing Meeker calendar events anywhere.
public enum ICSExporter {
    public static func exportCalendar(
        events: [ActionItem],
        calendarName: String = "Meeker Schedule",
        generatedAt: Date = Date()
    ) -> String {
        var lines: [String] = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//Meeker//Meeker iOS Organizer//EN",
            "CALSCALE:GREGORIAN",
            "METHOD:PUBLISH",
            "X-WR-CALNAME:\(escapeText(calendarName))",
        ]

        let stamp = formatUTCDateTime(generatedAt)

        for item in events {
            guard item.kind == .calendarEvent,
                  item.status != .dismissed,
                  item.status != .undone,
                  let startStr = item.start,
                  let startDate = eventDate(startStr, allDay: item.allDay == true) else {
                continue
            }

            let safeUID = sanitizeUID(item.id)
            lines.append("BEGIN:VEVENT")
            lines.append("UID:\(safeUID)@meeker.app")
            lines.append("DTSTAMP:\(stamp)")

            if item.allDay == true {
                // Today stores the first day *after* the event as its end.
                let end = item.end.flatMap { eventDate($0, allDay: true) }
                let exclusiveEnd = end.flatMap { $0 > startDate ? $0 : nil }
                    ?? startDate.addingTimeInterval(86_400)
                lines.append("DTSTART;VALUE=DATE:\(formatAllDayDate(startDate))")
                lines.append("DTEND;VALUE=DATE:\(formatAllDayDate(exclusiveEnd))")
            } else {
                let rawEnd = item.end.flatMap(DateFormatting.parseISO) ?? startDate.addingTimeInterval(1800)
                let startStamp = formatUTCDateTime(startDate)
                let endStamp = formatUTCDateTime(rawEnd)
                // A valid short booking needs no padding. Two instants within the
                // same exported second would otherwise describe a zero-length event.
                let safeEnd = rawEnd > startDate && endStamp != startStamp
                    ? endStamp : formatUTCDateTime(startDate.addingTimeInterval(900))
                lines.append("DTSTART:\(startStamp)")
                lines.append("DTEND:\(safeEnd)")
            }

            lines.append("SUMMARY:\(escapeText(item.title))")
            if !item.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("DESCRIPTION:\(escapeText(item.notes))")
            }
            if let tags = item.tags, !tags.isEmpty {
                let cats = tags.map { escapeText($0) }.joined(separator: ",")
                lines.append("CATEGORIES:\(cats)")
            }
            if let rule = item.recurrence {
                lines.append("RRULE:\(AppleRecurrenceSpec(rule: rule).rruleString)")
            }
            if let deepLink = AppleEventKitLinks.deepLinkURL(forActionId: item.id) {
                lines.append("URL:\(deepLink.absoluteString)")
            }
            if item.allDay != true {
                lines.append("BEGIN:VALARM")
                lines.append("ACTION:DISPLAY")
                lines.append("DESCRIPTION:\(escapeText(item.title))")
                lines.append("TRIGGER:-PT15M")
                lines.append("END:VALARM")
            }
            lines.append("END:VEVENT")
        }

        lines.append("END:VCALENDAR")
        return lines.map(foldLine).joined(separator: "\r\n") + "\r\n"
    }

    public static func writeTemporaryICSFile(
        events: [ActionItem],
        filenameStem: String = "Meeker-Schedule"
    ) throws -> URL {
        let content = exportCalendar(events: events)
        let trimmedStem = filenameStem.trimmingCharacters(in: .whitespacesAndNewlines)
        let strippedStem = sanitizeStem(trimmedStem)
        let cleanStem = strippedStem
            .split(whereSeparator: \.isWhitespace)
            .prefix(6)
            .joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let filename = "\(cleanStem.isEmpty ? "Meeker-Event" : cleanStem).ics"
        return try TemporaryExport.write(Data(content.utf8), filename: filename)
    }

    public static func escapeText(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
    }

    /// Folds an iCalendar content line at 75 UTF-8 octets per RFC 5545 Section 3.1.
    public static func foldLine(_ line: String) -> String {
        guard line.utf8.count > 75 else { return line }
        var folded = ""
        folded.reserveCapacity(line.utf8.count)
        var bytes = 0
        // A single grapheme can exceed the limit. Unfolding restores its scalars exactly.
        for scalar in line.unicodeScalars {
            let count = scalar.utf8.count
            if bytes + count > 75 {
                folded += "\r\n "
                bytes = 1
            }
            folded.unicodeScalars.append(scalar)
            bytes += count
        }
        return folded
    }

    private final class FormatterCache: @unchecked Sendable {
        static let shared = FormatterCache()
        let lock = NSLock()

        let allDayParser: DateFormatter = {
            let parser = DateFormatter()
            parser.locale = Locale(identifier: "en_US_POSIX")
            parser.calendar = Calendar(identifier: .gregorian)
            parser.timeZone = TimeZone(identifier: "UTC")
            parser.dateFormat = "yyyy-MM-dd"
            return parser
        }()

        let utcDateTime: DateFormatter = {
            let fmt = DateFormatter()
            fmt.calendar = Calendar(identifier: .gregorian)
            fmt.timeZone = TimeZone(identifier: "UTC")
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
            return fmt
        }()

        let allDayDate: DateFormatter = {
            let fmt = DateFormatter()
            fmt.calendar = Calendar(identifier: .gregorian)
            fmt.timeZone = TimeZone(identifier: "UTC")
            fmt.locale = Locale(identifier: "en_US_POSIX")
            fmt.dateFormat = "yyyyMMdd"
            return fmt
        }()
    }

    private static let uidUnsafeRegex = try? NSRegularExpression(pattern: #"[^A-Za-z0-9._-]"#)
    private static let stemUnsafeRegex = try? NSRegularExpression(pattern: #"[^A-Za-z0-9\s-]"#)

    private static func sanitizeUID(_ raw: String) -> String {
        guard let regex = uidUnsafeRegex else { return raw }
        return regex.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "-")
    }

    private static func sanitizeStem(_ raw: String) -> String {
        guard let regex = stemUnsafeRegex else { return raw }
        return regex.stringByReplacingMatches(in: raw, range: NSRange(raw.startIndex..., in: raw), withTemplate: "")
    }

    private static func eventDate(_ value: String, allDay: Bool) -> Date? {
        guard allDay else { return DateFormatting.parseISO(value) }
        // Parse the written day in UTC. Local midnight can be skipped by a
        // clock change, and converting an offset timestamp can shift its day.
        let day = String(value.prefix(while: { $0 != "T" }))
        // Foundation can normalize impossible dates such as February 30.
        guard day.count == 10 else { return nil }
        let cache = FormatterCache.shared
        cache.lock.lock()
        defer { cache.lock.unlock() }
        guard let date = cache.allDayParser.date(from: day),
              cache.allDayParser.string(from: date) == day else { return nil }
        return date
    }

    private static func formatUTCDateTime(_ date: Date) -> String {
        let cache = FormatterCache.shared
        cache.lock.lock()
        defer { cache.lock.unlock() }
        return cache.utcDateTime.string(from: date)
    }

    private static func formatAllDayDate(_ date: Date) -> String {
        let cache = FormatterCache.shared
        cache.lock.lock()
        defer { cache.lock.unlock() }
        return cache.allDayDate.string(from: date)
    }
}
