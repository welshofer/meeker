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

    @Test func reminderDueSchedulePreservesGeofenceAlarmsStripsStaleAbsoluteAlarmsAndHandlesInvalidDates() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: "UTC"))

        let existingAlarms: [AppleReminderDueSchedule.AlarmDescriptor] = [
            .init(hasStructuredLocation: true, hasAbsoluteDate: false),  // 0: geofence
            .init(hasStructuredLocation: false, hasAbsoluteDate: true),  // 1: stale absolute alarm
            .init(hasStructuredLocation: false, hasAbsoluteDate: false), // 2: relative offset alarm
            .init(hasStructuredLocation: true, hasAbsoluteDate: true),   // 3: geofence + date
        ]

        // 1. Clearing dueDate (nil or empty) clears dueDateComponents & strips date/relative alarms while preserving geofences.
        let clearedNil = try #require(AppleReminderDueSchedule(dueDate: nil, dueTime: nil, calendar: cal))
        #expect(clearedNil.dueDateComponents == nil)
        #expect(clearedNil.absoluteAlarmDate == nil)
        #expect(clearedNil.retainedExistingAlarmIndices(from: existingAlarms) == [0, 3])

        let clearedEmpty = try #require(AppleReminderDueSchedule(dueDate: "   ", dueTime: "09:00", calendar: cal))
        #expect(clearedEmpty.dueDateComponents == nil)
        #expect(clearedEmpty.absoluteAlarmDate == nil)
        #expect(clearedEmpty.retainedExistingAlarmIndices(from: existingAlarms) == [0, 3])

        // 2. Date-only dueDate (or explicitly clearing dueTime with "") strips stale absolute alarms while keeping geofence & relative alarms.
        let dateOnly = try #require(AppleReminderDueSchedule(dueDate: "2026-12-25", dueTime: nil, calendar: cal))
        #expect(dateOnly.dueDateComponents?.year == 2026 && dateOnly.dueDateComponents?.day == 25)
        #expect(dateOnly.dueDateComponents?.hour == nil)
        #expect(dateOnly.absoluteAlarmDate == nil)
        #expect(dateOnly.retainedExistingAlarmIndices(from: existingAlarms) == [0, 2, 3])

        let clearedTimeOnTimestamp = try #require(AppleReminderDueSchedule(dueDate: "2026-12-25T14:30:00Z", dueTime: "", calendar: cal))
        #expect(clearedTimeOnTimestamp.dueDateComponents?.hour == nil)
        #expect(clearedTimeOnTimestamp.absoluteAlarmDate == nil)
        #expect(clearedTimeOnTimestamp.retainedExistingAlarmIndices(from: existingAlarms) == [0, 2, 3])

        // 3. Timed reminder (via dueTime OR ISO timestamp with nil dueTime) schedules new absolute alarm and strips old absolute alarm while keeping geofences.
        let timed = try #require(AppleReminderDueSchedule(dueDate: "2026-12-25", dueTime: "09:45", calendar: cal))
        #expect(timed.dueDateComponents?.hour == 9 && timed.dueDateComponents?.minute == 45)
        #expect(timed.absoluteAlarmDate != nil)
        #expect(timed.retainedExistingAlarmIndices(from: existingAlarms) == [0, 2, 3])

        let timedISO = try #require(AppleReminderDueSchedule(dueDate: "2026-12-25T14:30:00Z", dueTime: nil, calendar: cal))
        #expect(timedISO.dueDateComponents?.hour == 14 && timedISO.dueDateComponents?.minute == 30)
        #expect(timedISO.absoluteAlarmDate != nil)

        // 3b. Minute-precision floating task deadlines ("YYYY-MM-DDTHH:MM", 16 chars) parse cleanly without seconds.
        let minutePrecision = try #require(AppleReminderDueSchedule(dueDate: "2026-12-25T09:15", dueTime: nil, calendar: cal))
        #expect(minutePrecision.dueYMD == "2026-12-25")
        #expect(minutePrecision.dueTimeString == "09:15")
        #expect(minutePrecision.absoluteAlarmDate != nil)

        // 3c. Floating dates & times stay anchored to the injected calendar across UTC-, UTC, and UTC+ timezones (no ±1 day host-TZ drift).
        for tzId in ["America/Los_Angeles", "UTC", "Asia/Tokyo"] {
            var tzCal = Calendar(identifier: .gregorian)
            tzCal.timeZone = try #require(TimeZone(identifier: tzId))
            let floatingDay = try #require(AppleReminderDueSchedule(dueDate: "2026-12-25", dueTime: nil, calendar: tzCal))
            #expect(floatingDay.dueYMD == "2026-12-25")
            #expect(floatingDay.dueTimeString == nil)

            let floatingTimed = try #require(AppleReminderDueSchedule(dueDate: "2026-12-25T09:15", dueTime: nil, calendar: tzCal))
            #expect(floatingTimed.dueYMD == "2026-12-25")
            #expect(floatingTimed.dueTimeString == "09:15")
            let fire = try #require(floatingTimed.absoluteAlarmDate)
            let fireComps = tzCal.dateComponents([.year, .month, .day, .hour, .minute], from: fire)
            #expect(fireComps.year == 2026 && fireComps.month == 12 && fireComps.day == 25)
            #expect(fireComps.hour == 9 && fireComps.minute == 15)
        }

        // 4. Negative controls: unparseable dueDate, impossible calendar day (Feb 31), and invalid clock (09:81) all return nil.
        #expect(AppleReminderDueSchedule(dueDate: "not-a-valid-date", dueTime: nil, calendar: cal) == nil)
        #expect(AppleReminderDueSchedule(dueDate: "2026-02-31", dueTime: nil, calendar: cal) == nil)
        #expect(AppleReminderDueSchedule(dueDate: "2026-12-25T09:81", dueTime: nil, calendar: cal) == nil)

        // 5. Existing clock extraction & fallbackDueTime preservation on date-only updates/snoozes.
        let timedComps = DateComponents(year: 2026, month: 12, day: 25, hour: 9, minute: 30)
        #expect(AppleReminderDueSchedule.ymdString(from: timedComps) == "2026-12-25")
        #expect(AppleReminderDueSchedule.clockString(from: timedComps) == "09:30")
        #expect(AppleReminderDueSchedule.clockString(from: DateComponents(year: 2026, month: 12, day: 25)) == nil)
        #expect(AppleReminderDueSchedule.clockString(from: DateComponents(hour: 25, minute: 0)) == nil)

        // Date-only snooze preserves existing 09:30 clock and reschedules alarm onto the new day.
        let preservedSnooze = try #require(
            AppleReminderDueSchedule(dueDate: "2026-12-26", dueTime: nil, fallbackDueTime: "09:30", calendar: cal)
        )
        #expect(preservedSnooze.dueYMD == "2026-12-26")
        #expect(preservedSnooze.dueTimeString == "09:30")
        let preservedFire = try #require(preservedSnooze.absoluteAlarmDate)
        let preservedFireComps = cal.dateComponents([.year, .month, .day, .hour, .minute], from: preservedFire)
        #expect(preservedFireComps.year == 2026 && preservedFireComps.month == 12 && preservedFireComps.day == 26)
        #expect(preservedFireComps.hour == 9 && preservedFireComps.minute == 30)

        // Explicit ISO timestamp or explicit dueTime overrides fallbackDueTime.
        let isoOverride = try #require(
            AppleReminderDueSchedule(dueDate: "2026-12-26T14:15", dueTime: nil, fallbackDueTime: "09:30", calendar: cal)
        )
        #expect(isoOverride.dueTimeString == "14:15")

        let explicitOverride = try #require(
            AppleReminderDueSchedule(dueDate: "2026-12-26", dueTime: "16:45", fallbackDueTime: "09:30", calendar: cal)
        )
        #expect(explicitOverride.dueTimeString == "16:45")

        // Explicit empty dueTime ("") or cleared dueDate (nil) MUST NOT resurrect fallbackDueTime.
        let explicitClearTime = try #require(
            AppleReminderDueSchedule(dueDate: "2026-12-26", dueTime: "", fallbackDueTime: "09:30", calendar: cal)
        )
        #expect(explicitClearTime.dueTimeString == nil)
        #expect(explicitClearTime.absoluteAlarmDate == nil)

        let clearedDueWithFallback = try #require(
            AppleReminderDueSchedule(dueDate: nil, dueTime: nil, fallbackDueTime: "09:30", calendar: cal)
        )
        #expect(clearedDueWithFallback.dueDateComponents == nil)
        #expect(clearedDueWithFallback.absoluteAlarmDate == nil)

        // Malformed fallbackDueTime is safely ignored without failing the valid date-only schedule.
        let invalidFallback = try #require(
            AppleReminderDueSchedule(dueDate: "2026-12-26", dueTime: nil, fallbackDueTime: "99:99", calendar: cal)
        )
        #expect(invalidFallback.dueYMD == "2026-12-26")
        #expect(invalidFallback.dueTimeString == nil)
        #expect(invalidFallback.absoluteAlarmDate == nil)
    }

    @Test func oneShotGateClaimsOnceAndReportsResolvedState() {
        let gate = OneShotGate()
        #expect(!gate.isResolved)
        #expect(gate.claim())
        #expect(gate.isResolved)
        #expect(!gate.claim())
        #expect(gate.isResolved)
    }

    @Test func updatePolicyPreservesNativeNotesAndCustomRecurrenceUnlessExplicitlyCleared() {
        // 1. Existing reminder/event with native notes & non-clearing empty Meeker notes -> preserve native notes
        #expect(
            AppleEventKitUpdatePolicy.resolvedNotes(
                incoming: "",
                existing: "Native Apple Reminders note",
                isExisting: true,
                explicitlyCleared: false,
                emptyFallback: nil
            ) == "Native Apple Reminders note"
        )
        #expect(
            AppleEventKitUpdatePolicy.resolvedNotes(
                incoming: "   \n ",
                existing: "Zoom link: https://example.com",
                isExisting: true,
                explicitlyCleared: false,
                emptyFallback: "Captured with Meeker"
            ) == "Zoom link: https://example.com"
        )

        // 2. Explicit clear removes existing native notes
        #expect(
            AppleEventKitUpdatePolicy.resolvedNotes(
                incoming: "",
                existing: "Native Apple Reminders note",
                isExisting: true,
                explicitlyCleared: true,
                emptyFallback: "Captured with Meeker"
            ) == nil
        )

        // 3. Non-empty incoming notes overwrite existing notes
        #expect(
            AppleEventKitUpdatePolicy.resolvedNotes(
                incoming: "Updated from Meeker",
                existing: "Old native note",
                isExisting: true,
                explicitlyCleared: false,
                emptyFallback: nil
            ) == "Updated from Meeker"
        )

        // 4. Brand-new items use emptyFallback (nil for Reminders, "Captured with Meeker" for Calendar events)
        #expect(
            AppleEventKitUpdatePolicy.resolvedNotes(
                incoming: "",
                existing: nil,
                isExisting: false,
                explicitlyCleared: false,
                emptyFallback: nil
            ) == nil
        )
        #expect(
            AppleEventKitUpdatePolicy.resolvedNotes(
                incoming: "",
                existing: nil,
                isExisting: false,
                explicitlyCleared: false,
                emptyFallback: "Captured with Meeker"
            ) == "Captured with Meeker"
        )

        // 5. Existing linked item with yearly/custom EKRecurrenceRule & nil Meeker recurrence -> preserve
        #expect(
            AppleEventKitUpdatePolicy.recurrenceAction(
                incoming: nil,
                isExisting: true,
                hasExistingRules: true,
                explicitlyCleared: false
            ) == .preserveExisting
        )

        // 6. Explicit clear ("Repeat: Never") strips existing recurrence rules
        #expect(
            AppleEventKitUpdatePolicy.recurrenceAction(
                incoming: nil,
                isExisting: true,
                hasExistingRules: true,
                explicitlyCleared: true
            ) == .clearAll
        )

        // 7. Explicit Meeker recurrence replaces rules with mapped AppleRecurrenceSpec
        #expect(
            AppleEventKitUpdatePolicy.recurrenceAction(
                incoming: .weekdays,
                isExisting: true,
                hasExistingRules: true,
                explicitlyCleared: false
            ) == .replaceWith(AppleRecurrenceSpec(rule: .weekdays))
        )

        // 8. Brand-new item with nil recurrence starts with no recurrence rules
        #expect(
            AppleEventKitUpdatePolicy.recurrenceAction(
                incoming: nil,
                isExisting: false,
                hasExistingRules: false,
                explicitlyCleared: false
            ) == .clearAll
        )
    }

    @Test func excludingSourceDropsLinkedEventAfterTitleRenameOrTimeShift() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: "UTC"))
        let ten = try #require(DateFormatting.parseISO("2026-12-21T10:00:00Z"))
        let eleven = try #require(DateFormatting.parseISO("2026-12-21T11:00:00Z"))

        let staleAppleBlocks = [
            BusyBlock(title: "Design Review", start: ten, end: eleven, sourceIdentifier: "ev-1"),
        ]

        // 1. Renamed linked event must not self-conflict with its stale EventKit snapshot.
        let renamed = ActionItem(
            id: "act_rename",
            kind: .calendarEvent,
            title: "Design Review — Mobile",
            status: .scheduled,
            start: "2026-12-21T10:00:00Z",
            end: "2026-12-21T11:00:00Z",
            allDay: false,
            appleEventId: "ev-1"
        )
        #expect(ScheduleConflictEngine.detectConflict(for: renamed, against: staleAppleBlocks, calendar: cal)?.conflictingTitle == "Design Review")
        let filteredForRename = ScheduleConflictEngine.excludingSource(staleAppleBlocks, identifier: renamed.appleEventId)
        #expect(filteredForRename.isEmpty)
        #expect(ScheduleConflictEngine.detectConflict(for: renamed, against: filteredForRename, calendar: cal) == nil)

        // 2. Time-shifted linked event (>= 60 s) must not self-conflict with its stale EventKit snapshot.
        let shifted = ActionItem(
            id: "act_shift",
            kind: .calendarEvent,
            title: "Design Review",
            status: .scheduled,
            start: "2026-12-21T10:15:00Z",
            end: "2026-12-21T11:15:00Z",
            allDay: false,
            appleEventId: "ev-1"
        )
        #expect(ScheduleConflictEngine.detectConflict(for: shifted, against: staleAppleBlocks, calendar: cal)?.conflictingTitle == "Design Review")
        let filteredForShift = ScheduleConflictEngine.excludingSource(staleAppleBlocks, identifier: shifted.appleEventId)
        #expect(filteredForShift.isEmpty)
        #expect(ScheduleConflictEngine.detectConflict(for: shifted, against: filteredForShift, calendar: cal) == nil)
    }

    @Test func excludingSourceRetainsDistinctSameTitleSameTimeAppleEvent() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: "UTC"))
        let ten = try #require(DateFormatting.parseISO("2026-12-21T10:00:00Z"))
        let eleven = try #require(DateFormatting.parseISO("2026-12-21T11:00:00Z"))

        let linked = ActionItem(
            id: "act_sync",
            kind: .calendarEvent,
            title: "Team Sync",
            status: .scheduled,
            start: "2026-12-21T10:00:00Z",
            end: "2026-12-21T11:00:00Z",
            allDay: false,
            appleEventId: "ev-1"
        )
        let appleBlocks = [
            BusyBlock(title: "Team Sync", start: ten, end: eleven, sourceIdentifier: "ev-1"),
            BusyBlock(title: "Team Sync", start: ten, end: eleven, sourceIdentifier: "ev-2"),
        ]

        let filtered = ScheduleConflictEngine.excludingSource(appleBlocks, identifier: linked.appleEventId)
        #expect(filtered.count == 1)
        #expect(filtered.first?.sourceIdentifier == "ev-2")

        let assessment = try #require(
            ScheduleConflictEngine.detectConflict(for: linked, against: filtered, calendar: cal)
        )
        #expect(assessment.conflictingTitle == "Team Sync")
        #expect(assessment.warning.contains("Team Sync"))
    }

    @Test func excludingSourcePreservesAllBlocksWhenIdentifierIsNilOrEmptyAndDefaultsSourceIdentifierToNil() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = try #require(TimeZone(identifier: "UTC"))
        let ten = try #require(DateFormatting.parseISO("2026-12-21T10:00:00Z"))
        let eleven = try #require(DateFormatting.parseISO("2026-12-21T11:00:00Z"))

        // Legacy 3-argument initializer and busyBlocks(from:) default sourceIdentifier to nil.
        let legacyBlock = BusyBlock(title: "Legacy Block", start: ten, end: eleven)
        #expect(legacyBlock.sourceIdentifier == nil)

        let localEvent = ActionItem(
            id: "act_local",
            kind: .calendarEvent,
            title: "Local Event",
            status: .scheduled,
            start: "2026-12-21T10:00:00Z",
            end: "2026-12-21T11:00:00Z",
            allDay: false
        )
        let extractedLocal = ScheduleConflictEngine.busyBlocks(from: [localEvent])
        #expect(extractedLocal.count == 1)
        #expect(extractedLocal.first?.sourceIdentifier == nil)

        let mixedBlocks = [
            BusyBlock(title: "Linked External", start: ten, end: eleven, sourceIdentifier: "ev-1"),
            legacyBlock,
        ]

        // Nil identifier preserves every block (never matches nil == nil).
        let unlinkedNil = ActionItem(
            id: "act_unlinked_nil",
            kind: .calendarEvent,
            title: "Proposed Meeting",
            status: .pending,
            start: "2026-12-21T10:00:00Z",
            end: "2026-12-21T11:00:00Z",
            allDay: false,
            appleEventId: nil
        )
        let keptForNil = ScheduleConflictEngine.excludingSource(mixedBlocks, identifier: unlinkedNil.appleEventId)
        #expect(keptForNil == mixedBlocks)
        let nilOnlyConflict = try #require(
            ScheduleConflictEngine.detectConflict(
                for: unlinkedNil,
                against: ScheduleConflictEngine.excludingSource([legacyBlock], identifier: nil),
                calendar: cal
            )
        )
        #expect(nilOnlyConflict.conflictingTitle == "Legacy Block")

        // Empty identifier also preserves every block unchanged.
        let unlinkedEmpty = ActionItem(
            id: "act_unlinked_empty",
            kind: .calendarEvent,
            title: "Proposed Meeting",
            status: .pending,
            start: "2026-12-21T10:00:00Z",
            end: "2026-12-21T11:00:00Z",
            allDay: false,
            appleEventId: ""
        )
        let keptForEmpty = ScheduleConflictEngine.excludingSource(mixedBlocks, identifier: unlinkedEmpty.appleEventId)
        #expect(keptForEmpty == mixedBlocks)
        let emptyOnlyConflict = try #require(
            ScheduleConflictEngine.detectConflict(
                for: unlinkedEmpty,
                against: ScheduleConflictEngine.excludingSource([legacyBlock], identifier: ""),
                calendar: cal
            )
        )
        #expect(emptyOnlyConflict.conflictingTitle == "Legacy Block")

        // Filtering by a non-empty identifier removes only that identifier and retains nil-identifier blocks.
        let keptAfterEv1 = ScheduleConflictEngine.excludingSource(mixedBlocks, identifier: "ev-1")
        #expect(keptAfterEv1 == [legacyBlock])
    }
}
