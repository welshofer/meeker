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
}
