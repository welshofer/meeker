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
                  let startDate = DateFormatting.parseISO(startStr) else {
                continue
            }

            let safeUID = item.id.replacingOccurrences(of: #"[^A-Za-z0-9._-]"#, with: "-", options: .regularExpression)
            lines.append("BEGIN:VEVENT")
            lines.append("UID:\(safeUID)@meeker.app")
            lines.append("DTSTAMP:\(stamp)")

            if item.allDay == true {
                let startYMD = formatAllDayDate(startDate)
                let endDate = item.end.flatMap(DateFormatting.parseISO) ?? startDate
                var utcCal = Calendar(identifier: .gregorian)
                utcCal.timeZone = TimeZone(identifier: "UTC")!
                let exclusiveEnd = utcCal.date(byAdding: .day, value: 1, to: max(startDate, endDate)) ?? startDate.addingTimeInterval(86_400)
                lines.append("DTSTART;VALUE=DATE:\(startYMD)")
                lines.append("DTEND;VALUE=DATE:\(formatAllDayDate(exclusiveEnd))")
            } else {
                let rawEnd = item.end.flatMap(DateFormatting.parseISO) ?? startDate.addingTimeInterval(1800)
                let safeEnd = max(rawEnd, startDate.addingTimeInterval(900))
                lines.append("DTSTART:\(formatUTCDateTime(startDate))")
                lines.append("DTEND:\(formatUTCDateTime(safeEnd))")
            }

            lines.append("SUMMARY:\(escapeText(item.title))")
            if !item.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                lines.append("DESCRIPTION:\(escapeText(item.notes))")
            }
            if let tags = item.tags, !tags.isEmpty {
                let cats = tags.map { escapeText($0) }.joined(separator: ",")
                lines.append("CATEGORIES:\(cats)")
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
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-exports", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let cleanStem = filenameStem
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"[^A-Za-z0-9\s-]"#, with: "", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
            .prefix(6)
            .joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let url = dir.appendingPathComponent("\(cleanStem.isEmpty ? "Meeker-Event" : cleanStem).ics")
        try Data(content.utf8).write(to: url, options: [.atomic])
        return url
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
        var chunks: [String] = []
        var current = ""
        var currentBytes = 0
        var limit = 75

        for ch in line {
            let charBytes = String(ch).utf8.count
            if currentBytes + charBytes > limit && !current.isEmpty {
                chunks.append(current)
                current = String(ch)
                currentBytes = charBytes
                limit = 74 // subsequent lines have leading space continuation octet
            } else {
                current.append(ch)
                currentBytes += charBytes
            }
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks.enumerated().map { idx, seg in idx == 0 ? seg : " \(seg)" }.joined(separator: "\r\n")
    }

    private static func formatUTCDateTime(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.timeZone = TimeZone(identifier: "UTC")
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd'T'HHmmss'Z'"
        return fmt.string(from: date)
    }

    private static func formatAllDayDate(_ date: Date) -> String {
        let fmt = DateFormatter()
        fmt.calendar = Calendar(identifier: .gregorian)
        fmt.timeZone = TimeZone(identifier: "UTC")
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "yyyyMMdd"
        return fmt.string(from: date)
    }
}
