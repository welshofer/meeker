import Foundation
import Testing
@testable import MeekerCore

struct DateParsingAndMergeOrderTests {
    @Test func fastISO8601MatchesFoundationAcrossUTCFractionsAndOffsets() throws {
        let standard = ISO8601DateFormatter()
        standard.formatOptions = [.withInternetDateTime]

        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]

        let samples = [
            "1970-01-01T00:00:00Z",
            "1999-12-31T23:59:59Z",
            "2000-02-29T12:00:00Z",
            "2000-03-01T00:00:00Z",
            "2024-02-29T23:59:59.999Z",
            "2026-12-19T09:15:25Z",
            "2026-12-19T09:15:25.5Z",
            "2026-12-19T09:15:25.123Z",
            "2026-12-19T09:15:25.123456Z",
            "2026-12-19T01:15:25-08:00",
            "2026-12-19T14:45:25+05:30",
            "2026-12-19T01:15:25.250-08:00",
            "2026-12-19T09:15:25+0000",
            "2026-12-19T05:15:25-0400",
        ]

        for sample in samples {
            let parsed = try #require(DateFormatting.parseISO(sample), "Expected valid date for \(sample)")
            let expected = try #require(
                fractional.date(from: sample) ?? standard.date(from: sample),
                "Reference formatter failed for \(sample)"
            )
            #expect(abs(parsed.timeIntervalSince1970 - expected.timeIntervalSince1970) < 0.000_5, "Mismatch for \(sample)")
        }

        // Equivalent instants across timezone & fractional formats compare equal.
        let utc = try #require(DateFormatting.parseISO("2026-12-19T09:15:25Z"))
        let utcMillis = try #require(DateFormatting.parseISO("2026-12-19T09:15:25.000Z"))
        let pst = try #require(DateFormatting.parseISO("2026-12-19T01:15:25-08:00"))
        #expect(utc == utcMillis)
        #expect(utc == pst)

        // Invalid / malformed strings match Foundation's exact rejection behavior.
        #expect(DateFormatting.parseISO("") == nil)
        #expect(DateFormatting.parseISO("not-a-date") == nil)
        #expect(DateFormatting.parseISO("2026-13-01T00:00:00Z") == nil)
        #expect(DateFormatting.parseISO("2026-12-19T25:00:00Z") == nil)
        #expect(DateFormatting.parseISO("2025-02-29T00:00:00Z") == standard.date(from: "2025-02-29T00:00:00Z"))
        #expect(DateFormatting.parseISO("2026-04-31T00:00:00Z") == standard.date(from: "2026-04-31T00:00:00Z"))

        // Local date-only and timezone-free ISO strings still fall back cleanly.
        #expect(DateFormatting.parseISO("2026-12-19") != nil)
        #expect(DateFormatting.parseISO("2026-12-19T09:15:25") != nil)
    }

    @Test func mergeSessionsAndActionsOrderEquivalentTimestampsDeterministicallyAndFast() {
        let sameInstantFormats = [
            "2026-12-19T09:15:25Z",
            "2026-12-19T09:15:25.000Z",
            "2026-12-19T01:15:25-08:00",
        ]
        let tiedSessions = sameInstantFormats.enumerated().map { idx, ts in
            MeekerSession(
                id: "sess_\(2 - idx)",
                userId: "u1",
                title: "Session \(idx)",
                rawText: "",
                updatedAt: ts
            )
        }
        let mergedTied = ActionSyncMerger.mergeSessions(local: tiedSessions, remote: [])
        #expect(mergedTied.map(\.id) == ["sess_0", "sess_1", "sess_2"])

        // Merge 500 sessions and 500 actions with fractional ISO timestamps to ensure zero ICU sort stall.
        let baseEpoch: TimeInterval = 1_797_671_725
        let localSessions = (0..<500).map { i in
            MeekerSession(
                id: String(format: "s_%04d", i),
                userId: "u1",
                title: "Session \(i)",
                rawText: "",
                updatedAt: DateFormatting.isoString(Date(timeIntervalSince1970: baseEpoch + Double((i * 37) % 500)))
            )
        }
        let remoteSessions = (0..<500).map { i in
            MeekerSession(
                id: String(format: "s_%04d", i),
                userId: "u1",
                title: "Remote \(i)",
                rawText: "",
                updatedAt: DateFormatting.isoString(Date(timeIntervalSince1970: baseEpoch + Double((i * 37) % 500) + 1))
            )
        }
        let localActions = (0..<500).map { i in
            ActionItem(
                id: String(format: "a_%04d", i),
                sessionId: String(format: "s_%04d", i),
                kind: .task,
                title: "Task \(i)",
                updatedAt: DateFormatting.isoString(Date(timeIntervalSince1970: baseEpoch + Double((i * 53) % 500)))
            )
        }

        let start = Date()
        let mergedSessions = ActionSyncMerger.mergeSessions(local: localSessions, remote: remoteSessions)
        let mergedActions = ActionSyncMerger.mergeActions(local: localActions, remote: localActions)
        let elapsed = Date().timeIntervalSince(start)

        #expect(mergedSessions.count == 500)
        #expect(mergedActions.count == 500)
        #expect(elapsed < 1.0, "Merging 500 sessions + 500 actions took \(elapsed)s")
    }

    @Test func rfc3339StringMatchesFoundationAcrossUTCAndOffsetTimeZones() throws {
        let sample = try #require(DateFormatting.parseISO("2026-12-19T09:15:25Z"))
        let zones: [TimeZone] = [
            try #require(TimeZone(secondsFromGMT: 0)),
            try #require(TimeZone(secondsFromGMT: -8 * 3600)),
            try #require(TimeZone(secondsFromGMT: 5 * 3600 + 1800)),
        ]

        for tz in zones {
            let ref = ISO8601DateFormatter()
            ref.formatOptions = [.withInternetDateTime]
            ref.timeZone = tz
            let expected = ref.string(from: sample)
            let actual = DateFormatting.rfc3339String(sample, timeZone: tz)
            #expect(actual == expected)
            #expect(DateFormatting.parseISO(actual) == sample)
        }
        #expect(DateFormatting.isoString(sample) == "2026-12-19T09:15:25Z")
    }

    @Test func icsExporterFormatsConcurrentlyAndRejectsImpossibleAllDayDates() async throws {
        let generatedAt = try #require(DateFormatting.parseISO("2026-12-24T12:00:00Z"))
        let validTimed = ActionItem(
            id: "evt/unsafe id:1",
            sessionId: "s1",
            kind: .calendarEvent,
            title: "Design Review",
            status: .scheduled,
            start: "2026-12-25T15:30:00Z",
            end: "2026-12-25T16:15:00Z",
            allDay: false
        )
        let validAllDay = ActionItem(
            id: "evt_allday",
            sessionId: "s1",
            kind: .calendarEvent,
            title: "Offsite",
            status: .scheduled,
            start: "2026-12-26",
            end: "2026-12-28",
            allDay: true
        )
        // Negative control: impossible calendar date (Feb 30) must be skipped rather than normalized to March 2.
        let impossibleAllDay = ActionItem(
            id: "evt_bad_date",
            sessionId: "s1",
            kind: .calendarEvent,
            title: "Impossible Day",
            status: .scheduled,
            start: "2026-02-30",
            end: "2026-03-01",
            allDay: true
        )

        let events = [validTimed, validAllDay, impossibleAllDay]
        let expected = ICSExporter.exportCalendar(events: events, generatedAt: generatedAt)
        #expect(expected.contains("UID:evt-unsafe-id-1@meeker.app"))
        #expect(expected.contains("DTSTART:20261225T153000Z"))
        #expect(expected.contains("DTEND:20261225T161500Z"))
        #expect(expected.contains("DTSTART;VALUE=DATE:20261226"))
        #expect(expected.contains("DTEND;VALUE=DATE:20261228"))
        #expect(!expected.contains("Impossible Day"))

        let results = await withTaskGroup(of: String.self) { group in
            for _ in 0..<16 {
                group.addTask {
                    ICSExporter.exportCalendar(events: events, generatedAt: generatedAt)
                }
            }
            var collected: [String] = []
            for await output in group {
                collected.append(output)
            }
            return collected
        }
        #expect(results.count == 16)
        for output in results {
            #expect(output == expected)
        }
    }

    @Test func wholeWordSearchMatcherMatchesWholeWordsAndEscapesSpecialCharacters() throws {
        // Negative controls: empty/whitespace terms produce nil matcher.
        #expect(WholeWordSearchMatcher(term: "") == nil)
        #expect(WholeWordSearchMatcher(term: "   \n\t ") == nil)

        // Whole-word case-insensitive match without hitting substrings ("Jo" must not match "Jordan").
        let jo = try #require(WholeWordSearchMatcher(term: " Jo "))
        #expect(jo.matchCount(in: ["Jo met Jordan and JO at noon", "Jodie"]) == 2)
        #expect(jo.replacingMatches(in: "Jo met Jordan and JO", with: "Joseph") == "Joseph met Jordan and Joseph")

        // Escapes regex metacharacters in search term and `$` / `\` in replacement template.
        let version = try #require(WholeWordSearchMatcher(term: "v1.0"))
        #expect(version.matchCount(in: ["Ship v1.0 now, not v1x0"]) == 1)
        #expect(version.replacingMatches(in: "Ship v1.0 now, not v1x0", with: "$1\\2") == "Ship $1\\2 now, not v1x0")
    }
}
