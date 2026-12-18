import Foundation
import Testing
@testable import MeekerCore

struct AllDayExportTests {
    private func export(_ start: String, _ end: String?) -> String {
        let item = ActionItem(kind: .calendarEvent, title: "Trip", status: .scheduled,
                              start: start, end: end, allDay: true)
        return ICSExporter.exportCalendar(events: [item])
    }

    @Test func respectsExclusiveEndsAndCivilDates() {
        let single = export("2026-03-08T00:00:00", "2026-03-09T00:00:00")
        #expect(single.contains("DTSTART;VALUE=DATE:20260308\r\nDTEND;VALUE=DATE:20260309\r\n"))

        let trip = export("2026-12-30T00:00:00+13:00", "2027-01-03T00:00:00+13:00")
        #expect(trip.contains("DTSTART;VALUE=DATE:20261230\r\nDTEND;VALUE=DATE:20270103\r\n"))

        let dates = export("2026-10-31", "2026-11-03")
        #expect(dates.contains("DTSTART;VALUE=DATE:20261031\r\nDTEND;VALUE=DATE:20261103\r\n"))
    }

    @Test func missingOrUnusableEndsSpanOneCalendarDay() {
        for end in [nil, "invalid", "2024-02-27", "2024-02-28T23:00:00-08:00"] {
            let file = export("2024-02-28", end)
            #expect(file.contains("DTSTART;VALUE=DATE:20240228\r\nDTEND;VALUE=DATE:20240229\r\n"))
        }
        #expect(export("2024-12-31", nil).contains("DTEND;VALUE=DATE:20250101\r\n"))
    }

    @Test func allDayDatesDoNotRequireALocalMidnight() {
        // São Paulo advanced straight to 01:00 on this date.
        for start in ["2018-11-04", "2018-11-04T00:00:00"] {
            let file = export(start, "2018-11-05T00:00:00")
            #expect(file.contains("DTSTART;VALUE=DATE:20181104\r\nDTEND;VALUE=DATE:20181105\r\n"))
        }
        #expect(!export("2026-02-30", nil).contains("BEGIN:VEVENT"))
        #expect(export("2026-02-27", "2026-02-30").contains("DTEND;VALUE=DATE:20260228\r\n"))
    }

    @Test func timedEventsStillUseInstants() {
        let item = ActionItem(kind: .calendarEvent, title: "Call", status: .scheduled,
                              start: "2026-12-30T00:00:00+13:00", end: "2026-12-30T01:00:00+13:00")
        let file = ICSExporter.exportCalendar(events: [item])
        #expect(file.contains("DTSTART:20261229T110000Z\r\nDTEND:20261229T120000Z\r\n"))
    }
}
