import Foundation
import Testing
@testable import MeekerCore

struct WidgetTimingTests {
    private func fixture() throws -> (today: Date, tomorrow: Date, next: Date) {
        let calendar = Calendar.current
        let today = try #require(DateFormatting.parseISO("2030-03-10"))
        let tomorrow = try #require(calendar.date(byAdding: .day, value: 1, to: today))
        let next = try #require(calendar.date(byAdding: .day, value: 1, to: tomorrow))
        return (today, tomorrow, next)
    }

    @Test func usesEntryMidnightAcrossClockChanges() throws {
        let (today, tomorrow, next) = try fixture()
        let raw = DateFormatting.ymdString(tomorrow)
        let before = try #require(WidgetTiming.deadline(raw, at: today))
        let same = try #require(WidgetTiming.deadline(raw, at: tomorrow))
        let later = try #require(WidgetTiming.deadline(raw, at: next))
        #expect(before.text == "Tomorrow" && !before.overdue)
        #expect(same.text == "Today" && !same.overdue)
        #expect(later.text == "Yesterday" && later.overdue)
        #expect(WidgetTiming.deadline(nil, at: today) == nil)
        #expect(WidgetTiming.deadline("bad-time", at: today) == nil)
        #expect(WidgetTiming.deadline("2031-03-10", at: today)?.text == DateFormatting.parseISO("2031-03-10")?.formatted(.dateTime.year().month(.abbreviated).day()))
    }

    @Test func localAndAbsoluteTimesKeepTheirWallClock() throws {
        let (today, tomorrow, _) = try fixture()
        let evening = tomorrow.addingTimeInterval(-90)
        let label = "Today · " + evening.formatted(date: .omitted, time: .shortened)
        for value in [DateFormatting.isoString(evening), DateFormatting.localISOString(evening)] {
            let due = try #require(WidgetTiming.deadline(value, at: today))
            #expect(!due.overdue && due.text == label)
            #expect(WidgetTiming.deadline(value, at: tomorrow)?.overdue == true)
        }
    }

    @Test func minutePrecisionMatchesThePlanAndFullTimestamp() throws {
        let (today, tomorrow, next) = try fixture()
        let day = DateFormatting.ymdString(tomorrow)
        let minutes = day + "T09:15"
        let full = minutes + ":00"
        let instant = try #require(DateFormatting.parseISO(full))
        let task = ActionItem(kind: .task, title: "Morning", status: .created, dueDate: minutes)
        #expect(PlanReminder.open(actions: [task], apple: []).first?.date == instant)
        for reference in [today, tomorrow, next] {
            let expected = try #require(WidgetTiming.deadline(full, at: reference))
            #expect(WidgetTiming.deadline(minutes, at: reference) == expected)
        }
        #expect(WidgetTiming.deadline(day + "T09:81", at: today) == nil)
        #expect(WidgetTiming.deadline(day, at: today)?.text == "Tomorrow")
    }

    @Test func ongoingAndAllDayEventsUseActualBoundaries() throws {
        let (today, tomorrow, _) = try fixture()
        let start = tomorrow.addingTimeInterval(-600)
        let end = tomorrow.addingTimeInterval(900)
        let event = ActionItem(kind: .calendarEvent, title: "Evening", status: .scheduled,
                               start: DateFormatting.isoString(start), end: DateFormatting.isoString(end))
        let row = try #require(WidgetAgenda(.init(actionItems: [event])).schedule(at: today).first)
        let endTime = end.formatted(date: .omitted, time: .shortened)
        #expect(WidgetTiming.schedule(row, at: today) == start.formatted(date: .omitted, time: .shortened))
        #expect(WidgetTiming.schedule(row, at: start) == "Now · Ends Tomorrow · " + endTime)
        #expect(WidgetTiming.schedule(row, at: tomorrow) == "Now · Ends " + endTime)
        var floating = event
        floating.allDay = true
        floating.start = DateFormatting.ymdString(tomorrow)
        floating.end = nil
        let day = try #require(WidgetAgenda(.init(actionItems: [floating])).schedule(at: today).first)
        #expect(WidgetTiming.schedule(day, at: today) == "Tomorrow · All day")
        #expect(WidgetTiming.schedule(day, at: tomorrow) == "All day")
        var noEnd = event
        noEnd.end = nil
        let instant = try #require(WidgetAgenda(.init(actionItems: [noEnd])).schedule(at: start).first)
        #expect(WidgetTiming.schedule(instant, at: start) == "Now")
    }

    @Test func widgetSurfaceProfileAdaptsToTintedDesktopAndStandByModes() {
        let full = WidgetSurfaceProfile(isFullColor: true, showsBackground: true)
        #expect(!full.usesTranslucentAccentFill)
        #expect(full.primaryFillOpacity == 1.0)
        #expect(!full.usesHighContrastForeground)

        let tinted = WidgetSurfaceProfile(isFullColor: false, showsBackground: true)
        #expect(tinted.usesTranslucentAccentFill)
        #expect(tinted.primaryFillOpacity < 0.5)
        #expect(tinted.usesHighContrastForeground)

        let standby = WidgetSurfaceProfile(isFullColor: false, showsBackground: false)
        #expect(standby.usesTranslucentAccentFill)
        #expect(standby.usesHighContrastForeground)
        #expect(standby.secondaryFillOpacity > full.secondaryFillOpacity)
    }
}
