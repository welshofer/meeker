import Foundation
import Testing
@testable import MeekerCore

struct AppleEventKitTests {
    @Test func recurrenceSpecMapsAllMeekerRulesToEventKitAndRFC5545() {
        let daily = AppleRecurrenceSpec(rule: .daily)
        #expect(daily.frequency == .daily && daily.interval == 1 && daily.weekdays.isEmpty)
        #expect(daily.rruleString == "FREQ=DAILY;INTERVAL=1")

        let weekdays = AppleRecurrenceSpec(rule: .weekdays)
        #expect(weekdays.frequency == .weekly && weekdays.weekdays == [2, 3, 4, 5, 6])
        #expect(weekdays.rruleString == "FREQ=WEEKLY;INTERVAL=1;BYDAY=MO,TU,WE,TH,FR")

        let weekly = AppleRecurrenceSpec(rule: .weekly)
        #expect(weekly.frequency == .weekly && weekly.weekdays.isEmpty)

        let monthly = AppleRecurrenceSpec(rule: .monthly)
        #expect(monthly.frequency == .monthly && monthly.rruleString == "FREQ=MONTHLY;INTERVAL=1")
    }

    @Test func eventKitLinksGenerateDeepLinksAndDefaultTimedAlarmsOnly() {
        #expect(AppleEventKitLinks.deepLinkURL(forActionId: "act_9")?.absoluteString == "meeker://today?id=act_9")
        #expect(AppleEventKitLinks.deepLinkURL(forActionId: "   ") == nil)
        #expect(AppleEventKitLinks.defaultAlertOffset(isAllDay: false, existingAlarmCount: 0) == -900)
        #expect(AppleEventKitLinks.defaultAlertOffset(isAllDay: false, existingAlarmCount: 1) == nil)
        #expect(AppleEventKitLinks.defaultAlertOffset(isAllDay: true, existingAlarmCount: 0) == nil)
    }

    @Test func calendarSelectionSkipsReadOnlyDefaultsAndPrefersWritableMatch() {
        let holidays = AppleCalendarCandidate(id: "hol", title: "US Holidays", isWritable: false, isDefault: true)
        let work = AppleCalendarCandidate(id: "work", title: "Work", isWritable: true, isDefault: false)
        let home = AppleCalendarCandidate(id: "home", title: "Home", isWritable: true, isDefault: false)

        #expect(AppleCalendarSelection.selectWritableCalendar(from: [holidays, work, home], preferredId: "hol")?.id == "work")
        #expect(AppleCalendarSelection.selectWritableCalendar(from: [holidays, work, home], preferredId: "home")?.id == "home")
        #expect(AppleCalendarSelection.selectWritableCalendar(from: [holidays]) == nil)

        let sorted = AppleCalendarSelection.sortedWritableCalendars(from: [holidays, work, home])
        #expect(sorted.map(\.id) == ["home", "work"])
    }

    @Test func eventStoreCoalescerAbsorbsRapidICloudSyncBursts() {
        var coalescer = EventStoreChangeCoalescer(windowSeconds: 0.35)
        #expect(coalescer.registerChange(at: 10.00) == 0.35)
        #expect(coalescer.coalescedCount == 0)
        #expect(coalescer.registerChange(at: 10.05) == 0.35)
        #expect(coalescer.registerChange(at: 10.12) == 0.35)
        #expect(coalescer.coalescedCount == 2)
        coalescer.markFlushed()
        #expect(coalescer.registerChange(at: 12.00) == 0.35)
        #expect(coalescer.coalescedCount == 2)
    }

    @Test func icsExporterEmitsRRuleDeepLinkAndTimedVAlarmForAppleCalendar() {
        let timed = ActionItem(
            id: "evt_standup",
            kind: .calendarEvent,
            title: "Morning Standup",
            status: .scheduled,
            start: "2026-12-21T09:00:00Z",
            end: "2026-12-21T09:30:00Z",
            allDay: false,
            recurrence: .weekdays
        )
        let timedICS = ICSExporter.exportCalendar(events: [timed])
        #expect(timedICS.contains("RRULE:FREQ=WEEKLY;INTERVAL=1;BYDAY=MO,TU,WE,TH,FR"))
        #expect(timedICS.contains("URL:meeker://today?id=evt_standup"))
        #expect(timedICS.contains("BEGIN:VALARM"))
        #expect(timedICS.contains("TRIGGER:-PT15M"))

        let allDay = ActionItem(
            id: "evt_dayoff",
            kind: .calendarEvent,
            title: "Holiday",
            status: .scheduled,
            start: "2026-12-25",
            allDay: true
        )
        let allDayICS = ICSExporter.exportCalendar(events: [allDay])
        #expect(!allDayICS.contains("BEGIN:VALARM"))
        #expect(allDayICS.contains("URL:meeker://today?id=evt_dayoff"))
    }

    @Test func eventKitDateSpanKeepsSingleDayAllDayEventsOnOneDayAndPreservesTimeZone() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: "America/Los_Angeles"))

        let singleDayNilEnd = AppleEventKitDateSpan(
            startRaw: "2026-12-25",
            endRaw: nil,
            allDay: true,
            calendar: cal
        )
        #expect(cal.isDate(singleDayNilEnd.startDate, inSameDayAs: singleDayNilEnd.endDate))

        let singleDayExclusiveEnd = AppleEventKitDateSpan(
            startRaw: "2026-12-25",
            endRaw: "2026-12-26",
            allDay: true,
            calendar: cal
        )
        #expect(cal.isDate(singleDayExclusiveEnd.startDate, inSameDayAs: singleDayExclusiveEnd.endDate))

        let twoDayExclusiveEnd = AppleEventKitDateSpan(
            startRaw: "2026-12-25",
            endRaw: "2026-12-27",
            allDay: true,
            calendar: cal
        )
        #expect(cal.dateComponents([.day], from: cal.startOfDay(for: twoDayExclusiveEnd.startDate), to: cal.startOfDay(for: twoDayExclusiveEnd.endDate)).day == 1)

        let timed = AppleEventKitDateSpan(
            startRaw: "2026-12-21T10:00:00Z",
            endRaw: "2026-12-21T10:45:00Z",
            allDay: false,
            timeZoneIdentifier: "America/New_York",
            calendar: cal
        )
        #expect(timed.timeZone?.identifier == "America/New_York")
        #expect(timed.endDate.timeIntervalSince(timed.startDate) == 2700)
    }
}
