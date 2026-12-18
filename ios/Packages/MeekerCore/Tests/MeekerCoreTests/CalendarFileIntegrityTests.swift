import Foundation
import Testing
@testable import MeekerCore

struct CalendarFileIntegrityTests {
    @Test func timedEventsUseTheSuppliedEndAtSecondPrecision() {
        let cases: [(end: String?, expected: String)] = [
            ("10:05:00Z", "100500"), ("10:14:59Z", "101459"),
            ("10:15:00Z", "101500"), ("10:16:00Z", "101600"),
            ("10:00:01.010Z", "100001"), ("10:00:00.700Z", "101500"),
            ("10:00:00Z", "101500"), ("09:59:00Z", "101500"),
            (nil, "103000"), ("invalid", "103000")
        ]
        for (end, expected) in cases {
            let item = ActionItem(kind: .calendarEvent, title: "Visit", status: .scheduled,
                                  start: "2026-12-21T10:00:00Z", end: end.map { "2026-12-21T" + $0 })
            let file = ICSExporter.exportCalendar(events: [item])
            #expect(file.contains("DTSTART:20261221T100000Z\r\nDTEND:20261221T\(expected)Z\r\n"))
        }
    }

    @Test func unicodeFoldingIsByteExact() {
        let cluster = "x" + String(repeating: "\u{0301}", count: 95)
        let lines = [String(repeating: "a", count: 75), String(repeating: "a", count: 76),
                     "SUMMARY:" + cluster + "🎈", String(repeating: "b", count: 74) + "東" + cluster]
        for line in lines {
            let physical = ICSExporter.foldLine(line).components(separatedBy: "\r\n")
            #expect(physical.allSatisfy { $0.utf8.count <= 75 })
            #expect(physical.dropFirst().allSatisfy { $0.utf8.first == 32 })
            var unfolded = Array(physical[0].utf8)
            for part in physical.dropFirst() { unfolded.append(contentsOf: part.utf8.dropFirst()) }
            #expect(unfolded == Array(line.utf8))
            if line.utf8.count == 75 { #expect(physical.count == 1) }
        }
    }
}
