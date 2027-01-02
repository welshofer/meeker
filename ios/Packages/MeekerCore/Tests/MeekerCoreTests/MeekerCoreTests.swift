import Foundation
import Testing
@testable import MeekerCore

@Suite("MeekerCore Scribant Logic & Widget Store")
struct MeekerCoreTests {

    @Test("Autonomy consent gate enforces manual, consent, and auto rules")
    func autonomyGate() {
        let commanded = ActionItem(kind: .calendarEvent, title: "Dentist", status: .pending, uncertain: false, explicitCommand: true)
        let mentioned = ActionItem(kind: .calendarEvent, title: "Dentist", status: .pending, uncertain: false, explicitCommand: false)
        let vague = ActionItem(kind: .calendarEvent, title: "Lunch sometime", status: .pending, uncertain: true, explicitCommand: true)
        let undone = ActionItem(kind: .calendarEvent, title: "Dentist", status: .undone, uncertain: false, explicitCommand: true)

        #expect(!AutonomyGate.isAutoExecutable(commanded, mode: .manual, allowUncertain: true))
        #expect(AutonomyGate.isAutoExecutable(commanded, mode: .consent, allowUncertain: false))
        #expect(!AutonomyGate.isAutoExecutable(mentioned, mode: .consent, allowUncertain: true))
        #expect(!AutonomyGate.isAutoExecutable(vague, mode: .consent, allowUncertain: true))
        #expect(AutonomyGate.isAutoExecutable(mentioned, mode: .auto, allowUncertain: false))
        #expect(!AutonomyGate.isAutoExecutable(vague, mode: .auto, allowUncertain: false))
        #expect(AutonomyGate.isAutoExecutable(vague, mode: .auto, allowUncertain: true))
        #expect(!AutonomyGate.isAutoExecutable(undone, mode: .auto, allowUncertain: true))
    }

    @Test("PlanMerger preserves settled status & IDs while refining details")
    func planMergerPreservesAndRefines() {
        let previous = [
            ActionItem(id: "t1", kind: .task, title: "Call plumber", notes: "", status: .created, dueDate: "2026-08-21", externalId: "gtask-1"),
            ActionItem(id: "e1", kind: .calendarEvent, title: "Dentist", status: .undone, start: "2026-08-22T09:00:00"),
        ]
        let incoming = [
            ActionItem(id: "new-t", kind: .task, title: "Call the plumber", notes: "Fix kitchen leak", status: .pending),
            ActionItem(id: "new-e", kind: .calendarEvent, title: "Dentist", status: .pending, start: "2026-08-22T09:00:00"),
            ActionItem(id: "new-t2", kind: .task, title: "Call dentist", status: .pending),
        ]

        let merged = PlanMerger.merge(incoming: incoming, previous: previous)
        #expect(merged.count == 3)

        let plumber = merged.first { $0.id == "t1" }
        #expect(plumber?.status == .created)
        #expect(plumber?.externalId == "gtask-1")
        #expect(plumber?.notes == "Fix kitchen leak")
        #expect(plumber?.dueDate == "2026-08-21")

        let dentistEvent = merged.first { $0.id == "e1" }
        #expect(dentistEvent?.status == .undone)
    }

    @Test("TranscriptCorrector applies fixes and disfluency deletions with running offset")
    func transcriptCorrector() {
        let base = "I went to the stork store tomorow."
        let words = [
            WordToken(text: "I", start: 0, end: 1),
            WordToken(text: "went", start: 2, end: 6),
            WordToken(text: "to", start: 7, end: 9),
            WordToken(text: "the", start: 10, end: 13),
            WordToken(text: "stork", start: 14, end: 19),
            WordToken(text: "store", start: 20, end: 25),
            WordToken(text: "tomorow.", start: 26, end: 34),
        ]
        let fixed = TranscriptCorrector.applyCorrections(base: base, words: words, corrections: [
            TranscriptCorrection(index: 4, from: "stork", to: ""),
            TranscriptCorrection(index: 6, from: "tomorow.", to: "tomorrow"),
        ])
        #expect(fixed == "I went to the store tomorrow.")
    }

    @Test("LocalFallbackParser extracts calendar events, tasks, and search queries offline")
    func localFallbackParser() {
        let text = "Remind me to buy oat milk tomorrow. Schedule dentist Friday at 3pm. Look up best espresso beans in Kyoto."
        let parsed = LocalFallbackParser.analyze(text: text, sessionId: "sess-local")
        #expect(parsed.items.contains { $0.kind == .task && $0.title.lowercased().contains("oat milk") })
        #expect(parsed.items.contains { $0.kind == .calendarEvent && $0.title.lowercased().contains("dentist") })
        #expect(parsed.items.contains { $0.kind == .searchQuery && $0.title.lowercased().contains("kyoto") })
        #expect(!parsed.liveSummary.isEmpty)
    }

    @Test("SharedStore persists state and computes interactive widget snapshots")
    func sharedStoreAndWidgetMutations() {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("meeker-test-\(UUID().uuidString)")
        let store = SharedStore(directoryURL: tmpDir)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let seeded = store.seedStarterDataIfNeeded()
        #expect(seeded.actionItems.count == 4)

        let snap1 = store.buildWidgetSnapshot()
        #expect(snap1.pendingApprovalsCount == 3)
        #expect(snap1.openTasksCount == 2)
        #expect(snap1.nextEvent?.title == "Quick sync with Alex")

        let toggled = store.toggleTaskCompletion(itemId: "act_demo_2")
        #expect(toggled?.status == .completed)

        let approved = store.approveActionLocally(itemId: "act_demo_1", externalId: "evt-99")
        #expect(approved?.status == .scheduled)

        #expect(snap1.autonomyMode == .manual)
        #expect(store.cycleAutonomyMode() == .consent)
        #expect(store.cycleAutonomyMode() == .auto)

        let snap2 = store.buildWidgetSnapshot()
        #expect(snap2.pendingApprovalsCount == 2)
        #expect(snap2.completedTodayCount == 1)
        #expect(snap2.autonomyMode == .auto)
    }

    @Test("AudioChunker splits oversized WAV buffers into valid bounded RIFF chunks conserving PCM bytes")
    func audioChunkerSplitsValidWAV() {
        let pcm = Data((0..<2400).map { UInt8($0 % 251) })
        let wav = AudioChunker.makeSyntheticPCM16WAV(sampleRate: 16_000, pcmPayload: pcm)
        #expect(wav.count == 2444)

        // Small WAV stays untouched
        let untouched = AudioChunker.splitWAV(wav, maxChunkBytes: 4096)
        #expect(untouched.count == 1)
        #expect(untouched[0] == wav)

        // Oversized WAV splits into valid standalone RIFF chunks <= maxChunkBytes
        let chunks = AudioChunker.splitWAV(wav, maxChunkBytes: 1000)
        #expect(chunks.count == 3)

        var reassembledPCM = Data()
        for chunk in chunks {
            #expect(chunk.count <= 1000)
            let meta = AudioChunker.parseWAVMetadata(chunk)
            #expect(meta != nil)
            if let meta {
                #expect(meta.dataSize % meta.blockAlign == 0)
                reassembledPCM.append(chunk.subdata(in: meta.dataOffset..<(meta.dataOffset + meta.dataSize)))
            }
        }
        #expect(reassembledPCM == pcm)
    }

    @Test("CloudSettings caches Firebase ID token until within 5 minutes of expiry")
    func firebaseTokenRefreshWindow() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let freshExp = ISO8601DateFormatter().string(from: now.addingTimeInterval(1800))
        let soonExp = ISO8601DateFormatter().string(from: now.addingTimeInterval(120))
        let pastExp = ISO8601DateFormatter().string(from: now.addingTimeInterval(-60))

        var settings = CloudSettings(firebaseIdToken: "tok_abc", firebaseTokenExpiresAtISO: freshExp)
        #expect(!settings.needsFirebaseTokenRefresh(now: now))

        settings.firebaseTokenExpiresAtISO = soonExp
        #expect(settings.needsFirebaseTokenRefresh(now: now))

        settings.firebaseTokenExpiresAtISO = pastExp
        #expect(settings.needsFirebaseTokenRefresh(now: now))

        settings.firebaseIdToken = nil
        settings.firebaseTokenExpiresAtISO = freshExp
        #expect(settings.needsFirebaseTokenRefresh(now: now))

        #expect(MeekerAPIError.httpError(401, "expired").isUnauthorized)
        #expect(!MeekerAPIError.httpError(500, "boom").isUnauthorized)
    }

    @Test("SharedStore keeps OAuth & Firebase tokens in secure token backend and scrubs plaintext JSON")
    func sharedStoreScrubsTokensFromDiskAndMigratesLegacy() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("meeker-sec-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let tokenBackend = InMemoryTokenBackend()

        let store = SharedStore(directoryURL: tmpDir, tokenStore: tokenBackend)
        store.mutate { state in
            state.cloudSettings.firebaseIdToken = "secret-fb-id-token-991"
            state.cloudSettings.firebaseRefreshToken = "secret-fb-refresh-992"
            state.cloudSettings.googleAccessToken = "secret-google-oauth-993"
            state.cloudSettings.userId = "uid_secure_1"
        }

        let jsonURL = tmpDir.appendingPathComponent("meeker-state-v1.json")
        let rawJSON = try String(contentsOf: jsonURL, encoding: .utf8)
        #expect(!rawJSON.contains("secret-fb-id-token-991"))
        #expect(!rawJSON.contains("secret-fb-refresh-992"))
        #expect(!rawJSON.contains("secret-google-oauth-993"))
        #expect(rawJSON.contains("uid_secure_1"))

        // Fresh SharedStore instance sharing the secure token backend restores all tokens
        let reloaded = SharedStore(directoryURL: tmpDir, tokenStore: tokenBackend).load()
        #expect(reloaded.cloudSettings.firebaseIdToken == "secret-fb-id-token-991")
        #expect(reloaded.cloudSettings.firebaseRefreshToken == "secret-fb-refresh-992")
        #expect(reloaded.cloudSettings.googleAccessToken == "secret-google-oauth-993")

        // Clearing tokens removes them from secure backend
        store.mutate { state in
            state.cloudSettings.firebaseIdToken = nil
            state.cloudSettings.firebaseRefreshToken = nil
            state.cloudSettings.googleAccessToken = nil
        }
        #expect(tokenBackend.read(account: TokenAccount.firebaseIdToken) == nil)
        #expect(tokenBackend.read(account: TokenAccount.firebaseRefreshToken) == nil)
        #expect(tokenBackend.read(account: TokenAccount.googleAccessToken) == nil)

        // Legacy migration: plaintext tokens written directly on disk get moved into backend and scrubbed
        var legacyState = SharedStore.PersistedState()
        legacyState.cloudSettings.firebaseIdToken = "legacy-plain-id-777"
        legacyState.cloudSettings.firebaseRefreshToken = "legacy-plain-ref-778"
        legacyState.cloudSettings.googleAccessToken = "legacy-plain-goog-779"
        let legacyData = try JSONEncoder().encode(legacyState)
        try legacyData.write(to: jsonURL, options: [.atomic])

        let migratedStore = SharedStore(directoryURL: tmpDir, tokenStore: tokenBackend)
        let migrated = migratedStore.load()
        #expect(migrated.cloudSettings.firebaseIdToken == "legacy-plain-id-777")
        #expect(migrated.cloudSettings.firebaseRefreshToken == "legacy-plain-ref-778")
        #expect(migrated.cloudSettings.googleAccessToken == "legacy-plain-goog-779")
        #expect(tokenBackend.read(account: TokenAccount.firebaseIdToken) == "legacy-plain-id-777")

        let postMigrationJSON = try String(contentsOf: jsonURL, encoding: .utf8)
        #expect(!postMigrationJSON.contains("legacy-plain-id-777"))
        #expect(!postMigrationJSON.contains("legacy-plain-ref-778"))
        #expect(!postMigrationJSON.contains("legacy-plain-goog-779"))
    }

    @Test("ActionSyncMerger reconciles local & remote state preserving EventKit IDs, pins, and offline items")
    func actionSyncMergerAndSearchFilter() {
        let local = [
            ActionItem(
                id: "shared-1",
                kind: .calendarEvent,
                title: "Sync with Alex",
                status: .pending,
                appleEventId: "ek-local-42",
                pinned: true,
                updatedAt: "2026-08-21T10:00:00Z"
            ),
            ActionItem(
                id: "local-newer",
                kind: .task,
                title: "Buy espresso beans",
                notes: "Ethiopia natural",
                status: .completed,
                updatedAt: "2026-08-21T12:00:00Z"
            ),
            ActionItem(
                id: "offline-only",
                kind: .task,
                title: "Call Mom",
                status: .pending,
                updatedAt: "2026-08-21T11:00:00Z"
            ),
        ]

        let remote = [
            ActionItem(
                id: "shared-1",
                kind: .calendarEvent,
                title: "Sync with Alex (Confirmed)",
                status: .scheduled,
                externalId: "gcal-99",
                appleEventId: nil,
                pinned: nil,
                updatedAt: "2026-08-21T10:30:00Z"
            ),
            ActionItem(
                id: "local-newer",
                kind: .task,
                title: "Buy espresso beans",
                status: .pending,
                externalId: "gtask-77",
                updatedAt: "2026-08-21T09:00:00Z"
            ),
            ActionItem(
                id: "remote-siri",
                kind: .task,
                title: "Send Q3 deck",
                status: .pending,
                updatedAt: "2026-08-21T13:00:00Z"
            ),
        ]

        let merged = ActionSyncMerger.mergeActions(local: local, remote: remote)
        #expect(merged.count == 4)

        let shared = merged.first { $0.id == "shared-1" }
        #expect(shared?.status == .scheduled)
        #expect(shared?.title == "Sync with Alex (Confirmed)")
        #expect(shared?.appleEventId == "ek-local-42")
        #expect(shared?.pinned == true)
        #expect(shared?.externalId == "gcal-99")

        let newerLocal = merged.first { $0.id == "local-newer" }
        #expect(newerLocal?.status == .completed)
        #expect(newerLocal?.externalId == "gtask-77")

        #expect(merged.contains { $0.id == "offline-only" })
        #expect(merged.contains { $0.id == "remote-siri" })

        let hits = ActionSyncMerger.filterActions(merged, query: "ethiopia beans")
        #expect(hits.count == 1)
        #expect(hits.first?.id == "local-newer")
    }

    @Test("SharedStore snooze advances overdue tasks past today, toggles pins, and computes overdue counts")
    func widgetSnoozeOverdueAndPin() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("meeker-snooze-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = SharedStore(directoryURL: tmpDir, tokenStore: InMemoryTokenBackend())

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let refDate = cal.date(from: DateComponents(year: 2026, month: 8, day: 21, hour: 10, minute: 0))!

        store.mutate { state in
            state.actionItems = [
                ActionItem(id: "t-overdue", kind: .task, title: "File taxes", status: .created, dueDate: "2026-08-15"),
                ActionItem(id: "t-future", kind: .task, title: "Book flights", status: .created, dueDate: "2026-08-25"),
            ]
        }

        let snapBefore = store.buildWidgetSnapshot(referenceDate: refDate)
        #expect(snapBefore.overdueTasksCount == 1)
        #expect(snapBefore.topTasks.first?.id == "t-overdue")

        // Snoozing an overdue task by +1 day must land on tomorrow (2026-08-22), NOT 2026-08-16!
        let snoozedOverdue = store.snoozeTask(itemId: "t-overdue", byDays: 1, referenceDate: refDate)
        #expect(snoozedOverdue?.dueDate == "2026-08-22")

        // Snoozing a future task advances from its existing dueDate (+1 day -> 2026-08-26)
        let snoozedFuture = store.snoozeTask(itemId: "t-future", byDays: 1, referenceDate: refDate)
        #expect(snoozedFuture?.dueDate == "2026-08-26")

        // Pinning the future task sorts it ahead of the earlier task
        let pinned = store.togglePin(itemId: "t-future")
        #expect(pinned?.pinned == true)

        let snapAfter = store.buildWidgetSnapshot(referenceDate: refDate)
        #expect(snapAfter.overdueTasksCount == 0)
        #expect(snapAfter.topTasks.first?.id == "t-future")

        // Backwards-compatible WidgetSnapshot JSON decoding without overdueTasksCount field
        let legacyJSON = #"{"generatedAt":"2026-08-21T10:00:00Z","autonomyMode":"consent","allowUncertain":false,"pendingApprovalsCount":1,"openTasksCount":2,"completedTodayCount":0,"topTasks":[],"pendingApprovals":[],"dailyHeadline":"Hello"}"#
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: Data(legacyJSON.utf8))
        #expect(decoded.overdueTasksCount == 0)
        #expect(decoded.dailyHeadline == "Hello")
    }

    @Test("MarkdownExporter formats structured sessions with checkboxes and omits empty sections")
    func markdownExporterFormatsSessions() {
        let items = [
            ActionItem(id: "e1", kind: .calendarEvent, title: "Design Review", status: .scheduled, start: "2026-08-22T14:00:00"),
            ActionItem(id: "t1", kind: .task, title: "Send slides", status: .completed, dueDate: "2026-08-22"),
            ActionItem(id: "t2", kind: .task, title: "Book train", status: .pending, dueDate: "2026-08-23"),
            ActionItem(id: "q1", kind: .searchQuery, title: "Kyoto weather", status: .completed, condensedAnswer: "Warm and sunny, 28C."),
            ActionItem(id: "d1", kind: .task, title: "Dismissed noise", status: .dismissed),
        ]

        let full = MarkdownExporter.formatSession(
            title: "Trip Planning",
            transcript: "Let's book the train and check Kyoto weather.",
            liveSummary: "- Book train\n- Check weather",
            ideasSummary: "- Prepare for Kyoto trip",
            actionItems: items,
            compaction: CompactionMetrics(rawTokens: 200, compactedTokens: 80, savedTokens: 120, ratioPercent: 60.0)
        )

        #expect(full.contains("# Trip Planning"))
        #expect(full.contains("-60% compacted"))
        #expect(full.contains("## Main Takeaways"))
        #expect(full.contains("## Live Notes"))
        #expect(full.contains("### Schedule"))
        #expect(full.contains("- [x] Send slides"))
        #expect(full.contains("- [ ] Book train *(Due 2026-08-23)*"))
        #expect(full.contains("**Kyoto weather**: Warm and sunny, 28C."))
        #expect(!full.contains("Dismissed noise"))

        let sparse = MarkdownExporter.formatSession(title: "", transcript: "Quick note")
        #expect(sparse.contains("# Meeker Voice Session"))
        #expect(!sparse.contains("## Main Takeaways"))
        #expect(!sparse.contains("## Extracted Actions"))
        #expect(MarkdownExporter.wordCount("one two  three\nfour") == 4)
    }

    @Test("ScheduleConflictEngine detects overlaps, ignores adjacent slots, and rolls over waking hours")
    func scheduleConflictEngineFindsNextFreeSlot() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current

        func dt(_ day: Int, _ hour: Int, _ min: Int) -> Date {
            cal.date(from: DateComponents(year: 2026, month: 9, day: day, hour: hour, minute: min))!
        }

        let blocks = [
            BusyBlock(title: "Standup", start: dt(10, 14, 0), end: dt(10, 14, 30)),
            BusyBlock(title: "Design Sync", start: dt(10, 14, 30), end: dt(10, 15, 15)),
            BusyBlock(title: "Late Dinner", start: dt(10, 19, 30), end: dt(10, 20, 0)),
        ]

        // Overlapping proposed event at 14:15-14:45 -> skips stacked 14:00-15:15 -> lands at 15:15-15:45
        let colliding = ActionItem(
            id: "evt-1",
            kind: .calendarEvent,
            title: "Dentist",
            start: DateFormatting.localISOString(dt(10, 14, 15)),
            end: DateFormatting.localISOString(dt(10, 14, 45))
        )
        let assessment = ScheduleConflictEngine.detectConflict(for: colliding, against: blocks, calendar: cal)
        #expect(assessment?.conflictingTitle == "Standup")
        #expect(assessment?.suggestedStart == dt(10, 15, 15))
        #expect(assessment?.suggestedEnd == dt(10, 15, 45))

        // Back-to-back touching event at 15:15-15:45 has NO conflict
        let adjacent = ActionItem(
            id: "evt-2",
            kind: .calendarEvent,
            title: "Focus Block",
            start: DateFormatting.localISOString(dt(10, 15, 15)),
            end: DateFormatting.localISOString(dt(10, 15, 45))
        )
        #expect(ScheduleConflictEngine.detectConflict(for: adjacent, against: blocks, calendar: cal) == nil)

        // Late-evening conflict at 19:45-20:15 rolls over past 20:00 to next morning 08:00-08:30
        let late = ActionItem(
            id: "evt-3",
            kind: .calendarEvent,
            title: "Evening Call",
            start: DateFormatting.localISOString(dt(10, 19, 45)),
            end: DateFormatting.localISOString(dt(10, 20, 15))
        )
        let rollover = ScheduleConflictEngine.detectConflict(for: late, against: blocks, calendar: cal)
        #expect(rollover?.suggestedStart == dt(11, 8, 0))
        #expect(rollover?.suggestedEnd == dt(11, 8, 30))
    }

    @Test("ActionSyncMerger filters sessions and computes deterministic memory archive stats")
    func sessionFilterAndMemoryStats() {
        let s1 = MeekerSession(
            id: "s1",
            title: "Kyoto Trip Ideas",
            rawText: "We should book shinkansen tickets to Kyoto and stay near Gion with an early morning visit to Arashiyama bamboo grove.",
            liveSummary: "- Book shinkansen to Kyoto\n- Stay near Gion",
            ideasSummary: "- Kyoto itinerary"
        )
        let s2 = MeekerSession(
            id: "s2",
            title: "Q3 Hiring Plan",
            rawText: "Interview two iOS engineers next Tuesday.",
            liveSummary: "- Interview iOS engineers"
        )

        let hits = ActionSyncMerger.filterSessions([s1, s2], query: "gion bamboo")
        #expect(hits.count == 1)
        #expect(hits.first?.id == "s1")
        #expect(ActionSyncMerger.filterSessions([s1, s2], query: "   ").count == 2)

        let stats = ActionSyncMerger.computeLocalMemoryStats(
            sessions: [s1, s2],
            actionItems: [
                ActionItem(kind: .task, title: "Open task", status: .pending),
                ActionItem(kind: .task, title: "Done task", status: .completed),
            ],
            memoryBankConfigured: true
        )
        #expect(stats.sessionCount == 2)
        #expect(stats.openActionsCount == 1)
        #expect(stats.savedTokensEstimate > 0)
        #expect(stats.avgCompactionPercent > 0)
        #expect(stats.memoryBankConfigured == true)

        let emptyStats = ActionSyncMerger.computeLocalMemoryStats(sessions: [], actionItems: [])
        #expect(emptyStats.avgCompactionPercent == 0)
        #expect(emptyStats.totalWords == 0)
    }

    @Test("ResearchMarkdownHTMLConverter renders GFM tables, blockquotes, lists, sources, and escapes raw HTML")
    func researchMarkdownHTMLConverterRendersRichPDFHTML() {
        let markdown = """
        ## Overview
        Tokyo has **world-class** specialty coffee with `light roasts` and *precision pour-overs*.

        | Shop | Neighborhood | Specialty |
        | :--- | :---: | ---: |
        | Glitch Coffee | Jimbocho | Rare single-origin |
        | Koffee Mameya | Omotesando | Omakase tasting |

        > **Pro Tip:** Arrive before 10am to skip lines.

        - [x] Try Ethiopian Geisha
        - [ ] Pick up whole beans

        Check [Glitch](https://glitchcoffee.com) or bad [xss](javascript:alert(1)) and <script>alert(1)</script>.
        """

        let html = ResearchMarkdownHTMLConverter.buildPrintableHTML(
            title: "Best Pour-Over Coffee Shops in Tokyo",
            condensed: "Glitch Coffee and Koffee Mameya lead Tokyo's specialty pour-over scene.",
            detailed: markdown,
            sources: [
                GroundingSource(uri: "https://glitchcoffee.com", title: "Glitch Coffee & Roasters"),
            ]
        )

        #expect(html.contains("<!DOCTYPE html>"))
        #expect(html.contains("Best Pour-Over Coffee Shops in Tokyo"))
        #expect(html.contains("EXECUTIVE SUMMARY"))
        #expect(html.contains("<h2>Overview</h2>"))
        #expect(html.contains("<strong>world-class</strong>"))
        #expect(html.contains("<code>light roasts</code>"))
        #expect(html.contains("<em>precision pour-overs</em>"))
        #expect(html.contains("<table>"))
        #expect(html.contains("<th style=\"text-align:center\">Neighborhood</th>"))
        #expect(html.contains("<td style=\"text-align:left\">Glitch Coffee</td>"))
        #expect(html.contains("<blockquote>"))
        #expect(html.contains("☑"))
        #expect(html.contains("☐"))
        #expect(html.contains("href=\"https://glitchcoffee.com\""))
        #expect(!html.contains("javascript:alert"))
        #expect(!html.contains("<script>"))
        #expect(html.contains("&lt;script&gt;alert(1)&lt;/script&gt;"))
        #expect(html.contains("Grounded Sources"))
        #expect(ResearchMarkdownHTMLConverter.suggestedPDFFilename(for: "Best Pour-Over Coffee Shops in Tokyo?!") == "Best-Pour-Over-Coffee-Shops-in-Tokyo.pdf")
    }

    @Test("CloudSettings googleRefreshToken stays in Keychain and triggers refresh near expiry")
    func googleRefreshTokenKeychainAndExpiryWindow() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("meeker-gref-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let backend = InMemoryTokenBackend()
        let store = SharedStore(directoryURL: tmpDir, tokenStore: backend)

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let freshExp = ISO8601DateFormatter().string(from: now.addingTimeInterval(2400))
        let soonExp = ISO8601DateFormatter().string(from: now.addingTimeInterval(120))

        store.mutate { state in
            state.cloudSettings.googleAccessToken = "g-access-123"
            state.cloudSettings.googleRefreshToken = "g-refresh-secret-999"
            state.cloudSettings.googleTokenExpiresAtISO = freshExp
        }

        let rawJSON = try String(contentsOf: tmpDir.appendingPathComponent("meeker-state-v1.json"), encoding: .utf8)
        #expect(!rawJSON.contains("g-refresh-secret-999"))
        #expect(backend.read(account: TokenAccount.googleRefreshToken) == "g-refresh-secret-999")

        var loaded = SharedStore(directoryURL: tmpDir, tokenStore: backend).load().cloudSettings
        #expect(loaded.googleRefreshToken == "g-refresh-secret-999")
        #expect(!loaded.needsGoogleTokenRefresh(now: now))

        loaded.googleTokenExpiresAtISO = soonExp
        #expect(loaded.needsGoogleTokenRefresh(now: now))

        loaded.googleRefreshToken = nil
        #expect(!loaded.needsGoogleTokenRefresh(now: now))
    }

    @Test("OfflineMutationQueue coalesces redundant edits, supersedes with undo, and persists in SharedStore")
    func offlineMutationQueueCoalescesAndPersists() throws {
        var q: [PendingCloudMutation] = []
        q = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "m1", itemId: "a1", kind: .approve), into: q)
        q = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "m2", itemId: "a1", kind: .complete), into: q)
        q = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "m3", itemId: "a1", kind: .uncomplete), into: q)
        // Approve preserved, complete collapsed into latest uncomplete
        #expect(q.count == 2)
        #expect(q.map(\.kind) == [.approve, .uncomplete])

        // Undo supersedes all prior mutations for a1
        q = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "m4", itemId: "a1", kind: .undo), into: q)
        #expect(q.count == 1)
        #expect(q.first?.kind == .undo)

        // Retry exhaustion drops stuck entry after maxRetries
        for _ in 0...OfflineMutationQueue.maxRetries {
            q = OfflineMutationQueue.markFailed("m4", in: q)
        }
        #expect(q.isEmpty)

        // Legacy PersistedState JSON without pendingMutations decodes cleanly
        let legacyJSON = #"{"sessions":[],"actionItems":[],"preferences":{"autonomyMode":"consent","allowUncertain":false,"enableDiarization":false,"maxSpeakers":2,"syncAppleCalendar":true,"syncAppleReminders":true,"timeZone":"UTC","updatedAt":"2026-08-21T00:00:00Z"},"cloudSettings":{"serverURL":"https://example.com","userId":"u1","googleIosClientId":"","firebaseWebApiKey":"","sandboxMode":true},"widgetFilter":"pending","hasSeededDemo":true}"#
        let decoded = try JSONDecoder().decode(SharedStore.PersistedState.self, from: Data(legacyJSON.utf8))
        #expect(decoded.pendingMutations.isEmpty)
    }

    @Test("ResearchMarkdownHTMLConverter builds general Voice Session printable HTML with custom kicker and escaping")
    func generalSessionPrintableHTML() {
        let html = ResearchMarkdownHTMLConverter.buildDocumentPrintableHTML(
            kicker: "Meeker Voice Session",
            title: "Sprint Retro <Q4>",
            subtitle: "Captured 2026-12-12 · 42 words",
            summaryCalloutLabel: "TAKEAWAYS",
            summaryCalloutText: "Shipped **10 rounds** cleanly.",
            markdownBody: "## Action Items\n- [x] Deploy Cloud Run\n- [ ] Share PDF"
        )
        #expect(html.contains("Meeker Voice Session"))
        #expect(html.contains("Sprint Retro &lt;Q4&gt;"))
        #expect(html.contains("TAKEAWAYS"))
        #expect(html.contains("<strong>10 rounds</strong>"))
        #expect(html.contains("<h2>Action Items</h2>"))
        #expect(html.contains("☑"))
    }

    @Test("ActionPriority infers urgency from natural speech and sorts open tasks ahead of lower priorities")
    func actionPriorityInferenceAndSorting() {
        #expect(ActionPriority.infer(from: "Urgent: pay invoice ASAP") == .urgent)
        #expect(ActionPriority.infer(from: "Important deadline before noon") == .high)
        #expect(ActionPriority.infer(from: "Clean garage someday when I have time") == .low)
        #expect(ActionPriority.infer(from: "Grab oat milk") == .normal)
        #expect(ActionPriority.urgent > ActionPriority.high)

        let parsed = LocalFallbackParser.analyze(text: "Remind me urgently to submit taxes ASAP.", sessionId: "s-prio")
        #expect(parsed.items.first?.effectivePriority == .urgent)

        let state = SharedStore.PersistedState(actionItems: [
            ActionItem(id: "t-norm", kind: .task, title: "Routine errand", status: .created, dueDate: "2026-08-21"),
            ActionItem(id: "t-urg", kind: .task, title: "Critical outage fix", status: .created, dueDate: "2026-08-25", priority: .urgent),
            ActionItem(id: "t-pin", kind: .task, title: "Pinned note", status: .created, dueDate: "2026-09-01", pinned: true),
        ])
        let snap = SharedStore.makeWidgetSnapshot(from: state)
        #expect(snap.topTasks.map(\.id) == ["t-pin", "t-urg", "t-norm"])
    }

    @Test func insertingTemplatesKeepsTheOriginalDraftAndNeverUndoesEdits() {
        for template in CaptureTemplate.presets {
            let empty = template.inserting(into: "", sessionID: "one")
            #expect(empty.draft == template.starterText)
            #expect(empty.previousDraft(ifUnchanged: empty.draft, sessionID: "one") == "")
            let original = "  Café 🏝️\nThings to do  "
            let inserted = template.inserting(into: original, sessionID: "one")
            #expect(inserted.draft == original + "\n" + template.starterText)
            #expect(inserted.previousDraft(ifUnchanged: inserted.draft, sessionID: "one") == original)
            #expect(inserted.previousDraft(ifUnchanged: inserted.draft, sessionID: "two") == nil)
            #expect(inserted.previousDraft(ifUnchanged: inserted.draft + "edit", sessionID: "one") == nil)
            let normalized = inserted.draft.decomposedStringWithCanonicalMapping
            #expect(inserted.previousDraft(ifUnchanged: normalized, sessionID: "one") == nil)
            for ending in ["\n", "\r\n", "\n\n"] {
                let line = original + ending
                #expect(template.inserting(into: line, sessionID: "one").draft == line + template.starterText)
            }
        }
    }

    @Test("CaptureTemplate presets and CaptureUndoSnapshot expiry behave deterministically")
    func captureTemplatesAndUndoSnapshot() {
        #expect(CaptureTemplate.presets.map(\.id) == [
            "brain-dump", "meeting-notes", "daily-standup", "research-brief", "project-outline", "trip-plan"
        ])
        #expect(CaptureTemplate.presets.allSatisfy { !$0.starterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty })

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let emptySnap = CaptureUndoSnapshot(activeSessionId: "s0", transcript: "   \n ", capturedAt: t0)
        #expect(!emptySnap.hasContent)
        #expect(!emptySnap.isRestorable(now: t0))

        let snap = CaptureUndoSnapshot(
            activeSessionId: "s1",
            transcript: "Book flight to Lisbon and schedule architecture sync on Friday afternoon with the mobile leads",
            liveSummary: "- Book flight to Lisbon",
            capturedAt: t0
        )
        #expect(snap.hasContent)
        #expect(snap.isRestorable(now: t0.addingTimeInterval(4)))
        #expect(!snap.isRestorable(now: t0.addingTimeInterval(9)))
        #expect(snap.previewSnippet.hasSuffix("…"))
        #expect(snap.previewSnippet.count <= 48)
    }

    @Test("ProofResult filters meaningful corrections, detects deletions, and validates revertability")
    func proofResultDiffFilteringAndRevertCheck() {
        let proof = ProofResult(
            text: "um call sarah about the quoterly deck",
            corrected: "call Sarah about the quarterly deck",
            corrections: [
                TranscriptCorrection(index: 0, from: "um", to: ""),
                TranscriptCorrection(index: 2, from: "sarah", to: "Sarah"),
                TranscriptCorrection(index: 3, from: "about", to: "about"), // no-op
                TranscriptCorrection(index: 5, from: "quoterly", to: "quarterly"),
            ],
            words: []
        )
        #expect(proof.meaningfulCorrections.count == 3)
        #expect(proof.meaningfulCorrections.first?.isDeletion == true)
        #expect(proof.canRevert == true)

        let unchanged = ProofResult(text: "Already clean", corrected: "Already clean", corrections: [], words: [])
        #expect(unchanged.meaningfulCorrections.isEmpty)
        #expect(unchanged.canRevert == false)

        let missingOriginal = ProofResult(text: nil, corrected: "Clean", corrections: [], words: [])
        #expect(missingOriginal.canRevert == false)
    }

    @Test("MemoryTopicExtractor extracts ranked topics, computes 7-day cadence, and formats full archive Markdown")
    func memoryTopicExtractionCadenceAndArchive() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let ref = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 12))!
        let dayMinus2 = cal.date(byAdding: .day, value: -2, to: ref)!
        let fmt = ISO8601DateFormatter()

        let s1 = MeekerSession(
            id: "s1",
            title: "Kyoto Itinerary Planning",
            rawText: "Need to book shinkansen tickets to Kyoto and review iOS offline maps.",
            liveSummary: "- Kyoto shinkansen booking",
            createdAt: fmt.string(from: dayMinus2),
            updatedAt: fmt.string(from: dayMinus2)
        )
        let s2 = MeekerSession(
            id: "s2",
            title: "Kyoto Coffee & iOS App Polish",
            rawText: "Search best matcha cafes in Kyoto and finish iOS SwiftUI widgets.",
            liveSummary: "- Kyoto matcha cafes\n- iOS widgets",
            createdAt: fmt.string(from: ref),
            updatedAt: fmt.string(from: ref)
        )

        let topics = MemoryTopicExtractor.extractTopTopics(from: [s1, s2], limit: 5)
        #expect(topics.first?.id == "kyoto")
        #expect(topics.first?.sessionCount == 2)
        let iosTopic = topics.first { $0.id == "ios" }
        #expect(iosTopic?.label == "iOS")
        #expect(iosTopic?.sessionCount == 2)
        let hasStopwordTopic = topics.contains { $0.id == "need" || $0.id == "book" }
        #expect(!hasStopwordTopic)

        let cadence = MemoryTopicExtractor.sevenDayCadence(from: [s1, s2], referenceDate: ref, calendar: cal)
        #expect(cadence.count == 7)
        #expect(cadence.last?.id == "2026-12-13")
        #expect(cadence.last?.count == 1)
        #expect(cadence.map(\.count).reduce(0, +) == 2)

        let archive = MemoryTopicExtractor.formatFullArchiveMarkdown(sessions: [s1, s2], actionItems: [], exportedAt: ref)
        #expect(archive.contains("# Meeker Second Brain Archive"))
        #expect(archive.contains("`Kyoto` (2)"))
        #expect(archive.contains("Kyoto Itinerary Planning"))
        #expect(archive.contains("Kyoto Coffee & iOS App Polish"))

        let emptyArchive = MemoryTopicExtractor.formatFullArchiveMarkdown(sessions: [], actionItems: [], exportedAt: ref)
        #expect(emptyArchive.contains("No archived voice sessions yet."))
        #expect(MemoryTopicExtractor.extractTopTopics(from: []).isEmpty)
    }

    @Test("WeeklyDigestBuilder compiles 7-day KPI table, prioritized tasks, deduplicated sources, and handles empty weeks")
    func weeklyDigestBuilderOutputAndEdgeCases() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let ref = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 15))!
        let twoDaysAgo = cal.date(byAdding: .day, value: -2, to: ref)!
        let tenDaysAgo = cal.date(byAdding: .day, value: -10, to: ref)!
        let fmt = ISO8601DateFormatter()

        let recentSess = MeekerSession(
            id: "s-recent",
            title: "Launch Readiness Sync",
            rawText: "We need to finish Cloud Run deployment and verify iOS widgets.",
            ideasSummary: "- Cloud Run deploy\n- Widget check",
            createdAt: fmt.string(from: twoDaysAgo),
            updatedAt: fmt.string(from: twoDaysAgo)
        )
        let staleSess = MeekerSession(
            id: "s-old",
            title: "Ancient Brainstorm",
            rawText: "Old note from ten days ago",
            createdAt: fmt.string(from: tenDaysAgo),
            updatedAt: fmt.string(from: tenDaysAgo)
        )

        let src = GroundingSource(uri: "https://cloud.google.com/run", title: "Cloud Run Docs")
        let items: [ActionItem] = [
            ActionItem(id: "t-done", kind: .task, title: "Ship Round 23", status: .completed, updatedAt: fmt.string(from: twoDaysAgo)),
            ActionItem(id: "t-urg", kind: .task, title: "Verify TLS certs", status: .created, dueDate: "2026-12-14", priority: .urgent, tags: ["infra"]),
            ActionItem(id: "e-1", kind: .calendarEvent, title: "Demo Review", status: .scheduled, start: "2026-12-14T10:00:00Z"),
            ActionItem(id: "q-1", kind: .searchQuery, title: "Cloud Run cold starts", status: .completed, condensedAnswer: "Min instances eliminate cold starts.", sources: [src, src], updatedAt: fmt.string(from: ref)),
        ]

        let digest = WeeklyDigestBuilder.build(sessions: [recentSess, staleSess], actionItems: items, referenceDate: ref, calendar: cal)
        #expect(digest.sessionsCount == 1)
        #expect(digest.completedTasksCount == 1)
        #expect(digest.openTasksCount == 1)
        #expect(digest.upcomingEventsCount == 1)
        #expect(digest.researchBriefsCount == 1)
        #expect(digest.sources.count == 1)
        #expect(digest.markdownBody.contains("## Week at a Glance"))
        #expect(digest.markdownBody.contains("50% completion rate"))
        #expect(digest.markdownBody.contains("`URGENT`"))
        #expect(digest.markdownBody.contains("`#infra`"))
        #expect(digest.markdownBody.contains("Launch Readiness Sync"))
        #expect(!digest.markdownBody.contains("Ancient Brainstorm"))

        let empty = WeeklyDigestBuilder.build(sessions: [], actionItems: [], referenceDate: ref, calendar: cal)
        #expect(empty.sessionsCount == 0)
        #expect(empty.executiveSummary.contains("Quiet week"))
        #expect(!empty.markdownBody.isEmpty)
    }

    @Test("SharedStore quarantines corrupt disk JSON as read-only while preserving Keychain tokens")
    func sharedStoreCorruptJSONRecovery() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("meeker-corrupt-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)

        let backend = InMemoryTokenBackend()
        backend.write("saved-id-token", account: TokenAccount.firebaseIdToken)
        backend.write("saved-g-refresh", account: TokenAccount.googleRefreshToken)

        let corruptBytes = Data("{corrupted-truncated-json".utf8)
        let stateURL = tmpDir.appendingPathComponent("meeker-state-v1.json")
        try corruptBytes.write(to: stateURL)

        let store = SharedStore(directoryURL: tmpDir, tokenStore: backend)
        let recovered = store.load()
        #expect(recovered.isReadOnlySnapshot)
        #expect(recovered.isCorruptSnapshot)
        #expect(recovered.sessions.isEmpty)
        #expect(backend.read(account: TokenAccount.firebaseIdToken) == "saved-id-token")
        #expect(backend.read(account: TokenAccount.googleRefreshToken) == "saved-g-refresh")

        // Subsequent mutation must refuse to overwrite the corrupt file on disk.
        let attempted = store.mutate { $0.sessions.append(MeekerSession(id: "healed", title: "Fresh", rawText: "Should not overwrite")) }
        #expect(attempted.isReadOnlySnapshot)
        #expect(try Data(contentsOf: stateURL) == corruptBytes)
        let quarantined = try FileManager.default.contentsOfDirectory(at: tmpDir, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("meeker-state-v1.corrupt-") && $0.pathExtension == "json" }
        #expect(quarantined.count == 1)
        #expect(try Data(contentsOf: try #require(quarantined.first)) == corruptBytes)
    }

    @Test("ResearchMarkdownHTMLConverter handles CJK, emoji, unclosed code fences, malformed pipe tables, and hyphen filenames")
    func researchHTMLUnicodeAndMalformedMarkdownEdgeCases() {
        let gnarlyMarkdown = """
        ## 東京抹茶 ☕️ & "Quotes"
        | Incomplete | Pipe | Header |
        Plain paragraph right after a malformed pipe line without separator.

        ```swift
        let unclosed = "still renders safely <tag>"
        """

        let html = ResearchMarkdownHTMLConverter.buildPrintableHTML(
            title: "東京抹茶 ☕️ Brief",
            condensed: "Top Kyoto & Tokyo matcha picks.",
            detailed: gnarlyMarkdown,
            sources: nil
        )
        #expect(html.contains("東京抹茶 ☕️"))
        #expect(html.contains("&amp;"))
        #expect(html.contains("<pre><code>"))
        #expect(html.contains("&lt;tag&gt;"))
        #expect(ResearchMarkdownHTMLConverter.suggestedPDFFilename(for: "   --- ??? ---  ") == "Meeker-Research-Brief.pdf")
        #expect(ResearchMarkdownHTMLConverter.suggestedPDFFilename(for: "東京抹茶") == "Meeker-Research-Brief.pdf")
    }

    @Test("OfflineMutationQueue caps at maxQueueSize keeping newest entries and isolates distinct items")
    func offlineMutationQueueCapAndIsolation() {
        var queue: [PendingCloudMutation] = []
        let total = OfflineMutationQueue.maxQueueSize + 25
        for i in 0..<total {
            queue = OfflineMutationQueue.enqueue(
                PendingCloudMutation(id: "m-\(i)", itemId: "item-\(i)", kind: .approve),
                into: queue
            )
        }
        #expect(queue.count == OfflineMutationQueue.maxQueueSize)
        #expect(queue.first?.itemId == "item-25")
        #expect(queue.last?.itemId == "item-\(total - 1)")

        // Undo on item-25 removes only item-25's prior mutations, leaving item-26 untouched
        queue = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "m-undo", itemId: "item-25", kind: .undo), into: queue)
        let hasItem26Approve = queue.contains { $0.itemId == "item-26" && $0.kind == .approve }
        let item25KindsAfterUndo = queue.filter { $0.itemId == "item-25" }.map(\.kind)
        #expect(hasItem26Approve)
        #expect(item25KindsAfterUndo == [.undo])

        // Dismiss on item-26 supersedes its prior approve cleanly while leaving item-25 intact
        queue = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "m-dismiss", itemId: "item-26", kind: .dismiss), into: queue)
        let item26KindsAfterDismiss = queue.filter { $0.itemId == "item-26" }.map(\.kind)
        let item25KindsAfterDismiss = queue.filter { $0.itemId == "item-25" }.map(\.kind)
        #expect(item26KindsAfterDismiss == [.dismiss])
        #expect(item25KindsAfterDismiss == [.undo])
    }

    @Test("ScheduleConflictEngine touching slots do not conflict and AudioChunker passes non-WAV buffers through safely")
    func scheduleBoundaryAndAudioChunkerPassthrough() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        func utc(_ hour: Int, _ min: Int = 0) -> Date {
            cal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: hour, minute: min))!
        }

        let existing = [BusyBlock(title: "Standup", start: utc(9, 0), end: utc(9, 30))]
        let touching = ActionItem(
            id: "evt-touch",
            kind: .calendarEvent,
            title: "Design Review",
            start: DateFormatting.localISOString(utc(9, 30)),
            end: DateFormatting.localISOString(utc(10, 0))
        )
        #expect(ScheduleConflictEngine.detectConflict(for: touching, against: existing, calendar: cal) == nil)

        // Non-WAV / arbitrary binary buffer passes through untouched as a single chunk
        let nonWav = Data("NOT_A_RIFF_WAV_PAYLOAD_12345".utf8)
        let chunks = AudioChunker.splitWAV(nonWav, maxChunkBytes: 10)
        #expect(chunks.count == 1)
        #expect(chunks.first == nonWav)
    }

    @Test("MeekerAPIClient parses HTTP 429 Retry-After, retries transient GET 503s, and percent-encodes PATCH paths")
    func apiClientRateLimitRetryAndPatch() async throws {
        final class StubProtocol: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

            static func setHandler(_ block: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) {
                lock.lock()
                defer { lock.unlock() }
                handler = block
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                Self.lock.lock()
                let fn = Self.handler
                Self.lock.unlock()
                guard let fn else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                    return
                }
                do {
                    let (resp, data) = try fn(request)
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: data)
                    client?.urlProtocolDidFinishLoading(self)
                } catch {
                    client?.urlProtocol(self, didFailWithError: error)
                }
            }

            override func stopLoading() {}
        }

        final class Counter: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() -> Int {
                lock.lock()
                defer { lock.unlock() }
                value += 1
                return value
            }
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StubProtocol.self]
        let mockSession = URLSession(configuration: cfg)
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.test", userId: "u1"),
            session: mockSession,
            maxGetRetries: 2,
            baseRetryDelayNanos: 1_000_000
        )

        // 1. Transient 503 on GET /api/config recovers automatically on attempt 2
        let attempts = Counter()
        StubProtocol.setHandler { req in
            let n = attempts.increment()
            if n == 1 {
                let r = HTTPURLResponse(url: req.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
                return (r, Data(#"{"error":"Cold start"}"#.utf8))
            }
            let r = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (r, Data(#"{"service":"meeker-cloud","model":"gemini-4-hydrogen","store":"firestore","firebaseReady":true}"#.utf8))
        }
        let config = try await client.fetchConfig()
        #expect(config.service == "meeker-cloud")
        #expect(attempts.increment() == 3) // 2 attempts made

        // 2. HTTP 429 parses Retry-After header into .rateLimited
        StubProtocol.setHandler { req in
            let r = HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "17"])!
            return (r, Data(#"{"error":"Slow down"}"#.utf8))
        }
        do {
            _ = try await client.searchGrounded(query: "test")
            Issue.record("Expected rateLimited error")
        } catch let err as MeekerAPIError {
            if case .rateLimited(let secs, _) = err {
                #expect(secs == 17)
                #expect(err.isRateLimited)
            } else {
                Issue.record("Unexpected MeekerAPIError: \(err)")
            }
        }

        // 3. PATCH percent-encodes special IDs and never retries POST 503
        StubProtocol.setHandler { req in
            #expect(req.httpMethod == "PATCH")
            #expect(req.url?.absoluteString.contains("act%201%2F2") == true)
            let r = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (r, Data(#"{"item":{"id":"act 1/2","userId":"u1","sessionId":"s1","kind":"task","title":"Updated","notes":"","status":"created","uncertain":false,"explicitCommand":true,"createdAt":"2026-12-13T00:00:00Z","updatedAt":"2026-12-13T00:00:00Z"}}"#.utf8))
        }
        let patched = try await client.patchAction(id: "act 1/2", patch: ActionItemPatch(title: "Updated", pinned: true))
        #expect(patched.item?.title == "Updated")
    }

    @Test("NaturalDateQuickParser extracts clean titles, #tags, !priority, relative dates, times, and durations")
    func naturalDateQuickParserTokens() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        // Sunday, Dec 13, 2026 at 10:00 UTC
        let ref = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 10, minute: 0))!

        let task = NaturalDateQuickParser.parse("Submit Q4 expenses tomorrow #finance #Work !urgent", referenceDate: ref, calendar: cal)
        #expect(task.cleanTitle == "Submit Q4 expenses")
        #expect(task.priority == .urgent)
        #expect(task.tags == ["finance", "work"])
        #expect(task.dueDate.map { cal.dateComponents([.year, .month, .day], from: $0) } == DateComponents(year: 2026, month: 12, day: 14))

        let event = NaturalDateQuickParser.parse("Dentist appointment Friday at 3:30pm 45m #health", referenceDate: ref, calendar: cal)
        #expect(event.cleanTitle == "Dentist appointment")
        #expect(event.durationMinutes == 45)
        #expect(event.tags == ["health"])
        let startComps = event.eventStart.map { cal.dateComponents([.year, .month, .day, .hour, .minute], from: $0) }
        #expect(startComps == DateComponents(year: 2026, month: 12, day: 18, hour: 15, minute: 30))

        let plain = NaturalDateQuickParser.parse("Buy fresh sourdough bread", referenceDate: ref, calendar: cal)
        #expect(plain.cleanTitle == "Buy fresh sourdough bread")
        #expect(!plain.hasDetectedTokens)
    }

    @Test("RecurrenceRule computes daily, weekdays, weekly, and month-end clamped dates and spawns next occurrence")
    func recurrenceRuleCadencesAndSpawning() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let fri = cal.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 9))! // Friday
        let jan31 = cal.date(from: DateComponents(year: 2026, month: 1, day: 31, hour: 9))!

        #expect(RecurrenceRule.daily.nextDueDate(after: "2026-12-18", referenceDate: fri, calendar: cal) == "2026-12-19")
        #expect(RecurrenceRule.weekdays.nextDueDate(after: "2026-12-18", referenceDate: fri, calendar: cal) == "2026-12-21") // skips Sat/Sun -> Mon
        #expect(RecurrenceRule.weekly.nextDueDate(after: "2026-12-18", referenceDate: fri, calendar: cal) == "2026-12-25")
        #expect(RecurrenceRule.monthly.nextDueDate(after: "2026-01-31", referenceDate: jan31, calendar: cal) == "2026-02-28")

        let recurring = ActionItem(
            id: "t-rec",
            kind: .task,
            title: "Weekly team sync notes",
            status: .created,
            dueDate: "2026-12-18",
            priority: .high,
            tags: ["work"],
            recurrence: .weekly
        )
        let spawned = RecurrenceRule.spawnNextOccurrence(from: recurring, referenceDate: fri, calendar: cal)
        #expect(spawned != nil)
        #expect(spawned?.id != recurring.id)
        #expect(spawned?.dueDate == "2026-12-25")
        #expect(spawned?.priority == .high)
        #expect(spawned?.tags == ["work"])
        #expect(spawned?.recurrence == .weekly)

        let oneOff = ActionItem(kind: .task, title: "One-off errand", status: .created)
        #expect(RecurrenceRule.spawnNextOccurrence(from: oneOff, referenceDate: fri, calendar: cal) == nil)
    }

    @Test("FocusSessionState counts down, freezes on pause, resumes seamlessly, extends, and clamps at 00:00")
    func focusSessionTimerMath() {
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let focus = FocusSessionState(itemId: "t1", itemTitle: "Write RFC", durationSeconds: 25 * 60, startedAt: t0)
        #expect(focus.formattedRemaining(at: t0) == "25:00")
        #expect(focus.remainingSeconds(at: t0.addingTimeInterval(300)) == 20 * 60)
        #expect(focus.formattedRemaining(at: t0.addingTimeInterval(300)) == "20:00")

        let paused = focus.paused(at: t0.addingTimeInterval(300))
        #expect(paused.isPaused)
        #expect(paused.remainingSeconds(at: t0.addingTimeInterval(900)) == 20 * 60)

        let resumed = paused.resumed(at: t0.addingTimeInterval(900))
        #expect(!resumed.isPaused)
        #expect(resumed.remainingSeconds(at: t0.addingTimeInterval(960)) == 19 * 60)

        let extended = resumed.extended(bySeconds: 5 * 60, at: t0.addingTimeInterval(960))
        #expect(extended.remainingSeconds(at: t0.addingTimeInterval(960)) == 24 * 60)
        #expect(extended.isFinished(at: t0.addingTimeInterval(960 + 25 * 60)))
        #expect(extended.formattedRemaining(at: t0.addingTimeInterval(960 + 25 * 60)) == "00:00")
        #expect(extended.progress(at: t0.addingTimeInterval(960 + 25 * 60)) == 1.0)
    }

    @Test("ScheduleConflictEngine groups agenda by day and computes merged open focus gaps")
    func agendaDayGroupingAndFreeFocusGaps() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        func utc(_ day: Int, _ hour: Int, _ min: Int = 0) -> Date {
            cal.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour, minute: min))!
        }

        let ref = utc(13, 8, 0)
        let iso = ISO8601DateFormatter()
        // Two overlapping events today (09:00-10:30 & 10:00-11:00) + afternoon 14:00-15:00 + 15:15-16:00 (15m tiny gap filtered out)
        let e1 = ActionItem(id: "e1", kind: .calendarEvent, title: "Standup", start: iso.string(from: utc(13, 9, 0)), end: iso.string(from: utc(13, 10, 30)))
        let e2 = ActionItem(id: "e2", kind: .calendarEvent, title: "Overlap Sync", start: iso.string(from: utc(13, 10, 0)), end: iso.string(from: utc(13, 11, 0)))
        let e3 = ActionItem(id: "e3", kind: .calendarEvent, title: "Demo", start: iso.string(from: utc(13, 14, 0)), end: iso.string(from: utc(13, 15, 0)))
        let e4 = ActionItem(id: "e4", kind: .calendarEvent, title: "Retro", start: iso.string(from: utc(13, 15, 15)), end: iso.string(from: utc(13, 16, 0)))
        let tomorrowEvt = ActionItem(id: "e5", kind: .calendarEvent, title: "Dentist", start: iso.string(from: utc(14, 11, 0)), end: iso.string(from: utc(14, 12, 0)))

        let sections = ScheduleConflictEngine.groupAgendaByDay(
            events: [tomorrowEvt, e3, e1, e4, e2],
            referenceDate: ref,
            workStartHour: 8,
            workEndHour: 18,
            minGapMinutes: 45,
            calendar: cal
        )
        #expect(sections.count == 2)
        #expect(sections[0].title == "Today")
        #expect(sections[0].events.count == 4)
        // Gaps on Dec 13 within 08:00..18:00: 08:00-09:00 (60m), 11:00-14:00 (180m), 16:00-18:00 (120m). 15m gap is filtered out!
        #expect(sections[0].freeGaps.map(\.durationMinutes) == [60, 180, 120])
        #expect(sections[1].title == "Tomorrow")
    }

    @Test("ICSExporter emits RFC 5545 VCALENDAR with CRLF, escaped TEXT, all-day exclusive end, and 75-octet line folding")
    func icsExporterRFC5545Compliance() {
        let timed = ActionItem(
            id: "evt_1",
            kind: .calendarEvent,
            title: "Design Sync, Q4; Mobile & Cloud",
            notes: "Agenda line 1\nBring notes\\slides and review the very long roadmap paragraph that easily exceeds seventy-five UTF-8 octets for folding verification.",
            status: .scheduled,
            start: "2026-12-15T15:00:00Z",
            end: "2026-12-15T16:30:00Z",
            allDay: false,
            tags: ["work", "design"]
        )
        let allDay = ActionItem(
            id: "evt_2",
            kind: .calendarEvent,
            title: "Kyoto Offsite",
            status: .scheduled,
            start: "2026-12-20T00:00:00Z",
            allDay: true
        )
        let ignoredTask = ActionItem(id: "t_1", kind: .task, title: "Should not appear in ICS", status: .created)

        let ics = ICSExporter.exportCalendar(
            events: [timed, allDay, ignoredTask],
            generatedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )

        #expect(ics.contains("BEGIN:VCALENDAR\r\n"))
        #expect(ics.contains("END:VCALENDAR\r\n"))
        #expect(ics.contains("SUMMARY:Design Sync\\, Q4\\; Mobile & Cloud\r\n"))
        #expect(ics.contains("DTSTART:20261215T150000Z\r\n"))
        #expect(ics.contains("DTEND:20261215T163000Z\r\n"))
        #expect(ics.contains("CATEGORIES:work,design\r\n"))
        #expect(ics.contains("DTSTART;VALUE=DATE:20261220\r\n"))
        #expect(ics.contains("DTEND;VALUE=DATE:20261221\r\n"))
        #expect(!ics.contains("Should not appear in ICS"))
        // Every individual CRLF-delimited line must be <= 75 UTF-8 octets
        let rawLines = ics.components(separatedBy: "\r\n").filter { !$0.isEmpty }
        #expect(rawLines.allSatisfy { $0.utf8.count <= 75 })
    }

    @Test("ResearchMarkdownHTMLConverter splits ## sections while ignoring fenced code blocks and estimates read time")
    func markdownSectionSplittingAndReadTime() {
        let md = """
        Intro paragraph before first section.

        ## Overview
        Core findings here.

        ```bash
        ## Not a real section heading inside code fence
        echo "hello"
        ```

        ## Actionable Next Steps
        - Step one
        - Step two
        """
        let slices = ResearchMarkdownHTMLConverter.splitSections(md)
        #expect(slices.count == 3)
        #expect(slices[0].heading == nil)
        #expect(slices[1].heading == "Overview")
        #expect(slices[1].markdown.contains("## Not a real section heading"))
        #expect(slices[2].heading == "Actionable Next Steps")
        #expect(ResearchMarkdownHTMLConverter.estimatedReadMinutes(for: md) == 1)
        #expect(ResearchMarkdownHTMLConverter.estimatedReadMinutes(for: Array(repeating: "word", count: 500).joined(separator: " ")) == 3)
    }

    @Test("MeekerAPIClient never auto-retries non-idempotent POST 503 responses")
    func apiClientPostNeverRetries503() async {
        final class PostStubProtocol: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) private static var count = 0
            static func reset() { lock.lock(); defer { lock.unlock() }; count = 0 }
            static func currentCount() -> Int { lock.lock(); defer { lock.unlock() }; return count }
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                Self.lock.lock()
                Self.count += 1
                Self.lock.unlock()
                let r = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: r, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(#"{"error":"Busy"}"#.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }

        PostStubProtocol.reset()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [PostStubProtocol.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.test", userId: "u1"),
            session: URLSession(configuration: cfg),
            maxGetRetries: 3,
            baseRetryDelayNanos: 1_000_000
        )

        do {
            _ = try await client.approveAction(id: "act_once")
            Issue.record("Expected HTTP 503 error")
        } catch let err as MeekerAPIError {
            #expect(err.isTransient)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(PostStubProtocol.currentCount() == 1)
    }

    @Test("NaturalDateQuickParser handles past-time rollover, 24h times, +Nd offsets, and 6-tag deduplication cap")
    func naturalDateQuickParserEdgeCases() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let ref = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 14, minute: 0))!

        // Past time "9am" at 14:00 rolls forward to Dec 14 09:00
        let morning = NaturalDateQuickParser.parse("Coffee chat 9am", referenceDate: ref, calendar: cal)
        #expect(morning.eventStart.map { cal.dateComponents([.day, .hour], from: $0) } == DateComponents(day: 14, hour: 9))

        // 24-hour clock + +5d offset
        let offset = NaturalDateQuickParser.parse("Deploy check +5d 16:45 2h", referenceDate: ref, calendar: cal)
        #expect(offset.durationMinutes == 120)
        #expect(offset.eventStart.map { cal.dateComponents([.day, .hour, .minute], from: $0) } == DateComponents(day: 18, hour: 16, minute: 45))

        // Tag cap (<= 6) & dedupe + non-empty cleanTitle fallback on tag-only input
        let tagHeavy = NaturalDateQuickParser.parse("Review #a #b #a #c #d #e #f #g", referenceDate: ref, calendar: cal)
        #expect(tagHeavy.tags == ["a", "b", "c", "d", "e", "f"])
        let onlyTags = NaturalDateQuickParser.parse("#solo", referenceDate: ref, calendar: cal)
        #expect(onlyTags.cleanTitle == "#solo")
    }

    @Test("RecurrenceRule clamps leap-year Feb 29 and jumps overdue tasks past today")
    func recurrenceRuleLeapYearAndOverdueJump() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "UTC")!
        let leapJan31 = cal.date(from: DateComponents(year: 2028, month: 1, day: 31, hour: 9))!
        #expect(RecurrenceRule.monthly.nextDueDate(after: "2028-01-31", referenceDate: leapJan31, calendar: cal) == "2028-02-29")

        // Overdue task from 2020 completed on 2026-12-13 advances from today -> 2026-12-14
        let today = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 12))!
        #expect(RecurrenceRule.daily.nextDueDate(after: "2020-01-01", referenceDate: today, calendar: cal) == "2026-12-14")
    }

    @Test("ICSExporter folds multibyte CJK and emoji summaries cleanly within 75 UTF-8 octets")
    func icsExporterMultibyteUTF8Folding() {
        let longCJK = String(repeating: "東京会議☕️", count: 12)
        let folded = ICSExporter.foldLine("SUMMARY:\(longCJK)")
        let segments = folded.components(separatedBy: "\r\n")
        #expect(segments.count > 1)
        #expect(segments.allSatisfy { $0.utf8.count <= 75 })
        // Unfolding per RFC 5545 (removing CRLF + single leading space) restores exact string
        let unfolded = folded.replacingOccurrences(of: "\r\n ", with: "")
        #expect(unfolded == "SUMMARY:\(longCJK)")
    }

    @Test("MeekerBackupCodec round-trips zero-secret backups and rejects unsupported schema versions or corrupt JSON")
    func backupCodecZeroSecretAndValidation() throws {
        let sess = MeekerSession(id: "s-bak", title: "Weekly Planning", rawText: "Ship release Friday")
        let item = ActionItem(id: "a-bak", kind: .task, title: "Ship release", status: .created, priority: .high, tags: ["work"])
        let prefs = UserPreferences(autonomyMode: .auto, enableHaptics: false, timeZone: "America/Los_Angeles")

        let data = try MeekerBackupCodec.encode(
            sessions: [sess],
            actionItems: [item],
            preferences: prefs,
            exportedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        let jsonText = String(decoding: data, as: UTF8.self)
        // Zero-secret guarantee: no credential fields exist in backup JSON
        #expect(!jsonText.contains("firebaseIdToken"))
        #expect(!jsonText.contains("googleAccessToken"))
        #expect(!jsonText.contains("firebaseRefreshToken"))
        #expect(!jsonText.contains("firebaseWebApiKey"))

        let decoded = try MeekerBackupCodec.decode(data)
        #expect(decoded.schemaVersion == MeekerBackupDocument.currentSchemaVersion)
        #expect(decoded.sessions.count == 1)
        #expect(decoded.actionItems.first?.title == "Ship release")
        #expect(decoded.preferences.enableHaptics == false)

        // Unsupported version rejection
        let futureData = Data(#"{"schemaVersion":99,"exportedAt":"2026-12-13T00:00:00Z","app":"Meeker","sessions":[],"actionItems":[],"preferences":{}}"#.utf8)
        do {
            _ = try MeekerBackupCodec.decode(futureData)
            Issue.record("Expected unsupportedSchemaVersion(99)")
        } catch let err as MeekerBackupError {
            #expect(err == .unsupportedSchemaVersion(99))
        }

        // Corrupt JSON rejection
        do {
            _ = try MeekerBackupCodec.decode(Data("not valid json".utf8))
            Issue.record("Expected invalidPayload")
        } catch let err as MeekerBackupError {
            if case .invalidPayload = err {
                // expected
            } else {
                Issue.record("Unexpected MeekerBackupError: \(err)")
            }
        }
    }

    @Test("LocalFallbackParser extracts offline #tags, !priority, +Nd dates, custom durations, questions, and recurrence")
    func localFallbackParserTagsDatesRecurrence() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone.current
        let ref = cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 10, minute: 0))!
        let text = "Remind me to water the plants every weekday !urgent #home +2d. Schedule sprint review tomorrow at 2pm 45m #work. Best pour-over coffee in Kyoto?"
        let result = LocalFallbackParser.analyze(text: text, sessionId: "s-off", referenceDate: ref)

        let task = result.items.first { $0.kind == .task }
        #expect(task != nil)
        #expect(task?.effectivePriority == .urgent)
        #expect(task?.tags == ["home"])
        #expect(task?.recurrence == .weekdays)
        #expect(task?.title.contains("#home") == false)
        #expect(task?.title.contains("!urgent") == false)

        let evt = result.items.first { $0.kind == .calendarEvent }
        #expect(evt != nil)
        #expect(evt?.tags == ["work"])
        if let start = evt?.start.flatMap(DateFormatting.parseISO),
           let end = evt?.end.flatMap(DateFormatting.parseISO) {
            #expect(Int(end.timeIntervalSince(start) / 60) == 45)
        } else {
            Issue.record("Expected valid start and end on offline event")
        }

        let search = result.items.first { $0.kind == .searchQuery }
        #expect(search != nil)
        #expect(search?.title.lowercased().contains("kyoto") == true)

        // Negative controls for recurrence inference
        #expect(LocalFallbackParser.inferRecurrence(from: "Take vitamins daily") == .daily)
        #expect(LocalFallbackParser.inferRecurrence(from: "Pay rent every month") == .monthly)
        #expect(LocalFallbackParser.inferRecurrence(from: "Buy oat milk tomorrow") == nil)
    }

    @Test("ResearchMarkdownHTMLConverter compiles multi-report Research Library compendium with deduplicated sources")
    func researchLibraryCompendiumFormatting() {
        let srcShared = GroundingSource(uri: "https://example.com/guide", title: "Coffee Guide")
        let srcTwo = GroundingSource(uri: "https://example.com/map", title: "Tokyo Map")
        let r1 = ActionItem(
            id: "r1",
            kind: .searchQuery,
            title: "Tokyo pour-over spots",
            status: .completed,
            condensedAnswer: "Glitch and Koffee Mameya stand out.",
            detailedAnswer: "## Top Picks\n- **Glitch Coffee** in Jimbocho",
            sources: [srcShared, srcTwo]
        )
        let r2 = ActionItem(
            id: "r2",
            kind: .searchQuery,
            title: "Kyoto matcha cafes",
            status: .completed,
            condensedAnswer: "Ippodo Tea main shop.",
            sources: [srcShared]
        )
        let dismissedResearch = ActionItem(id: "r3", kind: .searchQuery, title: "Ignored dismissed", status: .dismissed)
        let unrelatedTask = ActionItem(id: "t1", kind: .task, title: "Ignored task", status: .created)

        let md = ResearchMarkdownHTMLConverter.formatResearchCompendium(
            items: [r1, r2, dismissedResearch, unrelatedTask],
            generatedAt: Date(timeIntervalSince1970: 1_800_000_000)
        )
        #expect(md.contains("# Meeker Research Library"))
        #expect(md.contains("2 topics · 2 answered · 2 verified sources"))
        #expect(md.contains("## 1. Tokyo pour-over spots"))
        #expect(md.contains("## 2. Kyoto matcha cafes"))
        #expect(md.contains("## Verified Source Index"))
        #expect(!md.contains("Ignored dismissed"))
        #expect(!md.contains("Ignored task"))

        let empty = ResearchMarkdownHTMLConverter.formatResearchCompendium(items: [unrelatedTask])
        #expect(empty.contains("No research reports available yet"))
    }

    @Test("ActionSyncMerger extracts active #tags, searches tags, and sorts tasks by Smart, Due Date, and Newest")
    func actionSyncMergerTagsAndSortOrders() {
        let t1 = ActionItem(
            id: "t1",
            kind: .task,
            title: "File taxes",
            status: .created,
            dueDate: "2026-12-20",
            priority: .normal,
            tags: ["Finance", "work"],
            updatedAt: "2026-12-10T09:00:00Z"
        )
        let t2 = ActionItem(
            id: "t2",
            kind: .task,
            title: "Urgent incident follow-up",
            status: .created,
            dueDate: "2026-12-25",
            priority: .urgent,
            tags: ["work"],
            updatedAt: "2026-12-12T09:00:00Z"
        )
        let t3 = ActionItem(
            id: "t3",
            kind: .task,
            title: "Pinned grocery list",
            status: .created,
            dueDate: "2026-12-30",
            pinned: true,
            priority: .low,
            tags: ["home"],
            updatedAt: "2026-12-11T09:00:00Z"
        )

        let tags = ActionSyncMerger.extractActiveTags(from: [t1, t2, t3])
        #expect(tags.first == TagCount(tag: "work", count: 2))
        #expect(tags.count == 3)

        #expect(ActionSyncMerger.filterActions([t1, t2, t3], query: "#finance").map(\.id) == ["t1"])
        #expect(ActionSyncMerger.sortTasks([t1, t2, t3], by: .smart).map(\.id) == ["t3", "t2", "t1"])
        #expect(ActionSyncMerger.sortTasks([t1, t2, t3], by: .dueDate).map(\.id) == ["t1", "t2", "t3"])
        #expect(ActionSyncMerger.sortTasks([t1, t2, t3], by: .newest).map(\.id) == ["t2", "t3", "t1"])
    }

    @Test("UserPreferences decodes legacy JSON missing enableHaptics safely defaulting to true")
    func legacyUserPreferencesDecodesEnableHapticsDefault() throws {
        let legacyJSON = Data("""
        {
          "autonomyMode": "consent",
          "allowUncertain": false,
          "enableDiarization": true,
          "maxSpeakers": 3,
          "syncAppleCalendar": true,
          "syncAppleReminders": false,
          "timeZone": "America/New_York",
          "updatedAt": "2026-12-01T00:00:00Z"
        }
        """.utf8)
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: legacyJSON)
        #expect(decoded.enableHaptics == true)
        #expect(decoded.enableDiarization == true)
        #expect(decoded.maxSpeakers == 3)
        #expect(decoded.syncAppleReminders == false)
    }

    @Test("MeekerAPIClient.patchSession sends PATCH with percent-encoded session ID and decodes updated session")
    func apiClientPatchSession() async throws {
        final class SessionPatchStub: URLProtocol, @unchecked Sendable {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                #expect(request.httpMethod == "PATCH")
                #expect(request.url?.absoluteString.contains("/api/sessions/sess%2042%2Fa") == true)
                let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
                let json = #"{"session":{"id":"sess 42/a","userId":"u1","title":"Renamed Capture","rawText":"Hello","liveSummary":"","ideasSummary":"","actionItemIds":[],"wordCount":1,"createdAt":"2026-12-13T00:00:00Z","updatedAt":"2026-12-13T01:00:00Z"}}"#
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(json.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [SessionPatchStub.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.test", userId: "u1"),
            session: URLSession(configuration: cfg),
            maxGetRetries: 0
        )
        let updated = try await client.patchSession(id: "sess 42/a", patch: SessionPatch(title: "Renamed Capture"))
        #expect(updated.id == "sess 42/a")
        #expect(updated.title == "Renamed Capture")
    }

    @Test("PCM16AudioCodec round-trips Float32 samples, computes RMS, and wraps raw PCM into valid 44-byte WAV")
    func pcm16CodecAndWavWrapping() {
        let samples: [Float] = [0.0, 0.5, -0.5, 1.0, -1.0]
        let pcm = PCM16AudioCodec.encodeFloat32ToPCM16(samples)
        #expect(pcm.count == samples.count * 2)
        #expect(!PCM16AudioCodec.isWAVContainer(pcm))

        let decoded = PCM16AudioCodec.decodePCM16ToFloat32(pcm)
        #expect(decoded.count == samples.count)
        #expect(abs(decoded[1] - 0.5) < 0.001)
        #expect(abs(decoded[2] + 0.5) < 0.001)

        let rms = PCM16AudioCodec.rmsLevel(pcm16: pcm)
        #expect(rms > 0.5 && rms <= 1.0)

        let wav = PCM16AudioCodec.ensureWAVContainer(pcm, sampleRate: 24_000, channels: 1)
        #expect(wav.count == 44 + pcm.count)
        #expect(PCM16AudioCodec.isWAVContainer(wav))
        // Already-wrapped WAV passes through unchanged
        #expect(PCM16AudioCodec.ensureWAVContainer(wav).count == wav.count)
    }

    @Test("UserPreferences defaults voiceName & liveThinkingLevel on legacy JSON and MeekerAPIClient builds wss Live URL")
    func voicePreferencesAndLiveWebSocketRequest() throws {
        let legacy = Data(#"{"autonomyMode":"consent","allowUncertain":false,"enableDiarization":false,"maxSpeakers":2,"syncAppleCalendar":true,"syncAppleReminders":true,"timeZone":"UTC","updatedAt":"2026-12-01T00:00:00Z"}"#.utf8)
        let prefs = try JSONDecoder().decode(UserPreferences.self, from: legacy)
        #expect(prefs.voiceName == "Aoede")
        #expect(prefs.liveThinkingLevel == .low)

        let client = MeekerAPIClient(
            settings: CloudSettings(
                serverURL: "https://meeker-cloud.example.run.app/",
                userId: "uid_123",
                firebaseIdToken: "fb_tok",
                googleAccessToken: "ya29.valid-live-token"
            )
        )
        let wsReq = try client.makeLiveWebSocketRequest()
        #expect(wsReq.url?.absoluteString == "wss://meeker-cloud.example.run.app/ws/live")
        #expect(wsReq.value(forHTTPHeaderField: "Authorization") == "Bearer fb_tok")
        #expect(wsReq.value(forHTTPHeaderField: "X-Meeker-Workspace-Token") == "ya29.valid-live-token")
        #expect(wsReq.value(forHTTPHeaderField: "X-Google-Access-Token") == nil)
        #expect(wsReq.value(forHTTPHeaderField: "X-Meeker-User-Id") == "uid_123")
    }

    @Test("ActionSyncMerger.reconcileSyncedSessionItems eliminates split-brain IDs, propagates local dismissals/edits, prunes pending items, and flags EventKit cleanup/updates")
    func reconcileSyncedSessionItemsEndToEnd() {
        let localItems: [ActionItem] = [
            // 1. User dismissed a provisional plan-frame item BEFORE synced arrived with real Firestore ID
            ActionItem(
                id: "act_local_dismissed",
                sessionId: "sess_1",
                kind: .task,
                title: "Buy weird misheard cactus",
                status: .dismissed,
                sourceText: "buy weird misheard cactus",
                updatedAt: "2026-12-13T20:00:01Z"
            ),
            // 2. Server pruned this pending item after the user edited it out of the transcript
            ActionItem(
                id: "act_local_pruned",
                sessionId: "sess_1",
                kind: .task,
                title: "Stale hallucinated task",
                status: .pending,
                updatedAt: "2026-12-13T20:00:01Z"
            ),
            // 3. Previously scheduled item that server dismissed during reconcileEdits -> must remove from Apple Calendar!
            ActionItem(
                id: "act_server_removed",
                sessionId: "sess_1",
                kind: .calendarEvent,
                title: "Wrong Dentist Appointment",
                status: .scheduled,
                start: "2026-12-14T15:00:00",
                externalId: "gcal_old",
                appleEventId: "ek_old_dentist",
                updatedAt: "2026-12-13T20:00:00Z"
            ),
            // 4. Scheduled item refined by server (new time/notes) -> must update Apple Calendar!
            ActionItem(
                id: "act_server_refined",
                sessionId: "sess_1",
                kind: .calendarEvent,
                title: "Design Sync",
                notes: "Initial note",
                status: .scheduled,
                start: "2026-12-14T10:00:00",
                end: "2026-12-14T10:30:00",
                appleEventId: "ek_design_sync",
                pinned: true,
                updatedAt: "2026-12-13T20:00:00Z"
            ),
            // 5. Item edited locally after server timestamp -> must preserve local edit and push!
            ActionItem(
                id: "act_local_edited",
                sessionId: "sess_1",
                kind: .task,
                title: "Call Alex Smith",
                notes: "Ask about budget",
                status: .pending,
                dueDate: "2026-12-15",
                sourceText: "call alex",
                updatedAt: "2026-12-13T20:05:00Z"
            ),
        ]

        let serverItems: [ActionItem] = [
            // Matches local #1 via PlanMerger.isSameItem, but has real Firestore ID and newer timestamp
            ActionItem(
                id: "act_firestore_1",
                sessionId: "sess_1",
                kind: .task,
                title: "Buy weird misheard cactus",
                status: .pending,
                sourceText: "buy weird misheard cactus",
                updatedAt: "2026-12-13T20:00:04Z"
            ),
            // Matches local #3 by exact ID — dismissed by backend reconcileEdits
            ActionItem(
                id: "act_server_removed",
                sessionId: "sess_1",
                kind: .calendarEvent,
                title: "Wrong Dentist Appointment",
                status: .dismissed,
                updatedAt: "2026-12-13T20:02:00Z"
            ),
            // Matches local #4 by exact ID — time refined by backend
            ActionItem(
                id: "act_server_refined",
                sessionId: "sess_1",
                kind: .calendarEvent,
                title: "Design Sync",
                notes: "Bring Q4 roadmap",
                status: .scheduled,
                start: "2026-12-14T11:00:00",
                end: "2026-12-14T11:30:00",
                updatedAt: "2026-12-13T20:02:00Z"
            ),
            // Matches local #5 via sourceText — older server timestamp
            ActionItem(
                id: "act_firestore_5",
                sessionId: "sess_1",
                kind: .task,
                title: "Call Alex",
                notes: "",
                status: .pending,
                sourceText: "call alex",
                updatedAt: "2026-12-13T20:01:00Z"
            ),
        ]

        let rec = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: serverItems,
            localSessionItems: localItems
        )

        // Pruned pending item is gone; split-brain local IDs are gone
        #expect(!rec.merged.contains { $0.id == "act_local_pruned" })
        #expect(!rec.merged.contains { $0.id == "act_local_dismissed" })
        #expect(!rec.merged.contains { $0.id == "act_local_edited" })

        // #1 adopted real Firestore ID, kept .dismissed status, and scheduled push to Firestore ID
        let reconciledDismissed = rec.merged.first { $0.id == "act_firestore_1" }
        let pushedDismissed = rec.mutationsToPush.contains { $0.id == "act_firestore_1" && $0.status == .dismissed }
        #expect(reconciledDismissed?.status == .dismissed)
        #expect(pushedDismissed)

        // #3 server dismissal cleared appleEventId and flagged EventKit removal
        let reconciledRemoved = rec.merged.first { $0.id == "act_server_removed" }
        #expect(reconciledRemoved?.status == .dismissed)
        #expect(reconciledRemoved?.appleEventId == nil)
        #expect(rec.appleItemsToRemove.map(\.appleEventId) == ["ek_old_dentist"])

        // #4 server refinement preserved appleEventId & pinned and flagged EventKit update
        let reconciledRefined = rec.merged.first { $0.id == "act_server_refined" }
        #expect(reconciledRefined?.start == "2026-12-14T11:00:00")
        #expect(reconciledRefined?.appleEventId == "ek_design_sync")
        #expect(reconciledRefined?.pinned == true)
        #expect(rec.appleItemsToUpdate.map(\.id) == ["act_server_refined"])

        // #5 adopted Firestore ID, preserved newer local edit, and queued push
        let reconciledEdited = rec.merged.first { $0.id == "act_firestore_5" }
        let pushedEdited = rec.mutationsToPush.contains { $0.id == "act_firestore_5" && $0.title == "Call Alex Smith" }
        #expect(reconciledEdited?.title == "Call Alex Smith")
        #expect(reconciledEdited?.notes == "Ask about budget")
        #expect(reconciledEdited?.dueDate == "2026-12-15")
        #expect(pushedEdited)

        // Empty serverItems array drops all unmatched pending items cleanly
        let emptyRec = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: [],
            localSessionItems: [
                ActionItem(id: "p1", sessionId: "sess_2", kind: .task, title: "Pending pruned", status: .pending),
                ActionItem(id: "d1", sessionId: "sess_2", kind: .task, title: "Kept tombstone", status: .dismissed),
            ]
        )
        #expect(emptyRec.merged.map(\.id) == ["d1"])
    }

    @Test("ActionSyncMerger.mergeActions honors queued .dismiss, .undo, and .update mutations even when remote updatedAt is newer")
    func mergeActionsHonorsPendingMutations() {
        let local: [ActionItem] = [
            ActionItem(
                id: "item-dismissed",
                kind: .task,
                title: "Bad transcription task",
                status: .dismissed,
                updatedAt: "2026-12-13T10:00:00Z"
            ),
            ActionItem(
                id: "item-edited",
                kind: .task,
                title: "Edited local title",
                notes: "Edited local notes",
                status: .created,
                dueDate: "2026-12-20",
                pinned: true,
                priority: .urgent,
                tags: ["fixed"],
                updatedAt: "2026-12-13T10:00:00Z"
            ),
            ActionItem(
                id: "item-tombstone-equal",
                kind: .task,
                title: "Already dismissed locally",
                status: .dismissed,
                updatedAt: "2026-12-13T12:00:00Z"
            ),
        ]

        let remote: [ActionItem] = [
            ActionItem(
                id: "item-dismissed",
                kind: .task,
                title: "Bad transcription task",
                status: .created,
                externalId: "gtask-99",
                updatedAt: "2026-12-13T15:00:00Z" // newer than local!
            ),
            ActionItem(
                id: "item-edited",
                kind: .task,
                title: "Stale server title",
                notes: "Stale server notes",
                status: .created,
                dueDate: "2026-12-14",
                externalId: "gtask-42",
                pinned: false,
                priority: .low,
                tags: ["old"],
                updatedAt: "2026-12-13T15:00:00Z" // newer than local!
            ),
            ActionItem(
                id: "item-tombstone-equal",
                kind: .task,
                title: "Already dismissed locally",
                status: .pending,
                updatedAt: "2026-12-13T12:00:00Z" // equal timestamp
            ),
        ]

        let pending = [
            PendingCloudMutation(id: "m-d", itemId: "item-dismissed", kind: .dismiss),
            PendingCloudMutation(id: "m-u", itemId: "item-edited", kind: .update),
        ]

        let merged = ActionSyncMerger.mergeActions(local: local, remote: remote, pendingMutations: pending)

        let dismissed = merged.first { $0.id == "item-dismissed" }
        #expect(dismissed?.status == .dismissed)
        #expect(dismissed?.externalId == nil)

        let edited = merged.first { $0.id == "item-edited" }
        #expect(edited?.title == "Edited local title")
        #expect(edited?.notes == "Edited local notes")
        #expect(edited?.dueDate == "2026-12-20")
        #expect(edited?.priority == .urgent)
        #expect(edited?.tags == ["fixed"])
        #expect(edited?.pinned == true)
        #expect(edited?.externalId == "gtask-42")

        let tombstone = merged.first { $0.id == "item-tombstone-equal" }
        #expect(tombstone?.status == .dismissed)
    }

    @Test("OfflineMutationQueue coalesces .update without overwriting .approve or superseding .dismiss/.undo")
    func offlineMutationQueueUpdateAndDismissCoalescing() {
        var q: [PendingCloudMutation] = []

        // .approve followed by repeated .update keeps order [.approve, .update] and deduplicates .update
        q = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "m1", itemId: "a1", kind: .approve), into: q)
        q = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "m2", itemId: "a1", kind: .update), into: q)
        q = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "m3", itemId: "a1", kind: .update), into: q)
        #expect(q.map(\.id) == ["m1", "m3"])
        #expect(q.map(\.kind) == [.approve, .update])

        // .dismiss supersedes ALL prior mutations for a1
        q = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "m4", itemId: "a1", kind: .dismiss), into: q)
        #expect(q.map(\.id) == ["m4"])
        #expect(q.map(\.kind) == [.dismiss])

        // .update does NOT supersede an existing .dismiss
        q = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "m5", itemId: "a1", kind: .update), into: q)
        #expect(q.map(\.id) == ["m4"])
        #expect(q.map(\.kind) == [.dismiss])

        // .undo followed by .update preserves .undo order (does not supersede .undo)
        var q2: [PendingCloudMutation] = []
        q2 = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "u1", itemId: "a2", kind: .undo), into: q2)
        q2 = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "u2", itemId: "a2", kind: .update), into: q2)
        #expect(q2.map(\.kind) == [.undo, .update])
    }

    @Test("SharedStore.dismissActionLocally prunes stale dailyBriefing references and widget headline immediately")
    func sharedStoreDismissPrunesDailyBriefing() {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("meeker-brief-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = SharedStore(directoryURL: tmpDir, tokenStore: InMemoryTokenBackend())

        let badTask = ActionItem(
            id: "t-bad",
            kind: .task,
            title: "Buy twelve llamas",
            status: .pending,
            dueDate: "2026-12-14"
        )
        let goodEvent = ActionItem(
            id: "e-good",
            kind: .calendarEvent,
            title: "Team Standup",
            status: .scheduled,
            start: DateFormatting.isoString(Date().addingTimeInterval(3600))
        )

        store.mutate { state in
            state.actionItems = [badTask, goodEvent]
            state.dailyBriefing = DailyBriefing(
                greeting: "Good morning",
                headline: "Remember to buy twelve llamas today",
                focusBullets: [
                    "Focus: Buy twelve llamas",
                    "Schedule: Team Standup",
                ],
                conflicts: [],
                upcomingEvents: [goodEvent],
                priorityTasks: [badTask],
                pendingApprovalsCount: 1
            )
        }

        let dismissed = store.dismissActionLocally(itemId: "t-bad")
        #expect(dismissed?.status == .dismissed)

        let reloaded = store.load()
        #expect(reloaded.dailyBriefing?.priorityTasks.isEmpty == true)
        #expect(reloaded.dailyBriefing?.pendingApprovalsCount == 0)
        #expect(reloaded.dailyBriefing?.focusBullets.contains { $0.lowercased().contains("llamas") } == false)
        #expect(reloaded.dailyBriefing?.headline.lowercased().contains("llamas") == false)
        #expect(reloaded.dailyBriefing?.headline == "Up next: Team Standup")

        let snap = store.buildWidgetSnapshot()
        #expect(!snap.dailyHeadline.lowercased().contains("llamas"))
        #expect(snap.pendingApprovalsCount == 0)

        // Dismissing the last remaining event clears briefing & widget snapshot to all-clear state
        _ = store.dismissActionLocally(itemId: "e-good")
        let finalState = store.load()
        #expect(finalState.dailyBriefing?.upcomingEvents.isEmpty == true)
        #expect(finalState.dailyBriefing?.headline.contains("All clear") == true)
        let emptySnap = store.buildWidgetSnapshot()
        #expect(emptySnap.dailyHeadline.contains("All clear"))
    }

    @Test("MeekerAPIClient supports createAction with explicit ID/status, cascadeActions session deletion, and SessionPatch transcript fields")
    func apiClientCreateActionAndCascadeSessionDelete() async throws {
        final class SyncEndpointStub: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?
            static func setHandler(_ fn: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) {
                lock.lock(); defer { lock.unlock() }; handler = fn
            }
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                Self.lock.lock(); let fn = Self.handler; Self.lock.unlock()
                guard let fn else { return }
                do {
                    let (resp, data) = try fn(request)
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: data)
                    client?.urlProtocolDidFinishLoading(self)
                } catch {
                    client?.urlProtocol(self, didFailWithError: error)
                }
            }
            override func stopLoading() {}
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [SyncEndpointStub.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.test", userId: "u1"),
            session: URLSession(configuration: cfg),
            maxGetRetries: 0
        )

        // 1. POST /api/actions
        let manual = ActionItem(
            id: "act_manual_123",
            userId: "u1",
            sessionId: "sess_9",
            kind: .task,
            title: "Ship iOS sync fix",
            notes: "With tests",
            status: .pending,
            timeZone: "America/Los_Angeles",
            dueDate: "2026-12-15",
            priority: .high,
            tags: ["ios"]
        )
        SyncEndpointStub.setHandler { req in
            #expect(req.httpMethod == "POST")
            #expect(req.url?.path == "/api/actions")
            let resp = HTTPURLResponse(url: req.url!, statusCode: 201, httpVersion: nil, headerFields: nil)!
            let json = #"{"item":{"id":"act_manual_123","userId":"u1","sessionId":"sess_9","kind":"task","title":"Ship iOS sync fix","notes":"With tests","status":"pending","timeZone":"America/Los_Angeles","dueDate":"2026-12-15","uncertain":false,"explicitCommand":true,"priority":"high","tags":["ios"],"createdAt":"2026-12-13T00:00:00Z","updatedAt":"2026-12-13T00:00:00Z"}}"#
            return (resp, Data(json.utf8))
        }
        let created = try await client.createAction(manual)
        #expect(created.id == "act_manual_123")
        #expect(created.timeZone == "America/Los_Angeles")

        // 2. DELETE /api/sessions/:id?cascadeActions=true
        SyncEndpointStub.setHandler { req in
            #expect(req.httpMethod == "DELETE")
            #expect(req.url?.absoluteString == "https://meeker.test/api/sessions/sess_9?cascadeActions=true")
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (resp, Data(#"{"ok":true}"#.utf8))
        }
        try await client.deleteSession(id: "sess_9", cascadeActions: true)

        // 3. SessionPatch encodes rawText & correctedText
        let patchData = try JSONEncoder().encode(SessionPatch(title: "Fixed", rawText: "Clean text", correctedText: "Clean text."))
        let patchStr = String(decoding: patchData, as: UTF8.self)
        #expect(patchStr.contains("Clean text"))
        #expect(patchStr.contains("correctedText"))
    }

    @Test("ActionSyncMerger.mergeActions treats .dismissed as a terminal tombstone regardless of remote clock skew and deduplicates legacy split-brain research ghosts")
    func mergeActionsTerminalDismissalAndLegacyGhostDedup() {
        let localDismissed = ActionItem(
            id: "act_res_1",
            sessionId: "sess_r1",
            kind: .searchQuery,
            title: "Completely wrong research query",
            status: .dismissed,
            updatedAt: "2026-12-13T20:47:12Z"
        )
        // Remote finished 845ms later (or clock skew ahead) with status = .completed — must NEVER resurrect!
        let remoteCompletedLater = ActionItem(
            id: "act_res_1",
            sessionId: "sess_r1",
            kind: .searchQuery,
            title: "Completely wrong research query",
            status: .completed,
            condensedAnswer: "Stale completed answer",
            updatedAt: "2026-12-13T20:47:12.845Z"
        )
        // Legacy split-brain duplicate in the same session with a different server UUID — must be tombstoned!
        let legacySplitBrainDuplicate = ActionItem(
            id: "act_server_dup_999",
            sessionId: "sess_r1",
            kind: .searchQuery,
            title: "Completely wrong research query",
            status: .completed,
            condensedAnswer: "Zombie duplicate from old build",
            updatedAt: "2026-12-13T20:48:00.000Z"
        )

        let merged = ActionSyncMerger.mergeActions(
            local: [localDismissed],
            remote: [remoteCompletedLater, legacySplitBrainDuplicate],
            pendingMutations: []
        )

        let item1 = merged.first(where: { $0.id == "act_res_1" })
        #expect(item1?.status == .dismissed)
        #expect(item1?.condensedAnswer == nil)

        let dup = merged.first(where: { $0.id == "act_server_dup_999" })
        #expect(dup?.status == .dismissed)
        #expect(dup?.condensedAnswer == nil)
    }

    @Test("White paper HTML renders all 5 ReportStyles with inline SVG charts, figures, and citations")
    func whitePaperAllFiveStylesAndBlocks() throws {
        let svgData = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 100 50\"><rect width=\"100\" height=\"50\"/></svg>".utf8)
        let pngData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

        let report = WhitePaperReport(
            id: "wp_test_1",
            actionItemId: "act_res_wp",
            query: "Solid-state battery manufacturing",
            title: "Solid-State Batteries: 2026 Industrial Scale-Up",
            subtitle: "Electrolyte economics and OEM timelines",
            abstract: "Pilot lines are crossing 450 Wh/kg energy density [1].",
            keyMetrics: [
                WhitePaperMetric(label: "Energy Density", value: "450 Wh/kg", note: "Pilot cell"),
                WhitePaperMetric(label: "Target Pack Cost", value: "$78/kWh", note: "2030 forecast"),
            ],
            markdown: """
            ## 1. Benchmark Data

            Energy density jumped significantly in 2026 [1].

            ![Figure 1: Energy Density](assets/fig-1-density.svg)
            *Figure 1: Gravimetric density across chemistries.*

            ## 2. Architecture

            ![Figure 2: Cell Stack](assets/fig-2-stack.png)
            *Figure 2: Sulfide electrolyte cell architecture.*
            """,
            sources: [GroundingSource(uri: "https://example.com/doe", title: "DOE Report 2026")],
            assets: [
                WhitePaperAsset(id: "cover", kind: .cover, title: "Cover", caption: "Hero", fileName: "cover.png", mimeType: "image/png"),
                WhitePaperAsset(id: "fig-1", kind: .chart, figureNumber: 1, title: "Energy Density", caption: "Gravimetric density.", sourceNote: "Source: DOE [1]", fileName: "fig-1-density.svg", mimeType: "image/svg+xml"),
                WhitePaperAsset(id: "fig-2", kind: .diagram, figureNumber: 2, title: "Cell Stack", caption: "Sulfide cell stack.", fileName: "fig-2-stack.png", mimeType: "image/png"),
            ],
            style: .consulting,
            status: .completed,
            stageLabel: "White paper ready",
            progressPercent: 100,
            wordCount: 3400,
            estimatedReadMinutes: 16
        )

        let payloads: [String: WhitePaperAssetPayload] = [
            "cover.png": WhitePaperAssetPayload(mimeType: "image/png", data: pngData),
            "fig-1-density.svg": WhitePaperAssetPayload(mimeType: "image/svg+xml", data: svgData),
            "fig-2-stack.png": WhitePaperAssetPayload(mimeType: "image/png", data: pngData),
        ]

        for style in ReportStyle.allCases {
            let html = ResearchMarkdownHTMLConverter.buildWhitePaperPrintableHTML(
                report: report,
                assetsByFileName: payloads,
                style: style
            )
            #expect(html.contains("<div class=\"kicker\">Meeker Research White Paper</div>"))
            #expect(!html.contains("· \(style.badgeLabel)"))
            #expect(html.contains("<div class=\"svg-frame\"><svg"))
            #expect(html.contains("data:image/png;base64,"))
            #expect(html.contains("<sup class=\"cite\">[1]</sup>"))
            #expect(html.contains("450 Wh/kg"))
        }

        let sections = ResearchMarkdownHTMLConverter.splitSections(report.markdown)
        #expect(sections.count == 2)
        let blocks0 = ResearchMarkdownHTMLConverter.splitSectionContentBlocks(
            sections[0].markdown,
            assets: report.assets,
            sectionId: sections[0].id
        )
        #expect(blocks0.count == 2)
        if case let .figure(_, asset, cap) = blocks0[1] {
            #expect(asset.id == "fig-1")
            #expect(cap?.contains("Gravimetric") == true)
        } else {
            Issue.record("Expected inline figure block")
        }

        // Backward-compatible UserPreferences decoding defaults reportStyle to .editorial & enableCompletionNotifications to true
        let legacyJSON = Data(#"{"autonomyMode":"consent","allowUncertain":false,"enableDiarization":false,"maxSpeakers":2,"syncAppleCalendar":true,"syncAppleReminders":true,"timeZone":"UTC","updatedAt":"2026-01-01T00:00:00Z"}"#.utf8)
        let decodedPrefs = try JSONDecoder().decode(UserPreferences.self, from: legacyJSON)
        #expect(decodedPrefs.reportStyle == .editorial)
        #expect(decodedPrefs.enableCompletionNotifications == true)
    }

    @Test("White paper HTML enforces exact print colors, clean captions, nested ordered lists, and clean source URLs")
    func whitePaperV2PrintAndFormattingFixes() {
        let svgData = Data("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 920 520\"></svg>".utf8)
        let report = WhitePaperReport(
            id: "wp_v2_check",
            actionItemId: "act_v2",
            query: "Autonomous SDLC",
            title: "Autonomous SDLC 2026",
            abstract: "Summary text.",
            markdown: """
            ## 1. Exhibit

            ![Figure 1: Adoption](assets/fig-1.svg)
            *Figure 1: Adoption surged in 2026. (Source: Gartner [1])*

            ## 2. Roadmap

            1. Step one
            2. Step two
            3. Step three
            4. Step four with details:
              - Sub-bullet A
              - Sub-bullet B
            5. Step five stays numbered 5

            | Metric | 2026 |
            | --- | --- |
            | SWE-bench | 91% |
            """,
            sources: [
                GroundingSource(uri: "https://vertexaisearch.cloud.google.com/grounding-api-redirect/abc123", title: "google.com"),
                GroundingSource(uri: "https://cloud.google.com/blog/ai/gemini-4-sdlc", title: "cloud.google.com — Gemini 4 SDLC"),
            ],
            assets: [
                WhitePaperAsset(
                    id: "fig-1",
                    kind: .chart,
                    figureNumber: 1,
                    title: "Adoption",
                    caption: "Figure 1: Adoption surged in 2026. (Source: Gartner [1])",
                    sourceNote: "Source: Gartner [1]",
                    fileName: "fig-1.svg",
                    mimeType: "image/svg+xml"
                ),
            ],
            style: .consulting,
            status: .completed,
            stageLabel: "White paper ready",
            progressPercent: 100,
            wordCount: 400,
            estimatedReadMinutes: 2
        )

        let html = ResearchMarkdownHTMLConverter.buildWhitePaperPrintableHTML(
            report: report,
            assetsByFileName: ["fig-1.svg": WhitePaperAssetPayload(mimeType: "image/svg+xml", data: svgData)],
            style: .consulting
        )

        // 1. Exact print color adjustment prevents WKWebView whiteout of navy banners & table headers
        #expect(html.contains("-webkit-print-color-adjust: exact !important"))
        #expect(html.contains("print-color-adjust: exact !important"))

        // 2. No duplicate "Figure 1" or "(Source: ...)" inside figcaption span
        #expect(html.contains("<span class=\"fig-tag\">Figure 1</span>"))
        #expect(html.contains("<span>Adoption surged in 2026.</span>"))
        #expect(!html.contains("<span>Figure 1:"))
        #expect(!html.contains("(Source: Gartner [1])</span>"))

        // 3. Ordered list nests sub-bullets inside step 4 so step 5 stays in the SAME <ol>
        #expect(html.contains("<ul class=\"nested-list\">"))
        #expect(html.contains("<li>Step five stays numbered 5</li>"))
        let olCount = html.components(separatedBy: "<ol>").count - 1
        #expect(olCount == 1)

        // 4. Compact table stays intact inside table-keep wrapper
        #expect(html.contains("<div class=\"table-keep\">"))
        #expect(html.contains("<table>"))

        // 5. Redirect host hidden while real resolved host/path is shown cleanly
        #expect(!html.contains("<div class=\"src-host\">vertexaisearch.cloud.google.com</div>"))
        #expect(html.contains("<div class=\"src-host\">cloud.google.com/blog/ai/gemini-4-sdlc</div>"))
    }

    @Test("WhitePaperReport decodes Google Docs export & full-paper audio fields with backward compatibility")
    func whitePaperGoogleDocsAndFullAudioModelDecoding() throws {
        let enrichedJSON = Data(#"""
        {
          "id": "wp_docs_audio",
          "userId": "u1",
          "actionItemId": "act_1",
          "query": "Gemini 4 Neon",
          "title": "Gemini 4 Neon Architecture",
          "abstract": "Overview.",
          "markdown": "## 1. Intro",
          "sources": [],
          "assets": [],
          "style": "consulting",
          "engine": "vertex-adk-multi-agent",
          "status": "completed",
          "stageLabel": "White paper ready",
          "progressPercent": 100,
          "wordCount": 2900,
          "estimatedReadMinutes": 14,
          "googleDocId": "1AbCdEfGhIjK",
          "googleDocUrl": "https://docs.google.com/document/d/1AbCdEfGhIjK/edit",
          "googleDriveFolderUrl": "https://drive.google.com/drive/folders/9ZzYyXx",
          "exportedToDriveAt": "2026-12-13T22:55:00Z",
          "fullAudioStatus": "completed",
          "fullAudioProgress": 100,
          "fullAudioStage": "Full audio ready · 14:05",
          "fullAudioAssetId": "audio-full",
          "fullAudioFileName": "gemini-4-neon-audiobook.m4a",
          "fullAudioMimeType": "audio/mp4",
          "fullAudioDurationSeconds": 845,
          "fullAudioByteSize": 6812000,
          "fullAudioVoiceName": "Aoede",
          "createdAt": "2026-12-13T22:00:00Z",
          "updatedAt": "2026-12-13T22:55:00Z"
        }
        """#.utf8)

        let decoded = try JSONDecoder().decode(WhitePaperReport.self, from: enrichedJSON)
        #expect(decoded.googleDocUrl == "https://docs.google.com/document/d/1AbCdEfGhIjK/edit")
        #expect(decoded.hasCompletedFullAudio == true)
        #expect(decoded.isGeneratingFullAudio == false)
        #expect(decoded.formattedFullAudioDuration == "14:05")
        #expect(decoded.fullAudioFileName == "gemini-4-neon-audiobook.m4a")
    }

    @Test("CloudSettings inspects embedded JWT exp claim so expired tokens are never treated as fresh")
    func cloudSettingsJwtExpiryDetection() {
        func makeJWT(exp: Int) -> String {
            let header = Data(#"{"alg":"RS256","typ":"JWT"}"#.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            let payload = Data(#"{"sub":"uid1","exp":\#(exp)}"#.utf8).base64EncodedString()
                .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            return "\(header).\(payload).sig"
        }

        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let expiredJWT = makeJWT(exp: 1_799_999_000)
        let freshJWT = makeJWT(exp: 1_800_003_600)
        let futureISO = ISO8601DateFormatter().string(from: now.addingTimeInterval(3600))

        // Even if persisted ISO timestamp claims the token is still fresh, an expired JWT MUST trigger refresh!
        let stale = CloudSettings(firebaseIdToken: expiredJWT, firebaseTokenExpiresAtISO: futureISO)
        #expect(stale.needsFirebaseTokenRefresh(now: now) == true)

        let fresh = CloudSettings(firebaseIdToken: freshJWT, firebaseTokenExpiresAtISO: nil)
        #expect(fresh.needsFirebaseTokenRefresh(now: now) == false)
    }

    @Test("Authoritative remote sync prunes stale cross-UID/demo ghosts, protects pending offline creates, and detects divergent completions")
    func authoritativeSingleSourceOfTruthSync() throws {
        let local: [ActionItem] = [
            // Ghost item from an old anonymous UID that does NOT exist in signed-in Firestore
            ActionItem(id: "act_old_anon", userId: "anon_1", sessionId: "s_old", kind: .task, title: "Ghost task", status: .created, updatedAt: "2026-12-13T04:30:00Z"),
            // Starter demo item that does NOT exist in Firestore
            ActionItem(id: "act_demo_2", userId: "anon_1", sessionId: "sess_welcome", kind: .task, title: "Grab oat milk", status: .created, updatedAt: "2026-12-13T04:00:00Z"),
            // Genuine offline-created task with a queued .create mutation -> MUST survive!
            ActionItem(id: "act_offline_new", userId: "g_1", sessionId: "s_manual", kind: .task, title: "Offline task", status: .pending, updatedAt: "2026-12-14T00:40:00Z"),
            // Active capture draft item in protectedSessionIds -> MUST survive until synced frame arrives!
            ActionItem(id: "act_in_flight", userId: "g_1", sessionId: "s_live_draft", kind: .task, title: "In-flight draft", status: .pending, updatedAt: "2026-12-14T00:45:00Z"),
            // Locally completed task whose prior /complete returned 404 while Firestore still has "created"
            ActionItem(id: "act_anita", userId: "g_1", sessionId: "s_1", kind: .task, title: "Email Anita about kitchen plans", status: .completed, updatedAt: "2026-12-13T20:42:32Z"),
            // Locally dismissed task while Firestore still has "created"
            ActionItem(id: "act_zombie", userId: "g_1", sessionId: "s_1", kind: .task, title: "Deleted task", status: .dismissed, updatedAt: "2026-12-13T20:00:00Z"),
        ]

        let remote: [ActionItem] = [
            ActionItem(id: "act_anita", userId: "g_1", sessionId: "s_1", kind: .task, title: "Email Anita about kitchen plans", status: .created, updatedAt: "2026-12-13T04:33:59Z"),
            ActionItem(id: "act_zombie", userId: "g_1", sessionId: "s_1", kind: .task, title: "Deleted task", status: .created, updatedAt: "2026-12-14T01:00:00Z"),
            ActionItem(id: "act_remote_only", userId: "g_1", sessionId: "s_2", kind: .task, title: "Created on another device", status: .created, updatedAt: "2026-12-14T00:50:00Z"),
        ]

        let pending = [
            PendingCloudMutation(id: "m_create", itemId: "act_offline_new", kind: .create),
        ]

        let merged = ActionSyncMerger.mergeActions(
            local: local,
            remote: remote,
            pendingMutations: pending,
            authoritativeRemote: true,
            protectedSessionIds: ["s_live_draft"]
        )
        let mergedIds = Set(merged.map(\.id))
        #expect(!mergedIds.contains("act_old_anon"))
        #expect(!mergedIds.contains("act_demo_2"))
        #expect(mergedIds.contains("act_offline_new"))
        #expect(mergedIds.contains("act_in_flight"))
        #expect(mergedIds.contains("act_remote_only"))
        #expect(merged.first(where: { $0.id == "act_zombie" })?.status == .dismissed)
        #expect(merged.first(where: { $0.id == "act_anita" })?.status == .completed)

        // Divergent push detector must flag BOTH the unpropagated completion AND the dismissal for Firestore sync!
        let pushes = ActionSyncMerger.computeDivergentMutationsToPush(merged: merged, remote: remote)
        #expect(pushes.contains(DivergentActionPush(itemId: "act_anita", kind: .complete)))
        #expect(pushes.contains(DivergentActionPush(itemId: "act_zombie", kind: .dismiss)))

        // Empty authoritative remote clears all non-pending local tasks cleanly (no stuck zombies when Firestore is empty).
        let cleared = ActionSyncMerger.mergeActions(
            local: [ActionItem(id: "act_stale", kind: .task, title: "Deleted remotely", status: .created)],
            remote: [],
            pendingMutations: [],
            authoritativeRemote: true
        )
        #expect(cleared.isEmpty)

        // SharedStore monotonically bumps stateVersion and stamps lastLocalMutationAtISO under cross-process lock.
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("meeker-ver-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = SharedStore(directoryURL: tmpDir, tokenStore: InMemoryTokenBackend())
        let s1 = store.mutate { $0.actionItems = [ActionItem(id: "t1", kind: .task, title: "Test", status: .created)] }
        let v1 = s1.stateVersion
        #expect(v1 >= 1)
        _ = store.dismissActionLocally(itemId: "t1")
        let s2 = store.load()
        #expect(s2.stateVersion == v1 + 1)
        #expect(s2.lastLocalMutationAtISO != nil)
        #expect(s2.actionItems.first?.status == .dismissed)

        // OfflineMutationQueue: .create preserved before .complete, superseded by .dismiss.
        var q: [PendingCloudMutation] = []
        q = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "c1", itemId: "x1", kind: .create), into: q)
        q = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "c2", itemId: "x1", kind: .complete), into: q)
        #expect(q.map(\.kind) == [.create, .complete])
        q = OfflineMutationQueue.enqueue(PendingCloudMutation(id: "c3", itemId: "x1", kind: .dismiss), into: q)
        #expect(q.map(\.kind) == [.dismiss])
    }

    @Test("UserPreferences decodes legacy JSON missing Apple Reminders list prefs and AppleReminderItem formats due labels")
    func appleRemindersModelsAndBackwardCompatiblePrefs() throws {
        let legacyPrefsJSON = Data(#"{"autonomyMode":"consent","allowUncertain":false,"enableDiarization":false,"maxSpeakers":2,"syncAppleCalendar":true,"syncAppleReminders":true,"timeZone":"America/Los_Angeles","updatedAt":"2026-12-13T00:00:00Z"}"#.utf8)
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: legacyPrefsJSON)
        #expect(decoded.appleRemindersDefaultListId == nil)
        #expect(decoded.showAppleRemindersInToday == true)

        let timed = AppleReminderItem(
            id: "rem_1",
            title: "1 lb chicken thighs",
            notes: "Thai curry recipe",
            listId: "cal_market",
            listName: "Trader Joe’s",
            listColorHex: "#E07A1A",
            dueDate: "2026-12-14",
            dueTime: "17:30",
            priority: .high
        )
        #expect(timed.formattedDueLabel == "Due 2026-12-14 · 17:30")

        let undated = AppleReminderItem(id: "rem_2", title: "Coconut milk", listId: "cal_market", listName: "Trader Joe’s")
        #expect(undated.formattedDueLabel == nil)
    }

    @Test("WhitePaperReport decodes Google Slides studio metadata and remains backward-compatible with older reports")
    func whitePaperGoogleSlidesCodableRoundTrip() throws {
        let legacyJSON = Data(#"{"id":"wp_old","userId":"u1","actionItemId":"act_1","query":"Q","title":"Old Paper","abstract":"Abs","markdown":"Body","sources":[],"assets":[],"style":"editorial","engine":"vertex","status":"completed","stageLabel":"Complete","progressPercent":100,"wordCount":1200,"estimatedReadMinutes":6,"createdAt":"2026-12-13T00:00:00Z","updatedAt":"2026-12-13T00:00:00Z"}"#.utf8)
        let legacy = try JSONDecoder().decode(WhitePaperReport.self, from: legacyJSON)
        #expect(legacy.googleSlidesUrl == nil)
        #expect(legacy.hasCompletedGoogleSlides == false)
        #expect(legacy.isGeneratingGoogleSlides == false)

        let withSlides = WhitePaperReport(
            id: "wp_new",
            actionItemId: "act_2",
            query: "AI Agents",
            title: "Enterprise AI Agents",
            status: .completed,
            googleSlidesId: "pres_abc123",
            googleSlidesUrl: "https://docs.google.com/presentation/d/pres_abc123/edit",
            googleSlidesFolderUrl: "https://drive.google.com/drive/folders/fld_1",
            googleSlidesTitle: "Enterprise AI Agents",
            googleSlidesStyle: .consulting,
            googleSlidesCount: 11,
            googleSlidesVisualCount: 5,
            googleSlidesStatus: .completed,
            googleSlidesProgress: 100
        )
        let encoded = try JSONEncoder().encode(withSlides)
        let decoded = try JSONDecoder().decode(WhitePaperReport.self, from: encoded)
        #expect(decoded.hasCompletedGoogleSlides == true)
        #expect(decoded.isGeneratingGoogleSlides == false)
        #expect(decoded.googleSlidesCount == 11)
        #expect(decoded.googleSlidesVisualCount == 5)
        #expect(decoded.googleSlidesStyle == .consulting)
    }

    @Test("ResearchArtifactSummary resolves Slides, Docs, and Audio across ActionItem, WhitePaperReport, and standalone Brief slides")
    func researchArtifactSummaryResolution() throws {
        // 1. Plain research brief with no artifacts
        let plainBrief = ActionItem(
            id: "act_plain",
            kind: .searchQuery,
            title: "Solar storage cost curves",
            status: .completed,
            condensedAnswer: "LFP pack costs continue to decline."
        )
        let plainSummary = ResearchArtifactSummary.resolve(item: plainBrief)
        #expect(plainSummary.hasAnyArtifacts == false)
        #expect(plainSummary.hasCompletedSlides == false)
        #expect(plainSummary.hasCompletedDoc == false)
        #expect(plainSummary.hasCompletedAudio == false)

        // 2. Non-research items never report artifacts
        let taskItem = ActionItem(
            id: "act_task",
            kind: .task,
            title: "Send deck",
            status: .created,
            googleDocUrl: "https://docs.google.com/document/d/ignored"
        )
        #expect(ResearchArtifactSummary.resolve(item: taskItem).hasAnyArtifacts == false)

        // 3. Standalone Research Brief with Google Slides only
        let briefSlides = WhitePaperReport(
            id: "slides_act_plain",
            actionItemId: "act_plain",
            query: plainBrief.title,
            title: plainBrief.title,
            status: .completed,
            googleSlidesUrl: "https://docs.google.com/presentation/d/brief123/edit",
            googleSlidesCount: 10,
            googleSlidesStatus: .completed,
            googleSlidesProgress: 100
        )
        let briefSummary = ResearchArtifactSummary.resolve(item: plainBrief, primaryReport: nil, briefSlidesReport: briefSlides)
        #expect(briefSummary.hasAnyArtifacts == true)
        #expect(briefSummary.hasCompletedSlides == true)
        #expect(briefSummary.googleSlidesCount == 10)
        #expect(briefSummary.googleSlidesUrl == "https://docs.google.com/presentation/d/brief123/edit")
        #expect(briefSummary.hasCompletedDoc == false)
        #expect(briefSummary.hasCompletedAudio == false)

        // 4. Upgraded White Paper with Docs + Audio preserves prior brief slides until White Paper generates its own
        let wpItem = ActionItem(
            id: "act_plain",
            kind: .searchQuery,
            title: plainBrief.title,
            status: .completed,
            whitePaperId: "wp_act_plain",
            whitePaperStatus: .completed
        )
        let wpWithDocAndAudio = WhitePaperReport(
            id: "wp_act_plain",
            actionItemId: "act_plain",
            query: plainBrief.title,
            title: plainBrief.title,
            status: .completed,
            googleDocUrl: "https://docs.google.com/document/d/doc777/edit",
            fullAudioStatus: .completed,
            fullAudioProgress: 100,
            fullAudioAssetId: "audio-full",
            fullAudioDurationSeconds: 384
        )
        let combined = ResearchArtifactSummary.resolve(
            item: wpItem,
            primaryReport: wpWithDocAndAudio,
            briefSlidesReport: briefSlides
        )
        #expect(combined.hasCompletedSlides == true)
        #expect(combined.googleSlidesUrl == "https://docs.google.com/presentation/d/brief123/edit")
        #expect(combined.hasCompletedDoc == true)
        #expect(combined.googleDocUrl == "https://docs.google.com/document/d/doc777/edit")
        #expect(combined.hasCompletedAudio == true)
        #expect(combined.formattedAudioDuration == "6:24")
        #expect(combined.fullAudioReportId == "wp_act_plain")

        // 5. Regenerating slides/audio surfaces live in-progress state rather than stale completed link
        var regeneratingWP = wpWithDocAndAudio
        regeneratingWP.googleSlidesUrl = "https://docs.google.com/presentation/d/old/edit"
        regeneratingWP.googleSlidesStatus = .illustrating
        regeneratingWP.googleSlidesProgress = 48
        regeneratingWP.fullAudioStatus = .synthesizing
        regeneratingWP.fullAudioProgress = 62
        let liveSummary = ResearchArtifactSummary.resolve(item: wpItem, primaryReport: regeneratingWP, briefSlidesReport: briefSlides)
        #expect(liveSummary.isGeneratingSlides == true)
        #expect(liveSummary.hasCompletedSlides == false)
        #expect(liveSummary.googleSlidesProgress == 48)
        #expect(liveSummary.isGeneratingAudio == true)
        #expect(liveSummary.hasCompletedAudio == false)
        #expect(liveSummary.fullAudioProgress == 62)

        // 6. Mirrored ActionItem fields resolve offline without any loaded WhitePaperReport and survive JSON Codable
        var mirrored = wpItem
        mirrored.applyArtifactMetadata(from: briefSlides, isStandaloneBrief: true)
        mirrored.applyArtifactMetadata(from: wpWithDocAndAudio, isStandaloneBrief: false)
        let roundTripped = try JSONDecoder().decode(ActionItem.self, from: JSONEncoder().encode(mirrored))
        let offlineSummary = ResearchArtifactSummary.resolve(item: roundTripped)
        #expect(offlineSummary.hasCompletedSlides == true)
        #expect(offlineSummary.googleSlidesCount == 10)
        #expect(offlineSummary.hasCompletedDoc == true)
        #expect(offlineSummary.hasCompletedAudio == true)
        #expect(offlineSummary.formattedAudioDuration == "6:24")

        // 7. Legacy ActionItem JSON without artifact fields still decodes cleanly
        let legacyActionJSON = Data(#"{"id":"act_leg","userId":"u1","sessionId":"s1","kind":"searchQuery","title":"Legacy Q","notes":"","status":"completed","uncertain":false,"explicitCommand":true,"createdAt":"2026-12-01T00:00:00Z","updatedAt":"2026-12-01T00:00:00Z"}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(ActionItem.self, from: legacyActionJSON)
        #expect(decodedLegacy.hasAnyRenderedArtifacts == false)
    }

    @Test("ActionSyncMerger preserves rendered artifact pills across sync, clears on dismiss, and supports artifact keyword search")
    func actionSyncMergerArtifactPersistenceAndSearch() {
        let localHydrated = ActionItem(
            id: "act_r1",
            kind: .searchQuery,
            title: "Solid-State Batteries",
            status: .completed,
            condensedAnswer: "Pilot lines reaching 450 Wh/kg.",
            whitePaperId: "wp_act_r1",
            whitePaperStatus: .completed,
            googleDocUrl: "https://docs.google.com/document/d/doc_r1/edit",
            googleSlidesUrl: "https://docs.google.com/presentation/d/slides_r1/edit",
            googleSlidesStatus: .completed,
            googleSlidesCount: 12,
            fullAudioStatus: .completed,
            fullAudioDurationSeconds: 510,
            updatedAt: "2026-12-13T10:00:00Z"
        )
        // Simulate an older backend /api/actions response with a newer timestamp that omits artifact fields
        let remoteWithoutArtifactFields = ActionItem(
            id: "act_r1",
            kind: .searchQuery,
            title: "Solid-State Batteries",
            status: .completed,
            condensedAnswer: "Pilot lines reaching 450 Wh/kg.",
            whitePaperId: "wp_act_r1",
            whitePaperStatus: .completed,
            updatedAt: "2026-12-13T12:00:00Z"
        )

        let merged = ActionSyncMerger.mergeActions(
            local: [localHydrated],
            remote: [remoteWithoutArtifactFields],
            authoritativeRemote: true
        )
        #expect(merged.count == 1)
        #expect(merged[0].googleDocUrl == "https://docs.google.com/document/d/doc_r1/edit")
        #expect(merged[0].googleSlidesUrl == "https://docs.google.com/presentation/d/slides_r1/edit")
        #expect(merged[0].googleSlidesCount == 12)
        #expect(merged[0].fullAudioStatus == .completed)
        #expect(merged[0].fullAudioDurationSeconds == 510)

        // Searching "slides", "docs", or "audio" matches the item with those artifacts
        #expect(ActionSyncMerger.filterActions(merged, query: "slides").map(\.id) == ["act_r1"])
        #expect(ActionSyncMerger.filterActions(merged, query: "docs").map(\.id) == ["act_r1"])
        #expect(ActionSyncMerger.filterActions(merged, query: "audio").map(\.id) == ["act_r1"])

        // Dismissing clears all artifact metadata
        let dismissed = ActionSyncMerger.mergeActions(
            local: [localHydrated],
            remote: [remoteWithoutArtifactFields],
            pendingMutations: [PendingCloudMutation(itemId: "act_r1", kind: .dismiss)],
            authoritativeRemote: true
        )
        #expect(dismissed[0].status == .dismissed)
        #expect(dismissed[0].hasAnyRenderedArtifacts == false)
        #expect(dismissed[0].googleDocUrl == nil)
        #expect(dismissed[0].googleSlidesUrl == nil)
        #expect(dismissed[0].fullAudioStatus == nil)
    }

    @Test("CloudSettings decodes Firebase sign_in_provider, catches split-brain anonymous mismatch, and CloudIdentitySyncRecord round-trips")
    func crossDeviceIdentityClaimsAndICloudSyncRecord() throws {
        func makeJWT(payload: [String: Any]) throws -> String {
            let headerData = try JSONSerialization.data(withJSONObject: ["alg": "RS256", "typ": "JWT"])
            let bodyData = try JSONSerialization.data(withJSONObject: payload)
            let b64: (Data) -> String = {
                $0.base64EncodedString()
                    .replacingOccurrences(of: "+", with: "-")
                    .replacingOccurrences(of: "/", with: "_")
                    .replacingOccurrences(of: "=", with: "")
            }
            return "\(b64(headerData)).\(b64(bodyData)).sig"
        }

        let futureExp = Int(Date().addingTimeInterval(3600).timeIntervalSince1970)
        let googleJWT = try makeJWT(payload: [
            "user_id": "F3VbSOyI99999",
            "exp": futureExp,
            "firebase": ["sign_in_provider": "google.com"],
        ])
        let anonJWT = try makeJWT(payload: [
            "user_id": "Sc3NDyxg11111",
            "exp": futureExp,
            "firebase": ["sign_in_provider": "anonymous"],
        ])

        #expect(CloudSettings.decodeFirebaseSignInProvider(googleJWT) == "google.com")
        #expect(CloudSettings.decodeJWTSubject(googleJWT) == "F3VbSOyI99999")
        #expect(CloudSettings.decodeFirebaseSignInProvider(anonJWT) == "anonymous")

        // 1. Fresh anonymous guest device -> Guest Session, not synced
        let guest = CloudSettings(userId: "Sc3NDyxg11111", firebaseIdToken: anonJWT)
        #expect(guest.isGuestSession)
        #expect(!guest.isCloudAccountSignedIn)
        #expect(!guest.hasSplitBrainAuthMismatch)
        #expect(guest.shortAccountTag == "Sc3NDyxg")

        // 2. Legacy split-brain state (Google OAuth token present, but Firebase JWT still anonymous) -> flagged!
        let splitBrain = CloudSettings(
            userId: "Sc3NDyxg11111",
            userEmail: "user@example.com",
            firebaseIdToken: anonJWT,
            googleAccessToken: "ya29.valid_google_token"
        )
        #expect(splitBrain.hasSplitBrainAuthMismatch)
        #expect(splitBrain.isGuestSession)
        #expect(!splitBrain.isCloudAccountSignedIn)

        // 3. Verified Google Firebase account -> Synced across devices
        let synced = CloudSettings(
            userId: "F3VbSOyI99999",
            userEmail: "user@example.com",
            userDisplayName: "Alex Rivera",
            firebaseIdToken: googleJWT,
            firebaseRefreshToken: "fb-refresh-123",
            googleAccessToken: "ya29.valid_google_token",
            googleRefreshToken: "g-refresh-456",
            sandboxMode: false
        )
        #expect(synced.isCloudAccountSignedIn)
        #expect(!synced.isGuestSession)
        #expect(!synced.hasSplitBrainAuthMismatch)
        #expect(synced.shortAccountTag == "F3VbSOyI")

        // 4. Backward compatibility: decoding legacy CloudSettings JSON missing suppressAutoCloudIdentityRestore defaults to false
        let legacyJSON = Data(#"{"serverURL":"https://meeker.example.run.app","userId":"F3VbSOyI99999","sandboxMode":false}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(CloudSettings.self, from: legacyJSON)
        #expect(decodedLegacy.suppressAutoCloudIdentityRestore == false)

        // 5. CloudIdentitySyncRecord round-trip via InMemoryCloudIdentitySync
        let syncStore = InMemoryCloudIdentitySync()
        #expect(syncStore.read() == nil)
        let record = CloudIdentitySyncRecord(
            userId: "F3VbSOyI99999",
            userEmail: "user@example.com",
            userDisplayName: "Alex Rivera",
            firebaseRefreshToken: "fb-refresh-123",
            googleRefreshToken: "g-refresh-456",
            serverURL: "https://meeker.example.run.app"
        )
        #expect(syncStore.write(record) == true)
        #expect(syncStore.read() == record)
        syncStore.delete()
        #expect(syncStore.read() == nil)
    }

    @Test("MeekerAPIClient fetchSessions honors limit parameter and fetchPreferences decodes cloud settings")
    func apiClientFetchSessionsAndPreferences() async throws {
        final class IdentitySyncStubProtocol: URLProtocol, @unchecked Sendable {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                let url = request.url ?? URL(string: "https://meeker.example.run.app")!
                let urlStr = url.absoluteString
                let data: Data
                let code: Int
                if urlStr.contains("/api/sessions") && urlStr.contains("limit=100") {
                    code = 200
                    data = Data(#"{"sessions":[{"id":"s1","userId":"u1","title":"Morning sync","rawText":"Hello","liveSummary":"","ideasSummary":"","actionItemIds":[],"wordCount":1,"createdAt":"2026-12-13T08:00:00Z","updatedAt":"2026-12-13T08:00:00Z"}]}"#.utf8)
                } else if urlStr.contains("/api/preferences") {
                    code = 200
                    data = Data(#"{"autonomyMode":"auto","allowUncertain":true,"enableDiarization":true,"maxSpeakers":4,"syncAppleCalendar":true,"syncAppleReminders":true,"enableHaptics":false,"voiceName":"Kore","liveThinkingLevel":"MEDIUM","reportStyle":"consulting","timeZone":"America/Los_Angeles","updatedAt":"2026-12-13T18:00:00Z"}"#.utf8)
                } else {
                    code = 404
                    data = Data()
                }
                let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [IdentitySyncStubProtocol.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok", sandboxMode: false),
            session: URLSession(configuration: cfg)
        )
        let fetchedSessions = try await client.fetchSessions(limit: 100)
        #expect(fetchedSessions.count == 1)
        #expect(fetchedSessions[0].title == "Morning sync")

        let fetchedPrefs = try await client.fetchPreferences()
        #expect(fetchedPrefs.autonomyMode == .auto)
        #expect(fetchedPrefs.voiceName == "Kore")
        #expect(fetchedPrefs.reportStyle == .consulting)
        #expect(fetchedPrefs.enableHaptics == false)
    }

    @Test("SlideDeckMode decodes cleanly and startWhitePaperGoogleSlides transmits deckMode & parses QA metadata")
    func slideDeckModeAndSlidesV2Payload() async throws {
        // 1. Enum round-trip & metadata sanity
        for mode in SlideDeckMode.allCases {
            let encoded = try JSONEncoder().encode(mode)
            let decoded = try JSONDecoder().decode(SlideDeckMode.self, from: encoded)
            #expect(decoded == mode)
            #expect(!mode.displayName.isEmpty)
            #expect(!mode.shortName.isEmpty)
            #expect(!mode.slideRangeLabel.isEmpty)
            #expect(!mode.iconName.isEmpty)
        }

        // 2. Legacy WhitePaperReport JSON lacking googleSlidesMode / googleSlidesQaFixes decodes safely
        let legacyReportJSON = Data(#"{"id":"wp_old","userId":"u1","actionItemId":"a1","query":"Q","title":"Legacy Report","abstract":"A","markdown":"Body","sources":[],"assets":[],"style":"editorial","engine":"adk","status":"completed","stageLabel":"Done","progressPercent":100,"wordCount":400,"estimatedReadMinutes":2,"createdAt":"2026-12-13T00:00:00Z","updatedAt":"2026-12-13T00:00:00Z"}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(WhitePaperReport.self, from: legacyReportJSON)
        #expect(decodedLegacy.googleSlidesMode == nil)
        #expect(decodedLegacy.googleSlidesQaFixes == nil)

        // 3. startWhitePaperGoogleSlides sends deckMode in JSON body and decodes mode + QA fixes
        final class SlidesV2StubProtocol: URLProtocol, @unchecked Sendable {
            nonisolated(unsafe) static var lastBodyText: String = ""
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                let url = request.url ?? URL(string: "https://meeker.example.run.app")!
                if let body = request.httpBody {
                    Self.lastBodyText = String(data: body, encoding: .utf8) ?? ""
                } else if let stream = request.httpBodyStream {
                    stream.open()
                    defer { stream.close() }
                    var data = Data()
                    var buf = [UInt8](repeating: 0, count: 1024)
                    while stream.hasBytesAvailable {
                        let read = stream.read(&buf, maxLength: buf.count)
                        if read > 0 { data.append(buf, count: read) } else { break }
                    }
                    Self.lastBodyText = String(data: data, encoding: .utf8) ?? ""
                }
                let resJSON = Data(#"{"ok":true,"report":{"id":"wp_v2","userId":"u1","actionItemId":"a1","query":"Q","title":"Slides V2","abstract":"A","markdown":"Body","sources":[],"assets":[],"style":"consulting","engine":"adk","status":"completed","stageLabel":"Done","progressPercent":100,"wordCount":1200,"estimatedReadMinutes":6,"googleSlidesStyle":"consulting","googleSlidesMode":"keynote","googleSlidesCount":11,"googleSlidesVisualCount":5,"googleSlidesQaFixes":2,"googleSlidesStatus":"completed","googleSlidesUrl":"https://docs.google.com/presentation/d/abc/edit","createdAt":"2026-12-13T00:00:00Z","updatedAt":"2026-12-13T00:00:00Z"}}"#.utf8)
                let resp = HTTPURLResponse(url: url, statusCode: 202, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: resJSON)
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [SlidesV2StubProtocol.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok", googleAccessToken: "ya29.fake", sandboxMode: false),
            session: URLSession(configuration: cfg)
        )
        let report = try await client.startWhitePaperGoogleSlides(
            reportId: "wp_v2",
            style: .consulting,
            deckMode: .keynote,
            force: true
        )
        #expect(SlidesV2StubProtocol.lastBodyText.contains("\"deckMode\":\"keynote\""))
        #expect(SlidesV2StubProtocol.lastBodyText.contains("\"style\":\"consulting\""))
        #expect(report.googleSlidesMode == .keynote)
        #expect(report.googleSlidesQaFixes == 2)
        #expect(report.hasCompletedGoogleSlides)
    }

    @Test("BrandKit, Share Links, Morning Briefing prefs, and Live Meeting Mode models & APIs round-trip cleanly")
    func v2BrandKitSharePushAndMeetingStudio() async throws {
        // 1. BrandKit hex validation & backward-compatible UserPreferences decoding
        #expect(BrandKit.isValidHex("#0F2942"))
        #expect(!BrandKit.isValidHex("javascript:alert(1)"))
        #expect(!BrandKit.isValidHex("#123"))

        let legacyPrefsJSON = Data(#"{"autonomyMode":"consent","allowUncertain":false,"enableDiarization":false,"maxSpeakers":2,"syncAppleCalendar":true,"syncAppleReminders":true,"timeZone":"America/Los_Angeles","updatedAt":"2026-12-13T00:00:00Z"}"#.utf8)
        let decodedPrefs = try JSONDecoder().decode(UserPreferences.self, from: legacyPrefsJSON)
        #expect(decodedPrefs.morningBriefingEnabled == false)
        #expect(decodedPrefs.morningBriefingHour == 7)
        #expect(decodedPrefs.morningBriefingMinute == 30)
        #expect(decodedPrefs.brandKit == nil)

        // 2. MeetingSegment timestamp formatting & distinctSpeakerIds
        let seg1 = MeetingSegment(id: "s1", chunkIndex: 0, speakerId: "Speaker 1", speakerLabel: "Maya", startSeconds: 65, endSeconds: 95, text: "Let's ship v2.")
        let seg2 = MeetingSegment(id: "s2", chunkIndex: 1, speakerId: "Speaker 2", speakerLabel: "Alex", startSeconds: 95, endSeconds: 125, text: "On it.")
        let mtg = MeetingSession(id: "mtg_1", title: "Release Sync", segments: [seg1, seg2])
        #expect(seg1.formattedTimestamp == "01:05")
        #expect(mtg.distinctSpeakerIds == ["Speaker 1", "Speaker 2"])

        // 3. API client round-trip for Share Link, Push Device Registration, and Meeting Session Start
        final class V2StubProtocol: URLProtocol, @unchecked Sendable {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                let url = request.url ?? URL(string: "https://meeker.example.run.app")!
                let path = url.path
                let code: Int
                let data: Data
                if path.hasSuffix("/share") && request.httpMethod == "POST" {
                    code = 200
                    data = Data(#"{"ok":true,"shareLink":{"token":"abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789","reportId":"wp_1","createdAt":"2026-12-13T00:00:00Z","expiresAt":"2026-12-27T00:00:00Z","revoked":false,"viewCount":0,"includeSlidesLink":true,"includeAudio":true,"shareUrl":"https://meeker.example.run.app/r/abcdef"}}"#.utf8)
                } else if path.hasSuffix("/devices/register") {
                    code = 200
                    data = Data(#"{"ok":true}"#.utf8)
                } else if path.hasSuffix("/meetings") && request.httpMethod == "POST" {
                    code = 201
                    data = Data(#"{"ok":true,"meeting":{"id":"mtg_99","userId":"u1","title":"Design Review","status":"recording","speakerNames":{},"segments":[],"decisions":[],"openQuestions":[],"actionItemIds":[],"durationSeconds":0,"createdAt":"2026-12-13T00:00:00Z","updatedAt":"2026-12-13T00:00:00Z"}}"#.utf8)
                } else {
                    code = 404
                    data = Data()
                }
                let resp = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: data)
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [V2StubProtocol.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok", sandboxMode: false),
            session: URLSession(configuration: cfg)
        )
        let share = try await client.createReportShareLink(reportId: "wp_1")
        #expect(share.shareUrl == "https://meeker.example.run.app/r/abcdef")
        #expect(share.includeSlidesLink == true)

        try await client.registerPushDevice(
            deviceId: "dev_1234",
            apnsToken: String(repeating: "a", count: 64),
            morningBriefingEnabled: true,
            morningBriefingHour: 7,
            morningBriefingMinute: 30
        )

        let started = try await client.startMeetingSession(title: "Design Review")
        #expect(started.id == "mtg_99")
        #expect(started.title == "Design Review")
    }

    @Test("SharedStore.seedStarterDataIfNeeded is read-only on subsequent launches (no stateVersion bump or Keychain churn)")
    func seedStarterDataIsReadOnlyAfterFirstSeed() {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-seed-ro-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SharedStore(directoryURL: dir, tokenStore: InMemoryTokenBackend())
        let first = store.seedStarterDataIfNeeded()
        #expect(first.hasSeededDemo == true)
        #expect(first.stateVersion == 1)

        // Second cold launch must read without rewriting disk or bumping stateVersion
        let second = store.seedStarterDataIfNeeded()
        #expect(second.stateVersion == 1)
        #expect(second.actionItems.count == first.actionItems.count)
    }

    @Test("DateFormatting cached formatters handle YMD, local ISO, fractional ISO, and concurrent parsing safely")
    func dateFormattingCachedHelpersWorkConcurrently() async {
        let ymd = DateFormatting.parseISO("2026-12-14")
        #expect(ymd != nil)
        #expect(DateFormatting.ymdString(ymd!) == "2026-12-14")

        let std = DateFormatting.parseISO("2026-12-14T18:30:00Z")
        #expect(std != nil)
        #expect(DateFormatting.isoString(std!) == "2026-12-14T18:30:00Z")

        let frac = DateFormatting.parseISO("2026-12-14T18:30:00.456Z")
        #expect(frac != nil)

        let local = DateFormatting.parseISO("2026-12-14T09:15:00")
        #expect(local != nil)
        #expect(DateFormatting.localISOString(local!) == "2026-12-14T09:15:00")

        // Verify thread-safe concurrent access across multiple tasks
        await withTaskGroup(of: Bool.self) { group in
            for i in 0..<24 {
                group.addTask {
                    let s = String(format: "2026-12-%02d", (i % 28) + 1)
                    guard let d = DateFormatting.parseISO(s) else { return false }
                    return DateFormatting.ymdString(d) == s && !DateFormatting.shortEventString(d).isEmpty
                }
            }
            for await ok in group {
                #expect(ok == true)
            }
        }
    }

    @Test("ActionItem distinguishes background live research from white paper jobs and MeekerAPIClient.fetchAction decodes single item")
    func backgroundLiveResearchStateAndSingleItemFetch() async throws {
        let queuedSearch = ActionItem(
            id: "act_live_res_abc",
            kind: .searchQuery,
            title: "2026 hybrid SUVs",
            status: .pending,
            whitePaperStatus: .researching,
            whitePaperStage: "Researching with Google Search...",
            whitePaperProgress: 20
        )
        #expect(queuedSearch.isBackgroundResearching == true)
        #expect(queuedSearch.isWhitePaperGenerating == false)
        #expect(queuedSearch.isAnyBackgroundJobActive == true)

        let queuedWhitePaper = ActionItem(
            id: "act_live_wp_abc",
            kind: .searchQuery,
            title: "Quantum error correction",
            status: .completed,
            whitePaperId: "wp_act_live_wp_abc",
            whitePaperStatus: .queued,
            whitePaperProgress: 4
        )
        #expect(queuedWhitePaper.isBackgroundResearching == false)
        #expect(queuedWhitePaper.isWhitePaperGenerating == true)
        #expect(queuedWhitePaper.isAnyBackgroundJobActive == true)

        final class SingleActionStub: URLProtocol, @unchecked Sendable {
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                let url = request.url ?? URL(string: "https://meeker.example.run.app/api/actions/act_live_res_abc")!
                let body = Data(#"{"item":{"id":"act_live_res_abc","userId":"u1","sessionId":"s1","kind":"searchQuery","title":"2026 hybrid SUVs","notes":"","status":"completed","condensedAnswer":"Toyota RAV4 Hybrid leads.","uncertain":false,"explicitCommand":true,"createdAt":"2026-12-14T19:00:00Z","updatedAt":"2026-12-14T19:00:15Z"}}"#.utf8)
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: body)
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [SingleActionStub.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok", sandboxMode: false),
            session: URLSession(configuration: cfg)
        )
        let fetched = try await client.fetchAction(id: "act_live_res_abc")
        #expect(fetched.id == "act_live_res_abc")
        #expect(fetched.status == .completed)
        #expect(fetched.isBackgroundResearching == false)
        #expect(fetched.condensedAnswer == "Toyota RAV4 Hybrid leads.")
    }

    @Test("Google Sheets Studio artifacts, Decisions reminder list routing, and ActionSyncMerger preservation")
    func googleSheetsArtifactsAndReminderRouting() throws {
        var item = ActionItem(
            id: "act_sheet_01",
            kind: .searchQuery,
            title: "2026 EV SUV comparison table",
            status: .completed
        )
        let sheetReport = WhitePaperReport(
            id: "sheet_act_sheet_01",
            actionItemId: "act_sheet_01",
            query: "2026 EV SUV comparison table",
            title: "2026 EV SUV Comparison",
            status: .completed,
            googleSheetUrl: "https://docs.google.com/spreadsheets/d/abc123/edit",
            googleSheetTabCount: 3,
            googleSheetRowCount: 18,
            googleSheetStatus: .completed,
            googleSheetProgress: 100
        )
        item.applyArtifactMetadata(from: sheetReport, isStandaloneBrief: true)
        #expect(item.hasCompletedGoogleSheet == true)
        #expect(item.isGeneratingGoogleSheet == false)
        #expect(item.googleSheetTabCount == 3)
        #expect(item.hasAnyRenderedArtifacts == true)

        let summary = ResearchArtifactSummary.resolve(item: item, briefSheetReport: sheetReport)
        #expect(summary.hasCompletedSheet == true)
        #expect(summary.googleSheetTabCount == 3)
        #expect(summary.googleSheetUrl == "https://docs.google.com/spreadsheets/d/abc123/edit")
        #expect(summary.hasAnyArtifacts == true)

        let filtered = ActionSyncMerger.filterActions([item], query: "spreadsheet")
        #expect(filtered.count == 1)

        item.clearResearchArtifacts()
        #expect(item.hasCompletedGoogleSheet == false)
        #expect(item.googleSheetUrl == nil)

        let localTask = ActionItem(
            id: "act_task_route",
            kind: .task,
            title: "Buy oat milk",
            status: .pending,
            suggestedReminderListId: "cal-groceries",
            suggestedReminderListName: "Groceries",
            updatedAt: "2026-12-14T20:00:00Z"
        )
        let remoteTaskWithoutRoute = ActionItem(
            id: "act_task_route",
            kind: .task,
            title: "Buy oat milk",
            status: .created,
            updatedAt: "2026-12-14T20:01:00Z"
        )
        let merged = ActionSyncMerger.mergeActions(local: [localTask], remote: [remoteTaskWithoutRoute])
        #expect(merged.first?.suggestedReminderListId == "cal-groceries")
        #expect(merged.first?.suggestedReminderListName == "Groceries")
    }

    @Test("CloudConfigResponse decodes v2.1.0 decisionsApiEnabled and apnsConfigured flags")
    func cloudConfigDecodesV210Flags() throws {
        let json = Data(#"{"service":"meeker-cloud","version":"2.1.0","model":"gemini-4-hydrogen","store":"firestore","firebaseReady":true,"decisionsApiEnabled":true,"apnsConfigured":false}"#.utf8)
        let decoded = try JSONDecoder().decode(CloudConfigResponse.self, from: json)
        #expect(decoded.version == "2.1.0")
        #expect(decoded.decisionsApiEnabled == true)
        #expect(decoded.apnsConfigured == false)
    }

    @Test("PlanResponse and ActionItem decode custom 25-slide presentation deliverable metadata")
    func customSlideDeckDeliverableMetadata() throws {
        let json = Data(#"{"ideasSummary":"25-slide deck","calendarEvents":[],"tasks":[],"searchQueries":[{"query":"Global Warming","explicitCommand":true,"requestedArtifact":"slides","requestedSlideCount":25,"audience":"college freshmen","instructions":"Factual and engaging with speaker notes"}]}"#.utf8)
        let plan = try JSONDecoder().decode(PlanResponse.self, from: json)
        #expect(plan.searchQueries?.count == 1)
        let sq = try #require(plan.searchQueries?.first)
        #expect(sq.requestedArtifact == .slides)
        #expect(sq.requestedSlideCount == 25)
        #expect(sq.audience == "college freshmen")

        let item = ActionItem(
            id: "act_slides_25",
            kind: .searchQuery,
            title: sq.query,
            requestedArtifact: sq.requestedArtifact,
            requestedSlideCount: sq.requestedSlideCount,
            deliverableAudience: sq.audience,
            deliverableInstructions: sq.instructions
        )
        let merged = ActionSyncMerger.mergeActions(
            local: [item],
            remote: [ActionItem(id: "act_slides_25", kind: .searchQuery, title: sq.query, updatedAt: "2026-12-15T00:00:00Z")]
        )
        #expect(merged.first?.requestedArtifact == .slides)
        #expect(merged.first?.requestedSlideCount == 25)
        #expect(merged.first?.deliverableAudience == "college freshmen")
    }

    @Test("MeekerAPIClient iterative Refine endpoints target Slides, Sheets, and White Paper routes")
    func iterativeStudioRefineEndpoints() async throws {
        final class RefineStubProtocol: URLProtocol, @unchecked Sendable {
            nonisolated(unsafe) static var visitedPaths: [String] = []
            nonisolated(unsafe) static var lastBody: String = ""
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                if let path = request.url?.path { Self.visitedPaths.append(path) }
                if let body = request.httpBody {
                    Self.lastBody = String(data: body, encoding: .utf8) ?? ""
                } else if let stream = request.httpBodyStream {
                    stream.open()
                    var data = Data()
                    var buf = [UInt8](repeating: 0, count: 4096)
                    while stream.hasBytesAvailable {
                        let n = stream.read(&buf, maxLength: buf.count)
                        if n > 0 { data.append(buf, count: n) } else { break }
                    }
                    stream.close()
                    Self.lastBody = String(data: data, encoding: .utf8) ?? ""
                }
                let payload = Data(#"{"ok":true,"report":{"id":"wp_r1","userId":"u1","actionItemId":"a1","query":"Climate","title":"Climate 101","abstract":"Summary","markdown":"Intro","sources":[],"assets":[],"style":"academic","engine":"slides-studio-grounded","status":"completed","stageLabel":"Refining","progressPercent":100,"wordCount":200,"estimatedReadMinutes":1,"googleSlidesStatus":"queued","googleSheetStatus":"structuring","createdAt":"2026-12-14T20:00:00Z","updatedAt":"2026-12-14T20:00:00Z"}}"#.utf8)
                let resp = HTTPURLResponse(url: request.url!, statusCode: 202, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: payload)
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }

        RefineStubProtocol.visitedPaths = []
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [RefineStubProtocol.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok", googleAccessToken: "ya29.fake", sandboxMode: false),
            session: URLSession(configuration: cfg)
        )

        _ = try await client.refineWhitePaperGoogleSlides(
            reportId: "wp_r1",
            instructions: "Make slide 12 more visual",
            style: .academic,
            deckMode: .strategy,
            targetSlideCount: 25
        )
        #expect(RefineStubProtocol.lastBody.contains("Make slide 12 more visual"))
        #expect(RefineStubProtocol.lastBody.contains("\"targetSlideCount\":25"))

        _ = try await client.refineWhitePaperGoogleSheet(
            reportId: "wp_r1",
            instructions: "Add a 2027 forecast column"
        )
        #expect(RefineStubProtocol.lastBody.contains("Add a 2027 forecast column"))

        _ = try await client.refineWhitePaper(
            reportId: "wp_r1",
            instructions: "Add a section on nuclear fusion"
        )
        #expect(RefineStubProtocol.lastBody.contains("Add a section on nuclear fusion"))
        #expect(RefineStubProtocol.visitedPaths == [
            "/api/research/reports/wp_r1/google-slides/refine",
            "/api/research/reports/wp_r1/google-sheet/refine",
            "/api/research/reports/wp_r1/refine",
        ])
    }

    @Test("ResearchArtifactSummary resolves live in-progress Slides, Sheets, and Audio directly from ActionItem before report hydration")
    func artifactSummaryMirrorsLiveItemProgressWithoutReport() {
        let item = ActionItem(
            id: "act_live_progress",
            kind: .searchQuery,
            title: "Global Warming 25-Slide Deck",
            status: .pending,
            googleSlidesStatus: .illustrating,
            googleSlidesProgress: 56,
            googleSheetStatus: .structuring,
            googleSheetProgress: 42,
            requestedArtifact: .slides,
            requestedSlideCount: 25,
            fullAudioStatus: .synthesizing,
            fullAudioProgress: 30
        )
        let summary = ResearchArtifactSummary.resolve(item: item)
        #expect(summary.isGeneratingSlides)
        #expect(summary.googleSlidesProgress == 56)
        #expect(summary.isGeneratingSheet)
        #expect(summary.googleSheetProgress == 42)
        #expect(summary.isGeneratingAudio)
        #expect(summary.fullAudioProgress == 30)
        #expect(summary.hasAnyArtifacts)
        #expect(item.isAnyBackgroundJobActive)
    }

    @Test("v2.3.0 Infographic, 2-Host Podcast, Editorial Voice & Slide Critique models decode and resolve cleanly")
    func v230StudioModelsAndArtifactSummary() throws {
        // Backward-compatible UserPreferences decoding (missing new v2.3.0 keys default cleanly)
        let legacyPrefsJSON = Data(#"{"autonomyMode":"auto","timeZone":"America/Los_Angeles"}"#.utf8)
        let decodedPrefs = try JSONDecoder().decode(UserPreferences.self, from: legacyPrefsJSON)
        #expect(decodedPrefs.editorialVoice == .briefer)
        #expect(decodedPrefs.defaultInfographicOrientation == .portrait)

        // Infographic + Podcast artifact summary resolution + clearResearchArtifacts
        var item = ActionItem(
            id: "act_v230",
            kind: .searchQuery,
            title: "Global Renewable Capacity 2020-2026",
            status: .completed,
            requestedArtifact: .infographic,
            requestedInfographicOrientation: .landscape
        )
        let report = WhitePaperReport(
            id: "wp_info_act_v230",
            actionItemId: item.id,
            query: item.title,
            title: item.title,
            editorialVoice: .analyst,
            citationCoverage: 0.94,
            qualityScore: 93,
            narrativeArcName: "Data Storytelling",
            infographicStatus: .completed,
            infographicProgress: 100,
            infographicOrientation: .landscape,
            infographicAssetId: "infographic-main",
            infographicDriveUrl: "https://drive.google.com/file/d/abc/view",
            fullAudioStatus: .completed,
            fullAudioProgress: 100,
            fullAudioAssetId: "audio-full",
            fullAudioDurationSeconds: 265,
            fullAudioFormat: .podcast,
            fullAudioPodcastStyle: .debate,
            fullAudioCohostVoiceName: "Puck"
        )
        item.applyArtifactMetadata(from: report, isStandaloneBrief: false)
        #expect(item.hasCompletedInfographic)
        #expect(item.infographicOrientation == .landscape)
        #expect(item.fullAudioFormat == .podcast)

        let summary = ResearchArtifactSummary.resolve(item: item, primaryReport: report)
        #expect(summary.hasCompletedInfographic)
        #expect(summary.infographicOrientation == .landscape)
        #expect(summary.infographicReportId == "wp_info_act_v230")
        #expect(summary.hasCompletedAudio)
        #expect(summary.fullAudioFormat == .podcast)
        #expect(summary.hasAnyArtifacts)

        item.clearResearchArtifacts()
        #expect(!item.hasCompletedInfographic)
        #expect(item.infographicOrientation == nil)
        #expect(item.fullAudioFormat == nil)

        // Slide critique presets & editorial voices enumerate all 5 options cleanly
        #expect(EditorialVoice.allCases.count == 5)
        #expect(SlideCritiquePreset.allCases.count == 5)
        #expect(PodcastStyle.allCases.count == 6)
        #expect(InfographicOrientation.portrait.aspectRatio < 1.0)
        #expect(InfographicOrientation.landscape.aspectRatio > 1.5)
    }

    @Test("MeekerAPIClient v2.3.0 routes hit infographic, critique, and podcast payloads accurately")
    func apiClientV230StudioEndpoints() async throws {
        final class V230StubProtocol: URLProtocol, @unchecked Sendable {
            nonisolated(unsafe) static var visitedPaths: [String] = []
            nonisolated(unsafe) static var bodiesByPath: [String: String] = [:]
            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
            override func startLoading() {
                let path = request.url?.path ?? ""
                Self.visitedPaths.append(path)
                var bodyStr = ""
                if let body = request.httpBody {
                    bodyStr = String(data: body, encoding: .utf8) ?? ""
                } else if let stream = request.httpBodyStream {
                    stream.open()
                    var data = Data()
                    var buf = [UInt8](repeating: 0, count: 4096)
                    while stream.hasBytesAvailable {
                        let n = stream.read(&buf, maxLength: buf.count)
                        if n > 0 { data.append(buf, count: n) } else { break }
                    }
                    stream.close()
                    bodyStr = String(data: data, encoding: .utf8) ?? ""
                }
                Self.bodiesByPath[path] = bodyStr
                if path.hasSuffix("/infographic/image") {
                    let pngStub = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
                    let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/png"])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: pngStub)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }
                if path.hasSuffix("/google-slides/critique") {
                    let json = Data(#"{"ok":true,"critique":{"preset":"throughline","headline":"Tighten Act 2","summary":"Slide 8 repeats Slide 5.","estimatedMinutes":12.5,"narrativeArcName":"Learning Journey","findings":[{"slideNumber":8,"severity":"high","dimension":"story","issue":"Repeats Slide 5 metric","suggestion":"Replace with mitigation case study"}],"suggestedRefinementPrompt":"Replace slide 8 with a mitigation case study"}}"#.utf8)
                    let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: json)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }
                let reportJson = Data(#"{"ok":true,"report":{"id":"wp_v230","userId":"u1","actionItemId":"a1","query":"Renewables","title":"Renewables 2026","abstract":"Summary","markdown":"Body","sources":[],"assets":[],"style":"editorial","editorialVoice":"analyst","engine":"infographic-studio","status":"completed","stageLabel":"Complete","progressPercent":100,"wordCount":200,"estimatedReadMinutes":1,"infographicStatus":"queued","infographicOrientation":"landscape","fullAudioStatus":"queued","fullAudioFormat":"podcast","fullAudioPodcastStyle":"debate","createdAt":"2026-12-14T20:00:00Z","updatedAt":"2026-12-14T20:00:00Z"}}"#.utf8)
                let resp = HTTPURLResponse(url: request.url!, statusCode: 202, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: reportJson)
                client?.urlProtocolDidFinishLoading(self)
            }
            override func stopLoading() {}
        }

        V230StubProtocol.visitedPaths = []
        V230StubProtocol.bodiesByPath = [:]
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [V230StubProtocol.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok", sandboxMode: false),
            session: URLSession(configuration: cfg)
        )

        _ = try await client.startWhitePaperInfographic(reportId: "wp_v230", orientation: .landscape, style: .consulting)
        _ = try await client.refineWhitePaperInfographic(reportId: "wp_v230", instructions: "Switch to portrait", orientation: .portrait)
        let img = try await client.fetchWhitePaperInfographicImage(reportId: "wp_v230")
        let critique = try await client.critiqueWhitePaperSlides(reportId: "wp_v230", preset: .throughline)
        _ = try await client.startWhitePaperFullAudio(reportId: "wp_v230", voiceName: "Aoede", format: .podcast, podcastStyle: .debate, cohostVoiceName: "Puck")

        #expect(img.data.count == 8)
        #expect(img.mimeType == "image/png")
        #expect(critique.narrativeArcName == "Learning Journey")
        #expect(critique.findings.count == 1)
        #expect(V230StubProtocol.bodiesByPath["/api/research/reports/wp_v230/infographic"]?.contains("\"landscape\"") == true)
        #expect(V230StubProtocol.bodiesByPath["/api/research/reports/wp_v230/audio"]?.contains("\"podcast\"") == true)
        #expect(V230StubProtocol.bodiesByPath["/api/research/reports/wp_v230/audio"]?.contains("\"debate\"") == true)
    }

    @Test("v2.3.1 MeekerAPIClient Google Sheet routes send freshDataQuery with empty fallback markdown and actionItemId")
    func apiClientV231GoogleSheetInPlacePayloads() async throws {
        final class SheetV231StubProtocol: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) static var visitedPaths: [String] = []
            nonisolated(unsafe) static var bodies: [String] = []

            static func reset() {
                lock.lock()
                defer { lock.unlock() }
                visitedPaths = []
                bodies = []
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let path = request.url?.path ?? ""
                var bodyStr = ""
                if let body = request.httpBody {
                    bodyStr = String(data: body, encoding: .utf8) ?? ""
                } else if let stream = request.httpBodyStream {
                    stream.open()
                    var data = Data()
                    var buf = [UInt8](repeating: 0, count: 4096)
                    while stream.hasBytesAvailable {
                        let n = stream.read(&buf, maxLength: buf.count)
                        if n > 0 { data.append(buf, count: n) } else { break }
                    }
                    stream.close()
                    bodyStr = String(data: data, encoding: .utf8) ?? ""
                }

                Self.lock.lock()
                Self.visitedPaths.append(path)
                Self.bodies.append(bodyStr)
                Self.lock.unlock()

                let payload: Data
                if path == "/api/research/google-sheet" {
                    payload = Data(#"{"ok":true,"item":{"id":"act_retire_01","userId":"u1","sessionId":"s1","kind":"searchQuery","title":"Top 10 US Retirement Locations","notes":"Google Sheet workbook","status":"pending","requestedArtifact":"sheet","googleSheetStatus":"researching","googleSheetProgress":6,"uncertain":false,"explicitCommand":true,"createdAt":"2026-12-15T00:00:00Z","updatedAt":"2026-12-15T00:00:00Z"},"report":{"id":"sheet_act_retire_01","userId":"u1","actionItemId":"act_retire_01","query":"Top 10 US Retirement Locations","title":"Top 10 US Retirement Locations","abstract":"","markdown":"","sources":[],"assets":[],"style":"consulting","engine":"research-brief-sheets","status":"completed","stageLabel":"Complete","progressPercent":100,"wordCount":0,"estimatedReadMinutes":1,"googleSheetStatus":"researching","googleSheetProgress":6,"createdAt":"2026-12-15T00:00:00Z","updatedAt":"2026-12-15T00:00:00Z"}}"#.utf8)
                } else {
                    payload = Data(#"{"ok":true,"report":{"id":"sheet_act_retire_01","userId":"u1","actionItemId":"act_retire_01","query":"Top 10 US Retirement Locations","title":"Top 10 US Retirement Locations","abstract":"","markdown":"","sources":[],"assets":[],"style":"consulting","engine":"research-brief-sheets","status":"completed","stageLabel":"Complete","progressPercent":100,"wordCount":0,"estimatedReadMinutes":1,"googleSheetStatus":"researching","googleSheetProgress":6,"createdAt":"2026-12-15T00:00:00Z","updatedAt":"2026-12-15T00:00:00Z"}}"#.utf8)
                }
                let resp = HTTPURLResponse(url: request.url!, statusCode: 202, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: payload)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        SheetV231StubProtocol.reset()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [SheetV231StubProtocol.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok", googleAccessToken: "ya29.fake", sandboxMode: false),
            session: URLSession(configuration: cfg)
        )

        // 1. startWhitePaperGoogleSheet with freshDataQuery encodes both freshDataQuery AND empty-markdown fallbackReport
        let emptyFallback = WhitePaperReport(
            id: "sheet_act_retire_01",
            actionItemId: "act_retire_01",
            query: "Top 10 US Retirement Locations",
            title: "Top 10 US Retirement Locations",
            abstract: "",
            markdown: "",
            sources: [],
            style: .consulting,
            status: .completed
        )
        let started = try await client.startWhitePaperGoogleSheet(
            reportId: "sheet_act_retire_01",
            style: .consulting,
            freshDataQuery: "Top 10 US Retirement Locations",
            force: false,
            fallbackReport: emptyFallback
        )
        #expect(started.id == "sheet_act_retire_01")
        #expect(started.googleSheetStatus == .researching)

        let body1 = try #require(SheetV231StubProtocol.bodies.first)
        let json1 = try #require(try JSONSerialization.jsonObject(with: Data(body1.utf8)) as? [String: Any])
        #expect(json1["freshDataQuery"] as? String == "Top 10 US Retirement Locations")
        let fb1 = try #require(json1["fallbackReport"] as? [String: Any])
        #expect(fb1["actionItemId"] as? String == "act_retire_01")
        #expect(fb1["markdown"] as? String == "")

        // 2. Without freshDataQuery, an empty-markdown fallbackReport is still omitted cleanly
        _ = try await client.startWhitePaperGoogleSheet(
            reportId: "sheet_act_retire_01",
            style: .consulting,
            freshDataQuery: nil,
            force: false,
            fallbackReport: emptyFallback
        )
        let body2 = SheetV231StubProtocol.bodies[1]
        let json2 = try #require(try JSONSerialization.jsonObject(with: Data(body2.utf8)) as? [String: Any])
        #expect(json2["freshDataQuery"] == nil)
        #expect(json2["fallbackReport"] == nil)

        // 3. startStandaloneGoogleSheet forwards actionItemId so backend updates existing item in place
        let standalone = try await client.startStandaloneGoogleSheet(
            query: "Top 10 US Retirement Locations",
            style: .consulting,
            actionItemId: "act_retire_01"
        )
        #expect(standalone.item.id == "act_retire_01")
        let body3 = SheetV231StubProtocol.bodies[2]
        let json3 = try #require(try JSONSerialization.jsonObject(with: Data(body3.utf8)) as? [String: Any])
        #expect(json3["actionItemId"] as? String == "act_retire_01")
        #expect(json3["query"] as? String == "Top 10 US Retirement Locations")
        #expect(SheetV231StubProtocol.visitedPaths == [
            "/api/research/reports/sheet_act_retire_01/google-sheet",
            "/api/research/reports/sheet_act_retire_01/google-sheet",
            "/api/research/google-sheet",
        ])
    }

    @Test("v2.3.1 Pending items with active cloud studio jobs are cleanly separated from items awaiting Review approval")
    func activeBackgroundJobsExcludedFromReviewApprovalFilter() {
        let awaitingApprovalTask = ActionItem(
            id: "act_review_task",
            kind: .task,
            title: "Email CPA about Q4 deductions",
            status: .pending
        )
        let awaitingApprovalSheet = ActionItem(
            id: "act_review_sheet",
            kind: .searchQuery,
            title: "Top 10 US Retirement Locations Comparative Data Table",
            status: .pending,
            requestedArtifact: .sheet
        )
        let runningSheet = ActionItem(
            id: "act_running_sheet",
            kind: .searchQuery,
            title: "Top 10 US Retirement Locations Comparative Data Table",
            status: .pending,
            googleSheetStatus: .researching,
            googleSheetProgress: 18,
            requestedArtifact: .sheet
        )
        let runningSlides = ActionItem(
            id: "act_running_slides",
            kind: .searchQuery,
            title: "Retirement Strategy Deck",
            status: .pending,
            googleSlidesStatus: .illustrating,
            googleSlidesProgress: 42,
            requestedArtifact: .slides
        )
        let runningInfographic = ActionItem(
            id: "act_running_info",
            kind: .searchQuery,
            title: "Retirement Comparison Visual",
            status: .pending,
            infographicStatus: .rendering,
            infographicProgress: 65,
            requestedArtifact: .infographic
        )
        let runningWhitePaper = ActionItem(
            id: "act_running_wp",
            kind: .searchQuery,
            title: "Retirement White Paper",
            status: .pending,
            whitePaperId: "wp_act_running_wp",
            whitePaperStatus: .writing,
            whitePaperProgress: 50,
            requestedArtifact: .whitepaper
        )
        let failedSheet = ActionItem(
            id: "act_failed_sheet",
            kind: .searchQuery,
            title: "Failed Sheet Retry",
            status: .pending,
            googleSheetStatus: .failed,
            requestedArtifact: .sheet
        )

        let all = [
            awaitingApprovalTask,
            awaitingApprovalSheet,
            runningSheet,
            runningSlides,
            runningInfographic,
            runningWhitePaper,
            failedSheet,
        ]
        let reviewQueue = all.filter { $0.status == .pending && !$0.isAnyBackgroundJobActive }
        let activeBackground = all.filter { $0.status == .pending && $0.isAnyBackgroundJobActive }

        #expect(reviewQueue.map(\.id) == ["act_review_task", "act_review_sheet", "act_failed_sheet"])
        #expect(activeBackground.map(\.id) == [
            "act_running_sheet",
            "act_running_slides",
            "act_running_info",
            "act_running_wp",
        ])
        #expect(!awaitingApprovalTask.isAnyBackgroundJobActive)
        #expect(!awaitingApprovalSheet.isAnyBackgroundJobActive)
        #expect(runningSheet.isAnyBackgroundJobActive)
        #expect(runningSlides.isAnyBackgroundJobActive)
        #expect(runningInfographic.isAnyBackgroundJobActive)
        #expect(runningWhitePaper.isAnyBackgroundJobActive)
    }

    @Test("v2.4.0 VisualThemePreset catalog exposes all 21 curated themes across 5 categories with alias resolution")
    func v240VisualThemeCatalogAndResolution() {
        #expect(VisualThemePreset.all.count == 21)
        #expect(Set(VisualThemePreset.all.map(\.id)).count == 21)

        // All 5 categories represented with exact display names (5 in editorial incl. Tufte Evidence, 4 in others)
        #expect(VisualThemeCategory.allCases.count == 5)
        #expect(VisualThemeCategory.executive.displayName == "Executive")
        #expect(VisualThemeCategory.editorial.displayName == "Editorial")
        #expect(VisualThemeCategory.technical.displayName == "Data & Tech")
        #expect(VisualThemeCategory.illustrated.displayName == "Illustrated")
        #expect(VisualThemeCategory.dark.displayName == "Dark & Bold")

        for category in VisualThemeCategory.allCases {
            let group = VisualThemePreset.themes(in: category)
            #expect(group.count == (category == .editorial ? 5 : 4))
        }

        // Every preset has valid #RRGGBB hexes and non-empty metadata
        for theme in VisualThemePreset.all {
            #expect(!theme.name.isEmpty)
            #expect(!theme.shortName.isEmpty)
            #expect(!theme.tagline.isEmpty)
            #expect(!theme.iconName.isEmpty)
            #expect(BrandKit.isValidHex(theme.canvasBgHex))
            #expect(BrandKit.isValidHex(theme.surfaceBgHex))
            #expect(BrandKit.isValidHex(theme.darkBgHex))
            #expect(BrandKit.isValidHex(theme.accentHex))
            #expect(BrandKit.isValidHex(theme.secondaryHex))
        }

        // Case-insensitive, kebab-case, space-separated, and alias lookups
        #expect(VisualThemePreset.find("swiss_modernism")?.id == "swiss_modernism")
        #expect(VisualThemePreset.find("SWISS-MODERNISM")?.id == "swiss_modernism")
        #expect(VisualThemePreset.find("Isometric 3D")?.id == "isometric_3d")
        #expect(VisualThemePreset.find("vintage blueprint")?.id == "vintage_blueprint")
        #expect(VisualThemePreset.find("eclipse")?.id == "eclipse_dark")
        #expect(VisualThemePreset.find("riso")?.id == "risograph_print")
        #expect(VisualThemePreset.find("xsf-collective-blueprint")?.id == "xsf_blueprint")
        #expect(VisualThemePreset.find("stripe")?.id == "aurora_indigo")
        #expect(VisualThemePreset.find("tufte")?.id == "tufte_evidence")
        #expect(VisualThemePreset.find("crispy")?.id == "tufte_evidence")
        #expect(VisualThemePreset.find("Crispy")?.id == "tufte_evidence")
        #expect(VisualThemePreset.find("Edward Tufte")?.id == "tufte_evidence")
        #expect(VisualThemePreset.find("tufte-evidence")?.id == "tufte_evidence")
        #expect(VisualThemePreset.find("unknown_nonsense") == nil)
        #expect(VisualThemePreset.find("   ") == nil)
        #expect(VisualThemePreset.find(nil) == nil)

        // Default theme mapping for every ReportStyle
        #expect(VisualThemePreset.defaultTheme(for: .editorial).id == "editorial_magazine")
        #expect(VisualThemePreset.defaultTheme(for: .consulting).id == "executive_summary")
        #expect(VisualThemePreset.defaultTheme(for: .academic).id == "mathematical_zen")
        #expect(VisualThemePreset.defaultTheme(for: .technical).id == "data_dashboard")
        #expect(VisualThemePreset.defaultTheme(for: .minimalist).id == "swiss_modernism")
        #expect(VisualThemePreset.defaultTheme(for: .tufte).id == "tufte_evidence")

        // resolve(_:fallbackStyle:)
        #expect(VisualThemePreset.resolve(nil, fallbackStyle: .consulting).id == "executive_summary")
        #expect(VisualThemePreset.resolve("nonexistent", fallbackStyle: .technical).id == "data_dashboard")
        let cyber = VisualThemePreset.resolve("cyber-galactic", fallbackStyle: .editorial)
        #expect(cyber.id == "cyber_galactic")
        #expect(cyber.isDark == true)
    }

    @Test("v2.4.0 Legacy WhitePaperReport JSON decodes cleanly and synthesizes single variants across Infographic, Slides, and Docs")
    func v240LegacyReportVariantSynthesisAndPartialResilience() throws {
        let legacyJSON = Data(#"""
        {
          "id": "wp_legacy_240",
          "userId": "u1",
          "actionItemId": "act_legacy_240",
          "query": "Solid-State Batteries 2026",
          "title": "Solid-State Battery Outlook",
          "abstract": "Summary",
          "markdown": "# Outlook\nBody text.",
          "sources": [],
          "assets": [],
          "style": "consulting",
          "engine": "vertex-adk-multi-agent",
          "status": "completed",
          "stageLabel": "Complete",
          "progressPercent": 100,
          "wordCount": 1800,
          "estimatedReadMinutes": 7,
          "googleDocId": "gdoc_legacy_1",
          "googleDocUrl": "https://docs.google.com/document/d/gdoc_legacy_1/edit",
          "googleDriveFolderUrl": "https://drive.google.com/drive/folders/fld_1",
          "exportedToDriveAt": "2026-12-14T10:00:00Z",
          "googleSlidesId": "gslides_legacy_1",
          "googleSlidesUrl": "https://docs.google.com/presentation/d/gslides_legacy_1/edit",
          "googleSlidesTitle": "Solid-State Board Deck",
          "googleSlidesStyle": "technical",
          "googleSlidesMode": "executive",
          "googleSlidesCount": 10,
          "googleSlidesStatus": "completed",
          "narrativeArcName": "SCQA",
          "exportedToSlidesAt": "2026-12-14T11:00:00Z",
          "infographicStatus": "completed",
          "infographicProgress": 100,
          "infographicOrientation": "landscape",
          "infographicStyle": "minimalist",
          "infographicTitle": "Battery Density Map",
          "infographicCaption": "Wh/kg trajectory 2024–2030",
          "infographicDriveUrl": "https://drive.google.com/file/d/info_1/view",
          "exportedInfographicAt": "2026-12-14T12:00:00Z",
          "createdAt": "2026-12-14T09:00:00Z",
          "updatedAt": "2026-12-14T12:05:00Z"
        }
        """#.utf8)

        let report = try JSONDecoder().decode(WhitePaperReport.self, from: legacyJSON)
        #expect(report.infographicVariants == nil)
        #expect(report.slidesVariants == nil)
        #expect(report.googleDocVariants == nil)

        // Legacy Infographic variant synthesized cleanly
        #expect(report.resolvedInfographicVariants.count == 1)
        let infoVar = try #require(report.resolvedInfographicVariants.first)
        #expect(infoVar.assetId == "infographic-main")
        #expect(infoVar.orientation == .landscape)
        #expect(infoVar.style == .minimalist)
        #expect(infoVar.visualThemeId == "swiss_modernism")
        #expect(infoVar.visualThemeName == "Swiss Modernism")
        #expect(infoVar.title == "Battery Density Map")
        #expect(infoVar.caption == "Wh/kg trajectory 2024–2030")
        #expect(infoVar.driveUrl == "https://drive.google.com/file/d/info_1/view")
        #expect(infoVar.createdAt == "2026-12-14T12:00:00Z")

        // Legacy Slides variant synthesized cleanly
        #expect(report.resolvedSlidesVariants.count == 1)
        let slidesVar = try #require(report.resolvedSlidesVariants.first)
        #expect(slidesVar.slidesId == "gslides_legacy_1")
        #expect(slidesVar.slidesUrl == "https://docs.google.com/presentation/d/gslides_legacy_1/edit")
        #expect(slidesVar.style == .technical)
        #expect(slidesVar.visualThemeId == "data_dashboard")
        #expect(slidesVar.visualThemeName == "Data Dashboard")
        #expect(slidesVar.deckMode == .executive)
        #expect(slidesVar.slideCount == 10)
        #expect(slidesVar.narrativeArcName == "SCQA")

        // Legacy Google Doc variant synthesized cleanly
        #expect(report.resolvedGoogleDocVariants.count == 1)
        let docVar = try #require(report.resolvedGoogleDocVariants.first)
        #expect(docVar.docId == "gdoc_legacy_1")
        #expect(docVar.docUrl == "https://docs.google.com/document/d/gdoc_legacy_1/edit")
        #expect(docVar.style == .consulting)
        #expect(docVar.visualThemeId == "executive_summary")
        #expect(docVar.visualThemeName == "Executive Summary")

        // Partial backend variant payload with unknown enums / omitted fields decodes resiliently
        let partialInfoJSON = Data(#"{"id":"var_partial","assetId":"infographic-var-9","orientation":"square_future","style":"unknown_style","visualThemeId":"vintage_blueprint","title":"Draft"}"#.utf8)
        let partialInfo = try JSONDecoder().decode(InfographicVariant.self, from: partialInfoJSON)
        #expect(partialInfo.id == "var_partial")
        #expect(partialInfo.assetId == "infographic-var-9")
        #expect(partialInfo.orientation == .portrait)
        #expect(partialInfo.style == .editorial)
        #expect(partialInfo.visualThemeId == "vintage_blueprint")
        #expect(partialInfo.visualThemeName == "Vintage Blueprint")

        // Incomplete infographic without variants yields empty resolved list
        var inProgress = report
        inProgress.infographicStatus = .rendering
        #expect(inProgress.resolvedInfographicVariants.isEmpty)
    }

    @Test("v2.4.0 Multi-variant WhitePaperReport JSON, ActionItem counts, ResearchArtifactSummary, and UserPreferences theme defaults")
    func v240MultiVariantDecodingAndPreferences() throws {
        let multiJSON = Data(#"""
        {
          "id": "wp_multi_240",
          "userId": "u1",
          "actionItemId": "act_multi_240",
          "query": "AI Infrastructure CapEx 2026",
          "title": "AI Infrastructure CapEx",
          "abstract": "Multi-variant report",
          "markdown": "# CapEx\nDetails.",
          "sources": [],
          "assets": [],
          "style": "editorial",
          "engine": "vertex-adk-multi-agent",
          "status": "completed",
          "stageLabel": "Complete",
          "progressPercent": 100,
          "wordCount": 2400,
          "estimatedReadMinutes": 9,
          "googleDocId": "doc_2",
          "googleDocUrl": "https://docs.google.com/document/d/doc_2/edit",
          "googleDocThemeId": "xsf_blueprint",
          "googleDocVariants": [
            {"id":"dv_1","docId":"doc_1","docUrl":"https://docs.google.com/document/d/doc_1/edit","title":"CapEx — Editorial","style":"editorial","visualThemeId":"editorial_magazine","visualThemeName":"Editorial Magazine","createdAt":"2026-12-14T10:00:00Z"},
            {"id":"dv_2","docId":"doc_2","docUrl":"https://docs.google.com/document/d/doc_2/edit","title":"CapEx — Architectural","style":"minimalist","visualThemeId":"xsf_blueprint","visualThemeName":"Architectural White","createdAt":"2026-12-14T11:00:00Z"}
          ],
          "googleSlidesId": "sl_2",
          "googleSlidesUrl": "https://docs.google.com/presentation/d/sl_2/edit",
          "googleSlidesStatus": "completed",
          "googleSlidesThemeId": "eclipse_dark",
          "googleSlidesCount": 12,
          "slidesVariants": [
            {"id":"sv_1","slidesId":"sl_1","slidesUrl":"https://docs.google.com/presentation/d/sl_1/edit","title":"Board Deck","style":"consulting","visualThemeId":"executive_summary","visualThemeName":"Executive Summary","deckMode":"executive","slideCount":10,"createdAt":"2026-12-14T10:15:00Z"},
            {"id":"sv_2","slidesId":"sl_2","slidesUrl":"https://docs.google.com/presentation/d/sl_2/edit","title":"Keynote Dark","style":"technical","visualThemeId":"eclipse_dark","visualThemeName":"Eclipse Dark","deckMode":"keynote","slideCount":12,"narrativeArcName":"Sparkline","createdAt":"2026-12-14T11:15:00Z"}
          ],
          "infographicStatus": "completed",
          "infographicProgress": 100,
          "infographicOrientation": "landscape",
          "infographicThemeId": "cyber_galactic",
          "infographicAssetId": "infographic-var-3",
          "infographicVariants": [
            {"id":"iv_1","assetId":"infographic-var-1","orientation":"portrait","style":"editorial","visualThemeId":"risograph_print","visualThemeName":"Risograph Print","title":"CapEx Poster","createdAt":"2026-12-14T10:30:00Z"},
            {"id":"iv_2","assetId":"infographic-var-2","orientation":"landscape","style":"technical","visualThemeId":"vintage_blueprint","visualThemeName":"Vintage Blueprint","title":"CapEx Blueprint","createdAt":"2026-12-14T11:30:00Z"},
            {"id":"iv_3","assetId":"infographic-var-3","orientation":"landscape","style":"technical","visualThemeId":"cyber_galactic","visualThemeName":"Cyber-Galactic","title":"CapEx HUD","driveUrl":"https://drive.google.com/file/d/hud/view","createdAt":"2026-12-14T12:30:00Z"}
          ],
          "createdAt": "2026-12-14T09:00:00Z",
          "updatedAt": "2026-12-14T12:30:00Z"
        }
        """#.utf8)

        let report = try JSONDecoder().decode(WhitePaperReport.self, from: multiJSON)
        #expect(report.googleDocThemeId == "xsf_blueprint")
        #expect(report.googleSlidesThemeId == "eclipse_dark")
        #expect(report.infographicThemeId == "cyber_galactic")
        #expect(report.resolvedInfographicVariants.count == 3)
        #expect(report.resolvedSlidesVariants.count == 2)
        #expect(report.resolvedGoogleDocVariants.count == 2)
        #expect(report.resolvedInfographicVariants[2].visualTheme.id == "cyber_galactic")
        #expect(report.resolvedSlidesVariants[1].narrativeArcName == "Sparkline")
        #expect(report.resolvedGoogleDocVariants[1].visualThemeName == "Architectural White")

        // ActionItem mirrors variant counts & ResearchArtifactSummary surfaces them online & offline
        var item = ActionItem(
            id: "act_multi_240",
            kind: .searchQuery,
            title: report.query,
            status: .completed,
            whitePaperId: report.id,
            whitePaperStatus: .completed
        )
        item.applyArtifactMetadata(from: report, isStandaloneBrief: false)
        #expect(item.infographicVariantCount == 3)
        #expect(item.slidesVariantCount == 2)
        #expect(item.googleDocVariantCount == 2)

        let onlineSummary = ResearchArtifactSummary.resolve(item: item, primaryReport: report)
        #expect(onlineSummary.infographicVariantCount == 3)
        #expect(onlineSummary.slidesVariantCount == 2)
        #expect(onlineSummary.googleDocVariantCount == 2)

        let offlineSummary = ResearchArtifactSummary.resolve(item: item)
        #expect(offlineSummary.infographicVariantCount == 3)
        #expect(offlineSummary.slidesVariantCount == 2)
        #expect(offlineSummary.googleDocVariantCount == 2)

        item.clearResearchArtifacts()
        #expect(item.infographicVariantCount == nil)
        #expect(item.slidesVariantCount == nil)
        #expect(item.googleDocVariantCount == nil)

        // Legacy UserPreferences decoding without new v2.4.0 theme defaults
        let legacyPrefsJSON = Data(#"{"autonomyMode":"consent","reportStyle":"technical","timeZone":"UTC"}"#.utf8)
        let legacyPrefs = try JSONDecoder().decode(UserPreferences.self, from: legacyPrefsJSON)
        #expect(legacyPrefs.defaultInfographicThemeId == nil)
        #expect(legacyPrefs.defaultSlidesThemeId == nil)
        #expect(legacyPrefs.defaultDocThemeId == nil)

        // Round-trip UserPreferences with new default theme IDs
        let themedPrefs = UserPreferences(
            defaultInfographicThemeId: "risograph_print",
            defaultSlidesThemeId: "eclipse_dark",
            defaultDocThemeId: "xsf_blueprint"
        )
        let roundTrippedPrefs = try JSONDecoder().decode(UserPreferences.self, from: JSONEncoder().encode(themedPrefs))
        #expect(roundTrippedPrefs.defaultInfographicThemeId == "risograph_print")
        #expect(roundTrippedPrefs.defaultSlidesThemeId == "eclipse_dark")
        #expect(roundTrippedPrefs.defaultDocThemeId == "xsf_blueprint")
    }

    @Test("v2.4.0 MeekerAPIClient sends visualTheme, createNewVariant, sourceVariantId, ?assetId, and DELETE variant requests")
    func apiClientV240VisualThemesAndVariants() async throws {
        final class V240StubProtocol: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) static var records: [(method: String, pathAndQuery: String, body: String)] = []

            static func reset() {
                lock.lock()
                defer { lock.unlock() }
                records = []
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let method = request.httpMethod ?? "GET"
                let url = request.url ?? URL(string: "https://meeker.example.run.app")!
                let pathAndQuery = url.absoluteString.replacingOccurrences(of: "https://meeker.example.run.app", with: "")
                var bodyStr = ""
                if let body = request.httpBody {
                    bodyStr = String(data: body, encoding: .utf8) ?? ""
                } else if let stream = request.httpBodyStream {
                    stream.open()
                    var data = Data()
                    var buf = [UInt8](repeating: 0, count: 4096)
                    while stream.hasBytesAvailable {
                        let n = stream.read(&buf, maxLength: buf.count)
                        if n > 0 { data.append(buf, count: n) } else { break }
                    }
                    stream.close()
                    bodyStr = String(data: data, encoding: .utf8) ?? ""
                }
                Self.lock.lock()
                Self.records.append((method, pathAndQuery, bodyStr))
                Self.lock.unlock()

                if url.path.hasSuffix("/infographic/image") {
                    let pngStub = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/png"])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: pngStub)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                if url.path.hasSuffix("/google-doc") {
                    let docPayload = Data(#"{"ok":true,"googleDocId":"doc_99","googleDocUrl":"https://docs.google.com/document/d/doc_99/edit","report":{"id":"wp_240","userId":"u1","actionItemId":"a1","query":"Themes","title":"Themes","abstract":"A","markdown":"M","sources":[],"assets":[],"style":"editorial","engine":"vertex-adk","status":"completed","stageLabel":"Complete","progressPercent":100,"wordCount":100,"estimatedReadMinutes":1,"googleDocId":"doc_99","googleDocUrl":"https://docs.google.com/document/d/doc_99/edit","googleDocThemeId":"xsf_blueprint","createdAt":"2026-12-15T00:00:00Z","updatedAt":"2026-12-15T00:00:00Z"}}"#.utf8)
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: docPayload)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                if url.path == "/api/preferences" && method == "PUT" {
                    let prefsPayload = Data(#"{"ok":true,"preferences":{"autonomyMode":"consent","defaultInfographicThemeId":"risograph_print","defaultSlidesThemeId":"eclipse_dark","defaultDocThemeId":"xsf_blueprint","timeZone":"UTC","updatedAt":"2026-12-15T00:00:00Z"}}"#.utf8)
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: prefsPayload)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                let reportPayload = Data(#"{"ok":true,"report":{"id":"wp_240","userId":"u1","actionItemId":"a1","query":"Themes","title":"Themes","abstract":"A","markdown":"M","sources":[],"assets":[],"style":"technical","engine":"vertex-adk","status":"completed","stageLabel":"Complete","progressPercent":100,"wordCount":100,"estimatedReadMinutes":1,"infographicStatus":"queued","infographicThemeId":"vintage_blueprint","googleSlidesStatus":"queued","googleSlidesThemeId":"eclipse_dark","createdAt":"2026-12-15T00:00:00Z","updatedAt":"2026-12-15T00:00:00Z"}}"#.utf8)
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: reportPayload)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        V240StubProtocol.reset()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [V240StubProtocol.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok", googleAccessToken: "ya29.fake-valid-token", sandboxMode: false),
            session: URLSession(configuration: cfg)
        )

        func parseJSON(_ raw: String) throws -> [String: Any] {
            let parsed = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
            return try #require(parsed)
        }

        // 1. startWhitePaperInfographic with visualTheme + createNewVariant
        _ = try await client.startWhitePaperInfographic(
            reportId: "wp_240",
            orientation: .landscape,
            style: .technical,
            visualTheme: "vintage_blueprint",
            createNewVariant: true
        )
        let json1 = try parseJSON(V240StubProtocol.records[0].body)
        #expect(V240StubProtocol.records[0].pathAndQuery == "/api/research/reports/wp_240/infographic")
        #expect(json1["visualTheme"] as? String == "vintage_blueprint")
        #expect(json1["createNewVariant"] as? Bool == true)

        // 2. startStandaloneInfographic with visualTheme
        _ = try await client.startStandaloneInfographic(
            query: "Quantum Computing Roadmap",
            orientation: .portrait,
            visualTheme: "isometric_3d"
        )
        let json2 = try parseJSON(V240StubProtocol.records[1].body)
        #expect(V240StubProtocol.records[1].pathAndQuery == "/api/research/infographic")
        #expect(json2["visualTheme"] as? String == "isometric_3d")

        // 3. refineWhitePaperInfographic with visualTheme + sourceVariantId + createNewVariant
        _ = try await client.refineWhitePaperInfographic(
            reportId: "wp_240",
            instructions: "Make KPIs larger",
            visualTheme: "cyber_galactic",
            sourceVariantId: "iv_1",
            createNewVariant: true
        )
        let json3 = try parseJSON(V240StubProtocol.records[2].body)
        #expect(V240StubProtocol.records[2].pathAndQuery == "/api/research/reports/wp_240/infographic/refine")
        #expect(json3["visualTheme"] as? String == "cyber_galactic")
        #expect(json3["sourceVariantId"] as? String == "iv_1")
        #expect(json3["createNewVariant"] as? Bool == true)

        // 4. fetchInfographicImageData with assetId (percent-encoded) and without assetId
        let imgWithAsset = try await client.fetchInfographicImageData(reportId: "wp_240", assetId: "info var&1=2")
        #expect(imgWithAsset.data.count == 8)
        #expect(V240StubProtocol.records[3].pathAndQuery == "/api/research/reports/wp_240/infographic/image?assetId=info%20var%261%3D2")

        let imgDefault = try await client.fetchWhitePaperInfographicImage(reportId: "wp_240")
        #expect(imgDefault.mimeType == "image/png")
        #expect(V240StubProtocol.records[4].pathAndQuery == "/api/research/reports/wp_240/infographic/image")

        // 5. deleteInfographicVariant sends DELETE with encoded segments
        let afterDelete = try await client.deleteInfographicVariant(reportId: "wp_240", variantId: "iv/1")
        #expect(afterDelete.id == "wp_240")
        #expect(V240StubProtocol.records[5].method == "DELETE")
        #expect(V240StubProtocol.records[5].pathAndQuery == "/api/research/reports/wp_240/infographic/variants/iv%2F1")

        // 6. startWhitePaperGoogleSlides with visualTheme + createNewVariant
        _ = try await client.startWhitePaperGoogleSlides(
            reportId: "wp_240",
            style: .technical,
            deckMode: .keynote,
            visualTheme: "eclipse_dark",
            createNewVariant: true
        )
        let json6 = try parseJSON(V240StubProtocol.records[6].body)
        #expect(V240StubProtocol.records[6].pathAndQuery == "/api/research/reports/wp_240/google-slides")
        #expect(json6["visualTheme"] as? String == "eclipse_dark")
        #expect(json6["createNewVariant"] as? Bool == true)

        // 7. refineWhitePaperGoogleSlides with visualTheme + createNewVariant
        _ = try await client.refineWhitePaperGoogleSlides(
            reportId: "wp_240",
            instructions: "Add closing roadmap slide",
            visualTheme: "vesper_luxe",
            createNewVariant: false
        )
        let json7 = try parseJSON(V240StubProtocol.records[7].body)
        #expect(V240StubProtocol.records[7].pathAndQuery == "/api/research/reports/wp_240/google-slides/refine")
        #expect(json7["visualTheme"] as? String == "vesper_luxe")
        #expect(json7["createNewVariant"] as? Bool == false)

        // 8. exportWhitePaperToGoogleDocs with visualTheme
        let docExport = try await client.exportWhitePaperToGoogleDocs(
            reportId: "wp_240",
            style: .minimalist,
            visualTheme: "xsf_blueprint"
        )
        #expect(docExport.googleDocId == "doc_99")
        let json8 = try parseJSON(V240StubProtocol.records[8].body)
        #expect(V240StubProtocol.records[8].pathAndQuery == "/api/research/reports/wp_240/google-doc")
        #expect(json8["visualTheme"] as? String == "xsf_blueprint")

        // 9. updatePreferences transmits default visual theme IDs
        let updatedPrefs = try await client.updatePreferences(
            UserPreferences(
                defaultInfographicThemeId: "risograph_print",
                defaultSlidesThemeId: "eclipse_dark",
                defaultDocThemeId: "xsf_blueprint"
            )
        )
        #expect(updatedPrefs.defaultInfographicThemeId == "risograph_print")
        #expect(updatedPrefs.defaultSlidesThemeId == "eclipse_dark")
        #expect(updatedPrefs.defaultDocThemeId == "xsf_blueprint")
        let json9 = try parseJSON(V240StubProtocol.records[9].body)
        #expect(json9["defaultInfographicThemeId"] as? String == "risograph_print")
        #expect(json9["defaultSlidesThemeId"] as? String == "eclipse_dark")
        #expect(json9["defaultDocThemeId"] as? String == "xsf_blueprint")
    }

    @Test("v2.5.0 Video Studio enums, RequestedArtifactKind.video, VideoVariant resilient decoding, and briefVideoReportId")
    func v250VideoEnumsVariantDecodingAndReportId() throws {
        // RequestedArtifactKind.video metadata & Codable
        #expect(RequestedArtifactKind.video.rawValue == "video")
        #expect(RequestedArtifactKind.video.displayName == "Video Overview")
        #expect(RequestedArtifactKind.video.shortLabel == "Video")
        #expect(RequestedArtifactKind.video.iconName == "film.stack")
        #expect(RequestedArtifactKind.allCases.contains(.video))
        let decodedKind = try JSONDecoder().decode(RequestedArtifactKind.self, from: Data(#""video""#.utf8))
        #expect(decodedKind == .video)

        // VideoProductionMode
        #expect(VideoProductionMode.allCases == [.explainer, .parallax, .cinematic])
        #expect(VideoProductionMode.explainer.displayName == "Explainer")
        #expect(VideoProductionMode.explainer.shortName == "Explainer")
        #expect(VideoProductionMode.explainer.tagline == "Fast NotebookLM-style slides, charts & artwork")
        #expect(VideoProductionMode.explainer.iconName == "play.rectangle.on.rectangle")
        #expect(VideoProductionMode.parallax.rawValue == "parallax")
        #expect(VideoProductionMode.parallax.displayName == "2.5D Parallax")
        #expect(VideoProductionMode.parallax.shortName == "Parallax")
        #expect(VideoProductionMode.parallax.tagline == "3-plane Vertex Nano Banana 3 depth & native alpha")
        #expect(VideoProductionMode.parallax.iconName == "square.3.layers.3d")
        #expect(VideoProductionMode.cinematic.displayName == "Cinematic (Veo)")
        #expect(VideoProductionMode.cinematic.shortName == "Cinematic")
        #expect(VideoProductionMode.cinematic.tagline == "Vertex AI Veo 3.1 motion clips + crisp data plates")
        #expect(VideoProductionMode.cinematic.iconName == "sparkles.tv")

        // VideoAspectRatio
        #expect(VideoAspectRatio.allCases == [.landscape, .portrait])
        #expect(VideoAspectRatio.landscape.displayName == "Landscape 16:9")
        #expect(VideoAspectRatio.landscape.shortName == "16:9")
        #expect(VideoAspectRatio.landscape.iconName == "rectangle.fill")
        #expect(VideoAspectRatio.portrait.displayName == "Portrait 9:16")
        #expect(VideoAspectRatio.portrait.shortName == "9:16")
        #expect(VideoAspectRatio.portrait.iconName == "rectangle.portrait.fill")

        // VideoNarrationFormat
        #expect(VideoNarrationFormat.allCases == [.twoHost, .narrator])
        #expect(VideoNarrationFormat.twoHost.rawValue == "two_host")
        #expect(VideoNarrationFormat.twoHost.displayName == "2-Host Dialogue")
        #expect(VideoNarrationFormat.twoHost.shortName == "2-Host")
        #expect(VideoNarrationFormat.twoHost.iconName == "person.2.wave.2")
        #expect(VideoNarrationFormat.narrator.rawValue == "narrator")
        #expect(VideoNarrationFormat.narrator.displayName == "Single Narrator")
        #expect(VideoNarrationFormat.narrator.shortName == "Narrator")
        #expect(VideoNarrationFormat.narrator.iconName == "person.wave.2")

        // WhitePaperVideoStatus
        #expect(WhitePaperVideoStatus.allCases.count == 8)
        for status in [
            WhitePaperVideoStatus.queued,
            .researching,
            .scripting,
            .illustrating,
            .narrating,
            .rendering,
        ] {
            #expect(status.isInProgress == true)
        }
        #expect(WhitePaperVideoStatus.completed.isInProgress == false)
        #expect(WhitePaperVideoStatus.failed.isInProgress == false)

        // Full VideoVariant decode + formattedDuration + visualTheme
        let fullVariantJSON = Data(#"""
        {
          "id": "vv_1",
          "assetId": "video-asset-1",
          "thumbnailAssetId": "video-thumb-1",
          "mode": "cinematic",
          "aspectRatio": "portrait",
          "narrationFormat": "two_host",
          "burnCaptions": false,
          "style": "technical",
          "visualThemeId": "eclipse_dark",
          "visualThemeName": "Eclipse Dark",
          "title": "AI Chips 2026 Reel",
          "durationSeconds": 74,
          "byteSize": 8421000,
          "sceneCount": 6,
          "driveUrl": "https://drive.google.com/file/d/vid1/view",
          "createdAt": "2026-12-15T01:00:00Z"
        }
        """#.utf8)
        let fullVariant = try JSONDecoder().decode(VideoVariant.self, from: fullVariantJSON)
        #expect(fullVariant.id == "vv_1")
        #expect(fullVariant.assetId == "video-asset-1")
        #expect(fullVariant.thumbnailAssetId == "video-thumb-1")
        #expect(fullVariant.mode == .cinematic)
        #expect(fullVariant.aspectRatio == .portrait)
        #expect(fullVariant.narrationFormat == .twoHost)
        #expect(fullVariant.burnCaptions == false)
        #expect(fullVariant.style == .technical)
        #expect(fullVariant.visualTheme.id == "eclipse_dark")
        #expect(fullVariant.formattedDuration == "1:14")
        #expect(fullVariant.byteSize == 8421000)
        #expect(fullVariant.sceneCount == 6)
        #expect(fullVariant.driveUrl == "https://drive.google.com/file/d/vid1/view")

        // Resilient decoding with unknown enum strings and omitted fields
        let partialVariantJSON = Data(#"""
        {
          "assetId": "video-future-9",
          "mode": "holographic_v9",
          "aspectRatio": "imax_square",
          "narrationFormat": "panel_of_five",
          "style": "futuristic_unknown",
          "visualThemeId": "vintage_blueprint",
          "durationSeconds": 0
        }
        """#.utf8)
        let partialVariant = try JSONDecoder().decode(VideoVariant.self, from: partialVariantJSON)
        #expect(partialVariant.id == "video-future-9")
        #expect(partialVariant.assetId == "video-future-9")
        #expect(partialVariant.mode == .explainer)
        #expect(partialVariant.aspectRatio == .landscape)
        #expect(partialVariant.narrationFormat == .twoHost)
        #expect(partialVariant.burnCaptions == true)
        #expect(partialVariant.style == .editorial)
        #expect(partialVariant.visualThemeId == "vintage_blueprint")
        #expect(partialVariant.visualThemeName == "Vintage Blueprint")
        #expect(partialVariant.title == "Video Overview")
        #expect(partialVariant.formattedDuration == nil)

        // briefVideoReportId matches cloud wp_vid_<sanitized> capped to 64 chars
        #expect(WhitePaperReport.briefVideoReportId(for: "act_abc-123") == "wp_vid_act_abc-123")
        #expect(WhitePaperReport.briefVideoReportId(for: "act/abc 123!") == "wp_vid_actabc123")
        #expect(WhitePaperReport.briefVideoReportId(for: "///") == "wp_vid_item")
        let longId = WhitePaperReport.briefVideoReportId(for: String(repeating: "x", count: 120))
        #expect(longId.hasPrefix("wp_vid_"))
        #expect(longId.count == 64)
    }

    @Test("v2.5.0 WhitePaperReport legacy & multi-variant video resolution, hasCompletedVideo, and isGeneratingVideo")
    func v250WhitePaperReportVideoResolution() throws {
        // 1. Legacy single-video report without videoVariants synthesizes 1 variant
        let legacyVideoJSON = Data(#"""
        {
          "id": "wp_vid_legacy",
          "userId": "u1",
          "actionItemId": "act_vid_1",
          "query": "Nuclear Fusion Milestones 2026",
          "title": "Fusion Milestones",
          "abstract": "Summary",
          "markdown": "# Fusion\nBody.",
          "sources": [],
          "assets": [],
          "style": "consulting",
          "engine": "video-studio",
          "status": "completed",
          "stageLabel": "Complete",
          "progressPercent": 100,
          "wordCount": 1200,
          "estimatedReadMinutes": 5,
          "videoStatus": "completed",
          "videoProgress": 100,
          "videoStage": "Complete",
          "videoMode": "explainer",
          "videoAspectRatio": "landscape",
          "videoNarrationFormat": "narrator",
          "videoBurnCaptions": true,
          "videoStyle": "technical",
          "videoThemeId": "cyber_galactic",
          "videoAssetId": "video-main-1",
          "videoThumbnailAssetId": "video-thumb-1",
          "videoTitle": "Fusion 2026 Briefing",
          "videoDurationSeconds": 95,
          "videoByteSize": 12400000,
          "videoDriveUrl": "https://drive.google.com/file/d/fusion_vid/view",
          "exportedVideoAt": "2026-12-15T02:00:00Z",
          "createdAt": "2026-12-15T01:00:00Z",
          "updatedAt": "2026-12-15T02:05:00Z"
        }
        """#.utf8)

        let legacy = try JSONDecoder().decode(WhitePaperReport.self, from: legacyVideoJSON)
        #expect(legacy.hasCompletedVideo == true)
        #expect(legacy.isGeneratingVideo == false)
        #expect(legacy.formattedVideoDuration == "1:35")
        #expect(legacy.videoVariants == nil)
        #expect(legacy.resolvedVideoVariants.count == 1)
        let synth = try #require(legacy.resolvedVideoVariants.first)
        #expect(synth.id == "video-main-1")
        #expect(synth.assetId == "video-main-1")
        #expect(synth.thumbnailAssetId == "video-thumb-1")
        #expect(synth.mode == .explainer)
        #expect(synth.aspectRatio == .landscape)
        #expect(synth.narrationFormat == .narrator)
        #expect(synth.burnCaptions == true)
        #expect(synth.visualTheme.id == "cyber_galactic")
        #expect(synth.title == "Fusion 2026 Briefing")
        #expect(synth.formattedDuration == "1:35")
        #expect(synth.driveUrl == "https://drive.google.com/file/d/fusion_vid/view")
        #expect(synth.createdAt == "2026-12-15T02:00:00Z")

        // 2. In-progress video report
        var generating = legacy
        generating.videoStatus = .rendering
        generating.videoProgress = 72
        #expect(generating.isGeneratingVideo == true)
        #expect(generating.hasCompletedVideo == false)
        #expect(generating.resolvedVideoVariants.isEmpty)

        // 3. Completed status with neither videoAssetId nor videoVariants is NOT completed
        var emptyCompleted = legacy
        emptyCompleted.videoAssetId = nil
        emptyCompleted.videoVariants = nil
        #expect(emptyCompleted.hasCompletedVideo == false)
        #expect(emptyCompleted.resolvedVideoVariants.isEmpty)

        // 4. Multi-variant video report returns explicit variants even when top-level videoAssetId is nil
        let v1 = VideoVariant(
            id: "vv_1",
            assetId: "vid_1",
            thumbnailAssetId: "th_1",
            mode: .explainer,
            aspectRatio: .landscape,
            narrationFormat: .twoHost,
            burnCaptions: true,
            style: .consulting,
            visualThemeId: "executive_summary",
            visualThemeName: "Executive Summary",
            title: "Board Explainer",
            durationSeconds: 68,
            sceneCount: 5
        )
        let v2 = VideoVariant(
            id: "vv_2",
            assetId: "vid_2",
            thumbnailAssetId: "th_2",
            mode: .cinematic,
            aspectRatio: .portrait,
            narrationFormat: .narrator,
            burnCaptions: true,
            style: .editorial,
            visualThemeId: "eclipse_dark",
            visualThemeName: "Eclipse Dark",
            title: "Social Reel (Veo)",
            durationSeconds: 45,
            sceneCount: 4
        )
        var multi = emptyCompleted
        multi.videoVariants = [v1, v2]
        #expect(multi.hasCompletedVideo == true)
        #expect(multi.resolvedVideoVariants.count == 2)
        #expect(multi.resolvedVideoVariants[1].mode == .cinematic)
        #expect(multi.resolvedVideoVariants[1].aspectRatio == .portrait)
    }

    @Test("v2.5.0 Active video jobs exclude pending items from widget approvals, mirror metadata, and resolve ResearchArtifactSummary")
    func v250ActiveVideoJobsWidgetFilterAndArtifactSummary() throws {
        let pendingApproval = ActionItem(
            id: "act_wait_video",
            kind: .searchQuery,
            title: "Wait for user approval",
            status: .pending,
            requestedArtifact: .video
        )
        let activeVideoJob = ActionItem(
            id: "act_rendering_video",
            kind: .searchQuery,
            title: "Rendering Climate Tech Video",
            status: .pending,
            videoStatus: .narrating,
            videoProgress: 58,
            videoMode: .cinematic,
            requestedArtifact: .video
        )
        let failedVideoJob = ActionItem(
            id: "act_failed_video",
            kind: .searchQuery,
            title: "Retry Failed Video",
            status: .pending,
            videoStatus: .failed,
            requestedArtifact: .video
        )

        #expect(!pendingApproval.isAnyBackgroundJobActive)
        #expect(activeVideoJob.isAnyBackgroundJobActive)
        #expect(activeVideoJob.isGeneratingVideo)
        #expect(!activeVideoJob.hasCompletedVideo)
        #expect(!failedVideoJob.isAnyBackgroundJobActive)

        let state = SharedStore.PersistedState(actionItems: [pendingApproval, activeVideoJob, failedVideoJob])
        let snapshot = SharedStore.makeWidgetSnapshot(from: state)
        #expect(snapshot.pendingApprovalsCount == 2)
        #expect(snapshot.pendingApprovals.map(\.id).contains("act_rendering_video") == false)
        #expect(snapshot.pendingApprovals.map(\.id).contains("act_wait_video") == true)

        // Apply artifact metadata from standalone brief video report
        let briefVideoReport = WhitePaperReport(
            id: WhitePaperReport.briefVideoReportId(for: activeVideoJob.id),
            actionItemId: activeVideoJob.id,
            query: activeVideoJob.title,
            title: "Climate Tech 2026 Video",
            style: .editorial,
            status: .completed,
            videoStatus: .completed,
            videoProgress: 100,
            videoMode: .cinematic,
            videoAspectRatio: .portrait,
            videoNarrationFormat: .twoHost,
            videoBurnCaptions: true,
            videoThemeId: "eclipse_dark",
            videoAssetId: "vid_asset_2",
            videoDurationSeconds: 82,
            videoDriveUrl: "https://drive.google.com/file/d/climate_vid/view",
            videoVariants: [
                VideoVariant(
                    id: "vv_a",
                    assetId: "vid_asset_1",
                    mode: .explainer,
                    aspectRatio: .landscape,
                    narrationFormat: .twoHost,
                    burnCaptions: true,
                    style: .editorial,
                    visualThemeId: "editorial_magazine",
                    visualThemeName: "Editorial Magazine",
                    title: "Explainer Cut",
                    durationSeconds: 70
                ),
                VideoVariant(
                    id: "vv_b",
                    assetId: "vid_asset_2",
                    mode: .cinematic,
                    aspectRatio: .portrait,
                    narrationFormat: .twoHost,
                    burnCaptions: true,
                    style: .editorial,
                    visualThemeId: "eclipse_dark",
                    visualThemeName: "Eclipse Dark",
                    title: "Veo Reel Cut",
                    durationSeconds: 82
                ),
            ]
        )

        var mirrored = activeVideoJob
        mirrored.applyArtifactMetadata(from: briefVideoReport, isStandaloneBrief: true)
        #expect(mirrored.hasCompletedVideo == true)
        #expect(mirrored.isGeneratingVideo == false)
        #expect(mirrored.isAnyBackgroundJobActive == false)
        #expect(mirrored.videoProgress == 100)
        #expect(mirrored.videoMode == .cinematic)
        #expect(mirrored.videoDurationSeconds == 82)
        #expect(mirrored.videoDriveUrl == "https://drive.google.com/file/d/climate_vid/view")
        #expect(mirrored.videoVariantCount == 2)
        #expect(mirrored.hasAnyRenderedArtifacts == true)

        // ResearchArtifactSummary resolution (online with briefVideoReport + offline from ActionItem)
        let onlineSummary = ResearchArtifactSummary.resolve(item: mirrored, briefVideoReport: briefVideoReport)
        #expect(onlineSummary.hasVideo == true)
        #expect(onlineSummary.hasCompletedVideo == true)
        #expect(onlineSummary.isVideoInProgress == false)
        #expect(onlineSummary.videoProgress == 100)
        #expect(onlineSummary.videoMode == .cinematic)
        #expect(onlineSummary.videoDurationSeconds == 82)
        #expect(onlineSummary.formattedVideoDuration == "1:22")
        #expect(onlineSummary.videoDriveUrl == "https://drive.google.com/file/d/climate_vid/view")
        #expect(onlineSummary.videoReportId == briefVideoReport.id)
        #expect(onlineSummary.videoVariantCount == 2)
        #expect(onlineSummary.hasAnyArtifacts == true)
        #expect(onlineSummary.artifactBadgeCount == 1)
        #expect(onlineSummary.matchesSearchQuery("video") == true)
        #expect(onlineSummary.matchesSearchQuery("cinematic mp4") == true)
        #expect(onlineSummary.matchesSearchQuery("slides") == false)

        let offlineSummary = ResearchArtifactSummary.resolve(item: mirrored)
        #expect(offlineSummary.hasVideo == true)
        #expect(offlineSummary.videoVariantCount == 2)
        #expect(offlineSummary.videoMode == .cinematic)

        let inProgressSummary = ResearchArtifactSummary.resolve(item: activeVideoJob)
        #expect(inProgressSummary.hasVideo == false)
        #expect(inProgressSummary.isVideoInProgress == true)
        #expect(inProgressSummary.videoProgress == 58)
        #expect(inProgressSummary.artifactBadgeCount == 1)
        #expect(inProgressSummary.matchesSearchQuery("video") == true)

        mirrored.clearResearchArtifacts()
        #expect(mirrored.videoStatus == nil)
        #expect(mirrored.videoProgress == nil)
        #expect(mirrored.videoMode == nil)
        #expect(mirrored.videoDurationSeconds == nil)
        #expect(mirrored.videoDriveUrl == nil)
        #expect(mirrored.videoVariantCount == nil)
    }

    @Test("v2.5.0 UserPreferences backward-compatible decoding with and without video defaults")
    func v250UserPreferencesVideoDefaults() throws {
        // Legacy payload missing v2.5.0 video keys decodes cleanly
        let legacyJSON = Data(#"{"autonomyMode":"auto","reportStyle":"editorial","timeZone":"America/New_York"}"#.utf8)
        let legacy = try JSONDecoder().decode(UserPreferences.self, from: legacyJSON)
        #expect(legacy.defaultVideoThemeId == nil)
        #expect(legacy.defaultVideoMode == nil)
        #expect(legacy.defaultVideoAspectRatio == nil)
        #expect(legacy.defaultVideoBurnCaptions == nil)

        // Unknown enum values degrade safely to nil instead of throwing
        let futureJSON = Data(#"{"autonomyMode":"consent","defaultVideoMode":"vr_360","defaultVideoAspectRatio":"ultrawide","defaultVideoBurnCaptions":false,"timeZone":"UTC"}"#.utf8)
        let future = try JSONDecoder().decode(UserPreferences.self, from: futureJSON)
        #expect(future.defaultVideoMode == nil)
        #expect(future.defaultVideoAspectRatio == nil)
        #expect(future.defaultVideoBurnCaptions == false)

        // Full v2.5.0 video preferences round-trip cleanly
        let videoPrefs = UserPreferences(
            defaultVideoThemeId: "eclipse_dark",
            defaultVideoMode: .cinematic,
            defaultVideoAspectRatio: .portrait,
            defaultVideoBurnCaptions: false
        )
        let encoded = try JSONEncoder().encode(videoPrefs)
        let decoded = try JSONDecoder().decode(UserPreferences.self, from: encoded)
        #expect(decoded.defaultVideoThemeId == "eclipse_dark")
        #expect(decoded.defaultVideoMode == .cinematic)
        #expect(decoded.defaultVideoAspectRatio == .portrait)
        #expect(decoded.defaultVideoBurnCaptions == false)
    }

    @Test("v2.5.0 MeekerAPIClient supports all 5 Video Studio routes with payloads, query encoding, 180s media timeout, and variant deletion")
    func apiClientV250VideoStudioRoutes() async throws {
        final class V250StubProtocol: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) static var records: [(method: String, pathAndQuery: String, body: String, timeout: TimeInterval)] = []

            static func reset() {
                lock.lock()
                defer { lock.unlock() }
                records = []
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let method = request.httpMethod ?? "GET"
                let url = request.url ?? URL(string: "https://meeker.example.run.app")!
                let pathAndQuery = url.absoluteString.replacingOccurrences(of: "https://meeker.example.run.app", with: "")
                let timeout = request.timeoutInterval
                var bodyStr = ""
                if let body = request.httpBody {
                    bodyStr = String(data: body, encoding: .utf8) ?? ""
                } else if let stream = request.httpBodyStream {
                    stream.open()
                    var data = Data()
                    var buf = [UInt8](repeating: 0, count: 4096)
                    while stream.hasBytesAvailable {
                        let n = stream.read(&buf, maxLength: buf.count)
                        if n > 0 { data.append(buf, count: n) } else { break }
                    }
                    stream.close()
                    bodyStr = String(data: data, encoding: .utf8) ?? ""
                }
                Self.lock.lock()
                Self.records.append((method, pathAndQuery, bodyStr, timeout))
                Self.lock.unlock()

                if url.path.hasSuffix("/video/thumbnail") {
                    let pngStub = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/png"])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: pngStub)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                if url.path.hasSuffix("/video/media") {
                    let mp4Stub = Data([0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x6D, 0x70, 0x34, 0x32])
                    let headers: [String: String] = url.query != nil
                        ? ["Content-Type": "video/mp4", "Content-Disposition": #"attachment; filename="quantum-overview.mp4""#]
                        : ["Content-Type": "video/mp4"]
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: mp4Stub)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                if url.path == "/api/research/video" {
                    let standalonePayload = Data(#"{"ok":true,"item":{"id":"act_vid_standalone","userId":"u1","sessionId":"s1","kind":"searchQuery","title":"Quantum Networking 2026","notes":"Video Overview","status":"pending","requestedArtifact":"video","videoStatus":"queued","videoProgress":5,"videoMode":"cinematic","uncertain":false,"explicitCommand":true,"createdAt":"2026-12-15T03:00:00Z","updatedAt":"2026-12-15T03:00:00Z"},"report":{"id":"wp_vid_act_vid_standalone","userId":"u1","actionItemId":"act_vid_standalone","query":"Quantum Networking 2026","title":"Quantum Networking 2026","abstract":"","markdown":"","sources":[],"assets":[],"style":"technical","engine":"video-studio","status":"completed","stageLabel":"Complete","progressPercent":100,"wordCount":0,"estimatedReadMinutes":1,"videoStatus":"queued","videoProgress":5,"videoMode":"cinematic","videoAspectRatio":"portrait","videoNarrationFormat":"two_host","videoBurnCaptions":true,"createdAt":"2026-12-15T03:00:00Z","updatedAt":"2026-12-15T03:00:00Z"}}"#.utf8)
                    let resp = HTTPURLResponse(url: url, statusCode: 202, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: standalonePayload)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                let reportPayload = Data(##"{"ok":true,"report":{"id":"wp_250","userId":"u1","actionItemId":"act_250","query":"AI Energy Grid","title":"AI Energy Grid","abstract":"Abstract","markdown":"# Grid\nDetails.","sources":[],"assets":[],"style":"consulting","engine":"vertex-adk","status":"completed","stageLabel":"Complete","progressPercent":100,"wordCount":500,"estimatedReadMinutes":2,"videoStatus":"queued","videoProgress":10,"videoMode":"explainer","videoAspectRatio":"landscape","videoNarrationFormat":"narrator","videoBurnCaptions":false,"videoThemeId":"eclipse_dark","createdAt":"2026-12-15T03:00:00Z","updatedAt":"2026-12-15T03:00:00Z"}}"##.utf8)
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: reportPayload)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        V250StubProtocol.reset()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [V250StubProtocol.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok", googleAccessToken: "ya29.fake-valid-token", sandboxMode: false),
            session: URLSession(configuration: cfg)
        )

        func parseJSON(_ raw: String) throws -> [String: Any] {
            let parsed = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
            return try #require(parsed)
        }

        // 1. startWhitePaperVideo
        let fallbackSeed = WhitePaperReport(
            id: "wp_250",
            actionItemId: "act_250",
            query: "AI Energy Grid",
            title: "AI Energy Grid",
            abstract: "Abstract",
            markdown: "# Grid\nSubstantive body.",
            style: .consulting,
            status: .completed
        )
        let started = try await client.startWhitePaperVideo(
            reportId: "wp_250",
            mode: .explainer,
            aspectRatio: .landscape,
            narrationFormat: .narrator,
            burnCaptions: false,
            style: .consulting,
            visualTheme: "eclipse_dark",
            createNewVariant: true,
            instructions: "Emphasize grid bottlenecks",
            force: true,
            fallbackReport: fallbackSeed
        )
        #expect(started.id == "wp_250")
        #expect(started.videoStatus == .queued)
        #expect(V250StubProtocol.records[0].method == "POST")
        #expect(V250StubProtocol.records[0].pathAndQuery == "/api/research/reports/wp_250/video")
        let json1 = try parseJSON(V250StubProtocol.records[0].body)
        #expect(json1["mode"] as? String == "explainer")
        #expect(json1["aspectRatio"] as? String == "landscape")
        #expect(json1["narrationFormat"] as? String == "narrator")
        #expect(json1["burnCaptions"] as? Bool == false)
        #expect(json1["style"] as? String == "consulting")
        #expect(json1["visualTheme"] as? String == "eclipse_dark")
        #expect(json1["createNewVariant"] as? Bool == true)
        #expect(json1["instructions"] as? String == "Emphasize grid bottlenecks")
        #expect(json1["force"] as? Bool == true)
        #expect(json1["accessToken"] as? String == "ya29.fake-valid-token")
        let fb1 = try #require(json1["fallbackReport"] as? [String: Any])
        #expect(fb1["actionItemId"] as? String == "act_250")

        // 2. startStandaloneVideo
        let standalone = try await client.startStandaloneVideo(
            query: "Quantum Networking 2026",
            mode: .cinematic,
            aspectRatio: .portrait,
            narrationFormat: .twoHost,
            burnCaptions: true,
            style: .technical,
            visualTheme: "cyber_galactic",
            actionItemId: "act_vid_standalone",
            instructions: "Keep under 60 seconds"
        )
        #expect(standalone.item.id == "act_vid_standalone")
        #expect(standalone.item.requestedArtifact == .video)
        #expect(standalone.report.id == "wp_vid_act_vid_standalone")
        #expect(V250StubProtocol.records[1].method == "POST")
        #expect(V250StubProtocol.records[1].pathAndQuery == "/api/research/video")
        let json2 = try parseJSON(V250StubProtocol.records[1].body)
        #expect(json2["query"] as? String == "Quantum Networking 2026")
        #expect(json2["mode"] as? String == "cinematic")
        #expect(json2["aspectRatio"] as? String == "portrait")
        #expect(json2["narrationFormat"] as? String == "two_host")
        #expect(json2["burnCaptions"] as? Bool == true)
        #expect(json2["style"] as? String == "technical")
        #expect(json2["visualTheme"] as? String == "cyber_galactic")
        #expect(json2["actionItemId"] as? String == "act_vid_standalone")
        #expect(json2["instructions"] as? String == "Keep under 60 seconds")

        // 3. fetchWhitePaperVideoThumbnail (with & without assetId)
        let thumbWithAsset = try await client.fetchWhitePaperVideoThumbnail(reportId: "wp_250", assetId: "thumb 1&2=3")
        #expect(thumbWithAsset.count == 8)
        #expect(V250StubProtocol.records[2].method == "GET")
        #expect(V250StubProtocol.records[2].pathAndQuery == "/api/research/reports/wp_250/video/thumbnail?assetId=thumb%201%262%3D3")

        let thumbDefault = try await client.fetchWhitePaperVideoThumbnail(reportId: "wp_250")
        #expect(thumbDefault.count == 8)
        #expect(V250StubProtocol.records[3].pathAndQuery == "/api/research/reports/wp_250/video/thumbnail")

        // 4. downloadWhitePaperVideo (with & without assetId, 180s timeout, Content-Disposition parsing)
        let mediaWithAsset = try await client.downloadWhitePaperVideo(reportId: "wp_250", assetId: "vid/var 1")
        #expect(mediaWithAsset.data.count == 12)
        #expect(mediaWithAsset.fileName == "quantum-overview.mp4")
        #expect(V250StubProtocol.records[4].method == "GET")
        #expect(V250StubProtocol.records[4].pathAndQuery == "/api/research/reports/wp_250/video/media?assetId=vid%2Fvar%201")
        #expect(V250StubProtocol.records[4].timeout >= 180)

        let mediaDefault = try await client.downloadWhitePaperVideo(reportId: "wp_250")
        #expect(mediaDefault.data.count == 12)
        #expect(mediaDefault.fileName == "meeker-video-overview.mp4")
        #expect(V250StubProtocol.records[5].pathAndQuery == "/api/research/reports/wp_250/video/media")

        // 5. deleteVideoVariant
        let afterDelete = try await client.deleteVideoVariant(reportId: "wp_250", variantId: "vv/2")
        #expect(afterDelete.id == "wp_250")
        #expect(V250StubProtocol.records[6].method == "DELETE")
        #expect(V250StubProtocol.records[6].pathAndQuery == "/api/research/reports/wp_250/video/variants/vv%2F2")
    }

    @Test("v2.5.1 MeekerAPIClient.fetchActionsConditional captures ETag on 200, sends If-None-Match, and short-circuits 304 Not Modified without JSON decode")
    func apiClientV251ConditionalActionsETag() async throws {
        final class ActionsETagStubProtocol: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) static var records: [(method: String, pathAndQuery: String, ifNoneMatch: String?)] = []
            nonisolated(unsafe) static var omitETagOn304 = false

            static func reset() {
                lock.lock()
                defer { lock.unlock() }
                records = []
                omitETagOn304 = false
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let method = request.httpMethod ?? "GET"
                let url = request.url ?? URL(string: "https://meeker.example.run.app/api/actions")!
                let pathAndQuery = url.absoluteString.replacingOccurrences(of: "https://meeker.example.run.app", with: "")
                let inm = request.value(forHTTPHeaderField: "If-None-Match")

                Self.lock.lock()
                Self.records.append((method, pathAndQuery, inm))
                let drop304Header = Self.omitETagOn304
                Self.lock.unlock()

                let currentETag = #"W/"actions-v251-abc123""#
                if inm == currentETag {
                    let headers: [String: String] = drop304Header ? [:] : ["ETag": currentETag]
                    let resp = HTTPURLResponse(url: url, statusCode: 304, httpVersion: nil, headerFields: headers)!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    // Intentionally empty body — client must NEVER try to JSON-decode a 304 response.
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                let payload = Data(#"{"actionItems":[{"id":"act_etag_1","userId":"u1","sessionId":"s1","kind":"task","title":"Review v2.5.1 telemetry","notes":"","status":"pending","uncertain":false,"explicitCommand":true,"createdAt":"2026-12-15T04:00:00Z","updatedAt":"2026-12-15T04:00:00Z"}]}"#.utf8)
                let resp = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: nil,
                    headerFields: [
                        "Content-Type": "application/json",
                        "ETag": currentETag,
                    ]
                )!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: payload)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        ActionsETagStubProtocol.reset()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ActionsETagStubProtocol.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok", sandboxMode: false),
            session: URLSession(configuration: cfg)
        )

        // 1. Initial unconditional fetch -> HTTP 200 with ETag captured
        let first = try await client.fetchActionsConditional()
        #expect(first.notModified == false)
        #expect(first.etag == #"W/"actions-v251-abc123""#)
        #expect(first.items?.count == 1)
        #expect(first.items?.first?.id == "act_etag_1")
        #expect(ActionsETagStubProtocol.records[0].method == "GET")
        #expect(ActionsETagStubProtocol.records[0].pathAndQuery == "/api/actions")
        #expect(ActionsETagStubProtocol.records[0].ifNoneMatch == nil)

        // 2. Conditional fetch with captured ETag -> sends If-None-Match and receives HTTP 304
        let second = try await client.fetchActionsConditional(ifNoneMatch: first.etag)
        #expect(second.notModified == true)
        #expect(second.items == nil)
        #expect(second.etag == #"W/"actions-v251-abc123""#)
        #expect(ActionsETagStubProtocol.records[1].ifNoneMatch == #"W/"actions-v251-abc123""#)

        // 3. Conditional 304 without echoed ETag header preserves caller's ifNoneMatch tag
        ActionsETagStubProtocol.omitETagOn304 = true
        let third = try await client.fetchActionsConditional(status: .pending, kind: .task, ifNoneMatch: first.etag)
        #expect(third.notModified == true)
        #expect(third.items == nil)
        #expect(third.etag == first.etag)
        #expect(ActionsETagStubProtocol.records[2].pathAndQuery == "/api/actions?status=pending&kind=task")
        #expect(ActionsETagStubProtocol.records[2].ifNoneMatch == first.etag)

        // 4. Backward-compatible fetchActions() still returns decoded items cleanly
        let legacy = try await client.fetchActions()
        #expect(legacy.count == 1)
        #expect(legacy.first?.id == "act_etag_1")
    }

    @Test("v2.6.0 UserSourceKind, UserSourceAttachment, VideoChapter, VideoVariant, WhitePaperReport & ReportShareLinkInfo models decode resiliently")
    func v260ByosAndVideoChapterModels() throws {
        // UserSourceKind display metadata (all 9 classroom & research source kinds)
        #expect(UserSourceKind.allCases.count == 9)
        #expect(UserSourceKind.pptx.shortLabel == "PPTX")
        #expect(UserSourceKind.docx.shortLabel == "DOCX")
        #expect(UserSourceKind.audio.shortLabel == "Audio")
        #expect(UserSourceKind.url.displayName == "Web Article")
        #expect(UserSourceKind.url.shortLabel == "Web")
        #expect(UserSourceKind.url.iconName == "globe")
        #expect(UserSourceKind.youtube.displayName == "YouTube Video")
        #expect(UserSourceKind.youtube.shortLabel == "YouTube")
        #expect(UserSourceKind.youtube.iconName == "play.rectangle.fill")
        #expect(UserSourceKind.pdf.displayName == "PDF Document")
        #expect(UserSourceKind.pdf.shortLabel == "PDF")
        #expect(UserSourceKind.pdf.iconName == "doc.richtext.fill")
        #expect(UserSourceKind.image.displayName == "Document Photo")
        #expect(UserSourceKind.image.shortLabel == "Image")
        #expect(UserSourceKind.image.iconName == "photo.fill")
        #expect(UserSourceKind.text.displayName == "Pasted Text")
        #expect(UserSourceKind.text.shortLabel == "Text")
        #expect(UserSourceKind.text.iconName == "doc.text.fill")
        #expect(UserSourceKind.markdown.displayName == "Markdown")
        #expect(UserSourceKind.markdown.shortLabel == "Markdown")
        #expect(UserSourceKind.markdown.iconName == "text.alignleft")

        // UserSourceAttachment full round-trip + resilient fallback for unknown kind / missing fields
        let fullSourceJSON = Data(#"{"id":"src_pdf_1","kind":"pdf","title":"Q4 Grid Report","fileName":"q4-grid.pdf","mimeType":"application/pdf","summary":"Interconnection queues grew 28%.","keyPoints":["28% YoY queue growth","Battery storage leads"],"extractedExcerpt":"Excerpt body","wordCount":4200,"byteSize":512000,"addedAt":"2026-12-15T07:00:00Z"}"#.utf8)
        let decodedSource = try JSONDecoder().decode(UserSourceAttachment.self, from: fullSourceJSON)
        #expect(decodedSource.id == "src_pdf_1")
        #expect(decodedSource.kind == .pdf)
        #expect(decodedSource.title == "Q4 Grid Report")
        #expect(decodedSource.fileName == "q4-grid.pdf")
        #expect(decodedSource.mimeType == "application/pdf")
        #expect(decodedSource.keyPoints == ["28% YoY queue growth", "Battery storage leads"])
        #expect(decodedSource.wordCount == 4200)
        #expect(decodedSource.byteSize == 512000)

        let unknownKindJSON = Data(#"{"id":"src_future","kind":"podcast_audio_v9","title":"Voice Memo"}"#.utf8)
        let resilientSource = try JSONDecoder().decode(UserSourceAttachment.self, from: unknownKindJSON)
        #expect(resilientSource.id == "src_future")
        #expect(resilientSource.kind == .text)
        #expect(resilientSource.title == "Voice Memo")
        #expect(resilientSource.url == nil)
        #expect(resilientSource.fileName == nil)
        #expect(resilientSource.keyPoints == nil)
        #expect(resilientSource.summary == "")
        #expect(resilientSource.extractedExcerpt == "")
        #expect(resilientSource.wordCount == 0)
        #expect(resilientSource.byteSize == nil)

        // VideoChapter resilient decoding & formattedStart
        let chaptersJSON = Data(#"[{"index":0,"title":"Cold Open","kicker":"HOOK","startSeconds":0.0,"endSeconds":16.4},{"index":1,"title":"Grid Bottlenecks","startSeconds":16.4,"endSeconds":74.0},{"index":2,"title":"Capital Shift","kicker":"DATA","startSeconds":74.0,"endSeconds":125.8}]"#.utf8)
        let chapters = try JSONDecoder().decode([VideoChapter].self, from: chaptersJSON)
        #expect(chapters.count == 3)
        #expect(chapters[0].id == 0)
        #expect(chapters[0].formattedStart == "0:00")
        #expect(chapters[0].kicker == "HOOK")
        #expect(chapters[1].id == 1)
        #expect(chapters[1].formattedStart == "0:16")
        #expect(chapters[1].kicker == nil)
        #expect(chapters[2].formattedStart == "1:14")

        let sparseChapter = try JSONDecoder().decode(VideoChapter.self, from: Data(#"{"index":3,"startSeconds":-4.5}"#.utf8))
        #expect(sparseChapter.id == 3)
        #expect(sparseChapter.title == "Chapter 4")
        #expect(sparseChapter.startSeconds == 0)
        #expect(sparseChapter.endSeconds == 0)
        #expect(sparseChapter.formattedStart == "0:00")

        // VideoVariant decodes vttAssetId & chapters, and stays backward-compatible without them
        let variantWithChaptersJSON = Data(#"{"id":"vv_ch","assetId":"vid_1","thumbnailAssetId":"thumb_1","vttAssetId":"vtt_1","mode":"explainer","aspectRatio":"landscape","narrationFormat":"two_host","burnCaptions":true,"style":"editorial","visualThemeId":"editorial_magazine","visualThemeName":"Editorial Magazine","title":"Grid Shift","durationSeconds":90,"chapters":[{"index":0,"title":"Intro","startSeconds":0,"endSeconds":20}]}"#.utf8)
        let decodedVariant = try JSONDecoder().decode(VideoVariant.self, from: variantWithChaptersJSON)
        #expect(decodedVariant.vttAssetId == "vtt_1")
        #expect(decodedVariant.chapters?.count == 1)
        #expect(decodedVariant.chapters?.first?.title == "Intro")

        let legacyVariantJSON = Data(#"{"id":"vv_old","assetId":"vid_old","visualThemeId":"eclipse_dark","visualThemeName":"Eclipse Dark","title":"Legacy"}"#.utf8)
        let legacyVariant = try JSONDecoder().decode(VideoVariant.self, from: legacyVariantJSON)
        #expect(legacyVariant.vttAssetId == nil)
        #expect(legacyVariant.chapters == nil)

        // WhitePaperReport.resolvedVideoVariants carries videoVttAssetId & videoChapters into synthesized legacy variant
        let legacyReport = WhitePaperReport(
            id: "wp_legacy_v260",
            actionItemId: "act_legacy_v260",
            query: "Grid Modernization",
            title: "Grid Modernization",
            userSources: [decodedSource],
            status: .completed,
            videoStatus: .completed,
            videoProgress: 100,
            videoAssetId: "vid_legacy_1",
            videoThumbnailAssetId: "thumb_legacy_1",
            videoVttAssetId: "vtt_legacy_1",
            videoDurationSeconds: 126,
            videoChapters: chapters
        )
        #expect(legacyReport.resolvedVideoVariants.count == 1)
        #expect(legacyReport.resolvedVideoVariants[0].vttAssetId == "vtt_legacy_1")
        #expect(legacyReport.resolvedVideoVariants[0].chapters == chapters)
        #expect(legacyReport.userSources?.count == 1)

        // ReportShareLinkInfo optional includeVideo (present & omitted)
        let shareWithVideo = try JSONDecoder().decode(
            ReportShareLinkInfo.self,
            from: Data(#"{"token":"tok_1","reportId":"wp_1","createdAt":"2026-12-15T07:00:00Z","expiresAt":"2026-12-29T07:00:00Z","revoked":false,"viewCount":3,"includeSlidesLink":true,"includeAudio":true,"includeVideo":true,"shareUrl":"https://meeker.example.run.app/r/tok_1"}"#.utf8)
        )
        #expect(shareWithVideo.includeVideo == true)

        let shareLegacy = try JSONDecoder().decode(
            ReportShareLinkInfo.self,
            from: Data(#"{"token":"tok_2","reportId":"wp_1","createdAt":"2026-12-15T07:00:00Z","expiresAt":"2026-12-29T07:00:00Z","revoked":false,"viewCount":0,"includeSlidesLink":true,"includeAudio":false}"#.utf8)
        )
        #expect(shareLegacy.includeVideo == nil)
    }

    @Test("v2.6.0 ActionItem mirrors userSourceCount, clears on dismiss, and ActionSyncMerger preserves & filters imported sources")
    func v260UserSourceCountMirroringSyncAndFilter() {
        let src1 = UserSourceAttachment(id: "src_1", kind: .pdf, title: "Annual Filing")
        let src2 = UserSourceAttachment(id: "src_2", kind: .youtube, title: "CEO Keynote")
        let reportWithSources = WhitePaperReport(
            id: "wp_byos_1",
            actionItemId: "act_byos_1",
            query: "Annual Filing Analysis",
            title: "Annual Filing Analysis",
            userSources: [src1, src2],
            status: .completed
        )

        var item = ActionItem(
            id: "act_byos_1",
            kind: .searchQuery,
            title: "Annual Filing Analysis",
            status: .completed,
            updatedAt: "2026-12-15T07:00:00Z"
        )
        item.applyArtifactMetadata(from: reportWithSources, isStandaloneBrief: true)
        #expect(item.userSourceCount == 2)

        // Applying an artifact-only brief report without userSources does not clobber existing count
        let briefWithoutSources = WhitePaperReport(
            id: "wp_vid_act_byos_1",
            actionItemId: "act_byos_1",
            query: "Annual Filing Analysis",
            title: "Annual Filing Analysis",
            status: .completed,
            videoStatus: .completed,
            videoAssetId: "vid_1"
        )
        item.applyArtifactMetadata(from: briefWithoutSources, isStandaloneBrief: true)
        #expect(item.userSourceCount == 2)
        #expect(item.hasCompletedVideo == true)

        // ActionSyncMerger preserves userSourceCount when remote copy is newer and omits it
        let remoteNewerWithoutCount = ActionItem(
            id: "act_byos_1",
            kind: .searchQuery,
            title: "Annual Filing Analysis (Updated)",
            status: .completed,
            userSourceCount: nil,
            updatedAt: "2026-12-15T07:10:00Z"
        )
        let merged = ActionSyncMerger.mergeActions(local: [item], remote: [remoteNewerWithoutCount])
        #expect(merged.count == 1)
        #expect(merged[0].title == "Annual Filing Analysis (Updated)")
        #expect(merged[0].userSourceCount == 2)

        // ActionSyncMerger.filterActions matches BYOS search keywords only for items with userSourceCount > 0
        let plainItem = ActionItem(
            id: "act_plain_1",
            kind: .searchQuery,
            title: "Regular Research Topic",
            status: .completed,
            userSourceCount: nil,
            updatedAt: "2026-12-15T07:05:00Z"
        )
        let pool = [merged[0], plainItem]
        for keyword in ["source", "pdf", "url", "youtube", "imported"] {
            let hits = ActionSyncMerger.filterActions(pool, query: keyword)
            #expect(hits.map(\.id) == ["act_byos_1"])
        }

        // clearResearchArtifacts resets userSourceCount to nil
        item.clearResearchArtifacts()
        #expect(item.userSourceCount == nil)
    }

    @Test("v2.6.0 MeekerAPIClient supports BYOS ingest/attach/delete, Video Studio refine, and share link includeVideo")
    func apiClientV260ByosAndVideoRefineRoutes() async throws {
        final class V260StubProtocol: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) static var records: [(method: String, pathAndQuery: String, body: String, timeout: TimeInterval)] = []

            static func reset() {
                lock.lock()
                defer { lock.unlock() }
                records = []
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let method = request.httpMethod ?? "GET"
                let url = request.url ?? URL(string: "https://meeker.example.run.app")!
                let pathAndQuery = url.absoluteString.replacingOccurrences(of: "https://meeker.example.run.app", with: "")
                let timeout = request.timeoutInterval
                var bodyStr = ""
                if let body = request.httpBody {
                    bodyStr = String(data: body, encoding: .utf8) ?? ""
                } else if let stream = request.httpBodyStream {
                    stream.open()
                    var data = Data()
                    var buf = [UInt8](repeating: 0, count: 4096)
                    while stream.hasBytesAvailable {
                        let n = stream.read(&buf, maxLength: buf.count)
                        if n > 0 { data.append(buf, count: n) } else { break }
                    }
                    stream.close()
                    bodyStr = String(data: data, encoding: .utf8) ?? ""
                }
                Self.lock.lock()
                Self.records.append((method, pathAndQuery, bodyStr, timeout))
                Self.lock.unlock()

                let sourceJSON = #"{"id":"src_260","kind":"youtube","title":"Solid-State Batteries Deep Dive","url":"https://youtu.be/abc123","summary":"Key takeaways on sulfide electrolytes.","keyPoints":["Sulfide conductivity","Dry-electrode scaling"],"extractedExcerpt":"Transcript excerpt","wordCount":1850,"addedAt":"2026-12-15T07:00:00Z"}"#
                let reportJSON = ##"{"id":"wp/260","userId":"u1","actionItemId":"act_260","query":"Solid-State Batteries","title":"Solid-State Batteries","abstract":"Summary","markdown":"# Batteries\nBody","sources":[],"userSources":["## + sourceJSON + ##"],"assets":[],"style":"technical","engine":"byos-ingest","status":"completed","stageLabel":"Complete","progressPercent":100,"wordCount":600,"estimatedReadMinutes":3,"videoStatus":"queued","videoProgress":8,"videoVttAssetId":"vtt_260","videoChapters":[{"index":0,"title":"Intro","startSeconds":0,"endSeconds":16.4},{"index":1,"title":"Scaling","startSeconds":16.4,"endSeconds":74.0}],"createdAt":"2026-12-15T07:00:00Z","updatedAt":"2026-12-15T07:00:00Z"}"##

                let payload: Data
                if url.path == "/api/sources/ingest" {
                    let itemJSON = #"{"id":"act_260","userId":"u1","sessionId":"s1","kind":"searchQuery","title":"Solid-State Batteries","notes":"Imported source","status":"completed","whitePaperId":"wp/260","whitePaperStatus":"completed","userSourceCount":1,"uncertain":false,"explicitCommand":true,"createdAt":"2026-12-15T07:00:00Z","updatedAt":"2026-12-15T07:00:00Z"}"#
                    payload = Data("{\"ok\":true,\"item\":\(itemJSON),\"report\":\(reportJSON),\"source\":\(sourceJSON)}".utf8)
                } else if url.path.hasSuffix("/sources") && method == "POST" {
                    payload = Data("{\"ok\":true,\"report\":\(reportJSON),\"source\":\(sourceJSON)}".utf8)
                } else if url.path.hasSuffix("/share") && method == "POST" {
                    payload = Data(#"{"ok":true,"shareLink":{"token":"tok_vid_260","reportId":"wp/260","createdAt":"2026-12-15T07:00:00Z","expiresAt":"2026-12-29T07:00:00Z","revoked":false,"viewCount":0,"includeSlidesLink":true,"includeAudio":true,"includeVideo":true,"shareUrl":"https://meeker.example.run.app/r/tok_vid_260"}}"#.utf8)
                } else {
                    payload = Data("{\"ok\":true,\"report\":\(reportJSON)}".utf8)
                }

                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: payload)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        V260StubProtocol.reset()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [V260StubProtocol.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok", googleAccessToken: "ya29.fake-valid-token", sandboxMode: false),
            session: URLSession(configuration: cfg)
        )

        func parseJSON(_ raw: String) throws -> [String: Any] {
            let parsed = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
            return try #require(parsed)
        }

        // 1. ingestSource
        let ingested = try await client.ingestSource(
            kind: .youtube,
            url: "https://youtu.be/abc123",
            fileName: nil,
            mimeType: nil,
            dataBase64: nil,
            text: "Optional context",
            title: "Solid-State Batteries Deep Dive",
            instructions: "Focus on manufacturing yield"
        )
        #expect(ingested.ok == true)
        #expect(ingested.item.id == "act_260")
        #expect(ingested.item.userSourceCount == 1)
        #expect(ingested.report.userSources?.count == 1)
        #expect(ingested.source.kind == .youtube)
        #expect(V260StubProtocol.records[0].method == "POST")
        #expect(V260StubProtocol.records[0].pathAndQuery == "/api/sources/ingest")
        #expect(V260StubProtocol.records[0].timeout >= 120)
        let j1 = try parseJSON(V260StubProtocol.records[0].body)
        #expect(j1["kind"] as? String == "youtube")
        #expect(j1["url"] as? String == "https://youtu.be/abc123")
        #expect(j1["text"] as? String == "Optional context")
        #expect(j1["title"] as? String == "Solid-State Batteries Deep Dive")
        #expect(j1["instructions"] as? String == "Focus on manufacturing yield")

        // 2. attachSourceToReport
        let attached = try await client.attachSourceToReport(
            reportId: "wp/260",
            kind: .pdf,
            fileName: "spec.pdf",
            mimeType: "application/pdf",
            dataBase64: "JVBERi0xLjQ=",
            title: "Battery Spec Sheet"
        )
        #expect(attached.ok == true)
        #expect(attached.source.id == "src_260")
        #expect(V260StubProtocol.records[1].method == "POST")
        #expect(V260StubProtocol.records[1].pathAndQuery == "/api/research/reports/wp%2F260/sources")
        #expect(V260StubProtocol.records[1].timeout >= 120)
        let j2 = try parseJSON(V260StubProtocol.records[1].body)
        #expect(j2["kind"] as? String == "pdf")
        #expect(j2["fileName"] as? String == "spec.pdf")
        #expect(j2["mimeType"] as? String == "application/pdf")
        #expect(j2["dataBase64"] as? String == "JVBERi0xLjQ=")
        #expect(j2["title"] as? String == "Battery Spec Sheet")

        // 3. deleteSourceFromReport
        let afterDelete = try await client.deleteSourceFromReport(reportId: "wp/260", sourceId: "src/260")
        #expect(afterDelete.id == "wp/260")
        #expect(V260StubProtocol.records[2].method == "DELETE")
        #expect(V260StubProtocol.records[2].pathAndQuery == "/api/research/reports/wp%2F260/sources/src%2F260")

        // 4. refineWhitePaperVideo
        let refined = try await client.refineWhitePaperVideo(
            reportId: "wp/260",
            instructions: "Tighten chapter 2 pacing and add cost curve chart",
            mode: .cinematic,
            aspectRatio: .portrait,
            narrationFormat: .twoHost,
            burnCaptions: true,
            style: .technical,
            visualTheme: "eclipse_dark",
            sourceVariantId: "vv_1",
            createNewVariant: true
        )
        #expect(refined.videoVttAssetId == "vtt_260")
        #expect(refined.videoChapters?.count == 2)
        #expect(V260StubProtocol.records[3].method == "POST")
        #expect(V260StubProtocol.records[3].pathAndQuery == "/api/research/reports/wp%2F260/video/refine")
        let j4 = try parseJSON(V260StubProtocol.records[3].body)
        #expect(j4["instructions"] as? String == "Tighten chapter 2 pacing and add cost curve chart")
        #expect(j4["mode"] as? String == "cinematic")
        #expect(j4["aspectRatio"] as? String == "portrait")
        #expect(j4["narrationFormat"] as? String == "two_host")
        #expect(j4["burnCaptions"] as? Bool == true)
        #expect(j4["style"] as? String == "technical")
        #expect(j4["visualTheme"] as? String == "eclipse_dark")
        #expect(j4["sourceVariantId"] as? String == "vv_1")
        #expect(j4["createNewVariant"] as? Bool == true)
        #expect(j4["accessToken"] as? String == "ya29.fake-valid-token")

        // 5. createReportShareLink with includeVideo
        let shareLink = try await client.createReportShareLink(
            reportId: "wp/260",
            ttlDays: 7,
            includeSlidesLink: true,
            includeAudio: true,
            includeVideo: true,
            regenerate: true
        )
        #expect(shareLink.includeVideo == true)
        #expect(V260StubProtocol.records[4].method == "POST")
        #expect(V260StubProtocol.records[4].pathAndQuery == "/api/research/reports/wp%2F260/share")
        let j5 = try parseJSON(V260StubProtocol.records[4].body)
        #expect(j5["includeVideo"] as? Bool == true)
        #expect(j5["ttlDays"] as? Int == 7)
        #expect(j5["regenerate"] as? Bool == true)
    }

    @Test("v2.6.0 MeekerAPIClient.downloadWhitePaperVideo reassembles multi-chunk HTTP 206 Partial Content Range responses cleanly")
    func apiClientV260VideoDownload206RangeReassembly() async throws {
        // 17 MiB + 123 bytes -> forces 3 full 8 MiB chunk requests:
        //   0-8388607, 8388608-16777215, 16777216-17825914
        let totalSize = 17 * 1024 * 1024 + 123
        var syntheticMP4 = Data(count: totalSize)
        syntheticMP4.withUnsafeMutableBytes { rawBuf in
            let ptr = rawBuf.bindMemory(to: UInt8.self)
            for i in 0..<totalSize {
                ptr[i] = UInt8((i &* 31 &+ 7) & 0xFF)
            }
        }

        final class Range206StubProtocol: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) static var payload = Data()
            nonisolated(unsafe) static var requestedRanges: [String] = []

            static func configure(payload: Data) {
                lock.lock()
                defer { lock.unlock() }
                self.payload = payload
                self.requestedRanges = []
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let url = request.url ?? URL(string: "https://meeker.example.run.app/api/research/reports/wp_veo/video/media")!
                let rangeHeader = request.value(forHTTPHeaderField: "Range") ?? ""

                Self.lock.lock()
                Self.requestedRanges.append(rangeHeader)
                let full = Self.payload
                Self.lock.unlock()

                let trimmed = rangeHeader.replacingOccurrences(of: "bytes=", with: "")
                let parts = trimmed.split(separator: "-").compactMap { Int($0) }
                let start = parts.first ?? 0
                let requestedEnd = parts.count > 1 ? parts[1] : (full.count - 1)
                let actualEnd = min(requestedEnd, full.count - 1)
                let slice = full.subdata(in: start..<(actualEnd + 1))

                // Use lowercase "content-range" to verify case-insensitive header parsing.
                let headers: [String: String] = [
                    "Content-Type": "video/mp4",
                    "content-range": "bytes \(start)-\(actualEnd)/\(full.count)",
                    "Content-Disposition": #"attachment; filename="veo-cinematic-large.mp4""#,
                ]
                let resp = HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil, headerFields: headers)!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: slice)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        Range206StubProtocol.configure(payload: syntheticMP4)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [Range206StubProtocol.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok", sandboxMode: false),
            session: URLSession(configuration: cfg)
        )

        let downloaded = try await client.downloadWhitePaperVideo(reportId: "wp_veo", assetId: "veo_4k")
        #expect(downloaded.fileName == "veo-cinematic-large.mp4")
        #expect(downloaded.data.count == totalSize)
        #expect(downloaded.data == syntheticMP4)
        #expect(Range206StubProtocol.requestedRanges == [
            "bytes=0-8388607",
            "bytes=8388608-16777215",
            "bytes=16777216-\(totalSize - 1)",
        ])
    }

    @Test("v2.7.0 VideoProductionMode.parallax round-trips JSON cleanly alongside UserPreferences")
    func v270VideoProductionModeParallaxRoundTrip() throws {
        #expect(VideoProductionMode.allCases == [.explainer, .parallax, .cinematic])
        #expect(VideoProductionMode.parallax.id == "parallax")
        #expect(VideoProductionMode.parallax.displayName == "2.5D Parallax")

        let encodedMode = try JSONEncoder().encode(VideoProductionMode.parallax)
        #expect(String(data: encodedMode, encoding: .utf8) == #""parallax""#)
        let decodedMode = try JSONDecoder().decode(VideoProductionMode.self, from: encodedMode)
        #expect(decodedMode == .parallax)

        let prefs = UserPreferences(defaultVideoMode: .parallax)
        let encodedPrefs = try JSONEncoder().encode(prefs)
        let decodedPrefs = try JSONDecoder().decode(UserPreferences.self, from: encodedPrefs)
        #expect(decodedPrefs.defaultVideoMode == .parallax)
    }

    @Test("v2.7.0 Parallax Story models decode cleanly and WhitePaperReport computed helpers behave safely")
    func v270ParallaxStoryModelsAndReportHelpers() throws {
        // WhitePaperParallaxStoryStatus.isActive
        #expect(WhitePaperParallaxStoryStatus.queued.isActive == true)
        #expect(WhitePaperParallaxStoryStatus.planning.isActive == true)
        #expect(WhitePaperParallaxStoryStatus.rendering.isActive == true)
        #expect(WhitePaperParallaxStoryStatus.completed.isActive == false)
        #expect(WhitePaperParallaxStoryStatus.failed.isActive == false)

        let reportJSON = Data(
            ##"""
            {
              "id": "wp_story_270",
              "userId": "u1",
              "actionItemId": "act_story_270",
              "query": "Deep-Sea Photonic Cables",
              "title": "Deep-Sea Photonic Cables",
              "abstract": "Subsea optical interconnects.",
              "markdown": "# Subsea Photonic Cables\nAnalysis.",
              "sources": [],
              "assets": [],
              "style": "editorial",
              "engine": "vertex-adk",
              "status": "completed",
              "stageLabel": "Complete",
              "progressPercent": 100,
              "wordCount": 1400,
              "estimatedReadMinutes": 6,
              "parallaxStoryStatus": "completed",
              "parallaxStoryProgress": 100,
              "parallaxStoryStage": "Story ready",
              "parallaxStoryStyle": "editorial",
              "parallaxStoryThemeId": "editorial_magazine",
              "parallaxStoryTitle": "The Optical Abyss",
              "parallaxStorySceneCount": 2,
              "parallaxStoryLayerCount": 5,
              "parallaxStoryThumbnailAssetId": "story_v1_scene_0_bg",
              "parallaxStoryActiveVariantId": "ps_v1",
              "parallaxStoryVariants": [
                {
                  "id": "ps_v1",
                  "title": "The Optical Abyss",
                  "subtitle": "How light crosses ocean basins",
                  "style": "editorial",
                  "visualThemeId": "editorial_magazine",
                  "visualThemeName": "Editorial Magazine",
                  "sceneCount": 2,
                  "layerCount": 5,
                  "thumbnailAssetId": "story_v1_scene_0_bg",
                  "createdAt": "2026-12-15T08:00:00Z",
                  "scenes": [
                    {
                      "id": "scene_0",
                      "index": 0,
                      "kicker": "ACT I",
                      "title": "Beneath the Continental Shelf",
                      "subtitle": "Four kilometers down",
                      "body": "Repeater chains amplify light every 80 km.",
                      "copyPosition": "left",
                      "inkTone": "light",
                      "accentHex": "#B45309",
                      "stats": [
                        { "value": "500 Tbps", "label": "Peak fiber pair" },
                        { "value": "80 km", "label": "Repeater spacing" }
                      ],
                      "sceneAssetId": "story_v1_scene_0_bg",
                      "midAssetId": "story_v1_scene_0_mid",
                      "nearAssetId": "story_v1_scene_0_near",
                      "planeCount": 3
                    },
                    {
                      "id": "scene_1",
                      "index": 1,
                      "kicker": "ACT II",
                      "title": "Landing Station Handover",
                      "body": "Dense wavelength multiplexing meets metro rings.",
                      "copyPosition": "right",
                      "inkTone": "dark",
                      "accentHex": "#0F766E",
                      "sceneAssetId": "story_v1_scene_1_bg",
                      "midAssetId": "story_v1_scene_1_mid",
                      "planeCount": 2
                    }
                  ]
                },
                {
                  "id": "ps_v2",
                  "title": "The Optical Abyss (Dark HUD)",
                  "style": "technical",
                  "visualThemeId": "cyber_galactic",
                  "visualThemeName": "Cyber-Galactic",
                  "sceneCount": 1,
                  "layerCount": 3,
                  "createdAt": "2026-12-15T08:10:00Z",
                  "scenes": [
                    {
                      "id": "scene_0",
                      "index": 0,
                      "kicker": "SIGNAL",
                      "title": "Photonics Core",
                      "body": "Coherent DSP tracks phase noise.",
                      "copyPosition": "center",
                      "inkTone": "light",
                      "accentHex": "#00E5FF",
                      "sceneAssetId": "story_v2_scene_0_bg",
                      "midAssetId": "story_v2_scene_0_mid",
                      "nearAssetId": "story_v2_scene_0_near",
                      "planeCount": 3
                    }
                  ]
                }
              ],
              "exportedParallaxStoryAt": "2026-12-15T08:10:00Z",
              "createdAt": "2026-12-15T07:50:00Z",
              "updatedAt": "2026-12-15T08:10:00Z"
            }
            """##.utf8
        )

        var report = try JSONDecoder().decode(WhitePaperReport.self, from: reportJSON)
        #expect(report.parallaxStoryStatus == "completed")
        #expect(report.parallaxStoryProgress == 100)
        #expect(report.parallaxStoryStage == "Story ready")
        #expect(report.parallaxStoryStyle == "editorial")
        #expect(report.parallaxStoryThemeId == "editorial_magazine")
        #expect(report.parallaxStoryTitle == "The Optical Abyss")
        #expect(report.parallaxStorySceneCount == 2)
        #expect(report.parallaxStoryLayerCount == 5)
        #expect(report.parallaxStoryThumbnailAssetId == "story_v1_scene_0_bg")
        #expect(report.parallaxStoryActiveVariantId == "ps_v1")
        #expect(report.exportedParallaxStoryAt == "2026-12-15T08:10:00Z")
        #expect(report.parallaxStoryVariants?.count == 2)

        #expect(report.hasParallaxStory == true)
        #expect(report.isParallaxStoryRunning == false)
        let active = try #require(report.activeParallaxStoryVariant)
        #expect(active.id == "ps_v1")
        #expect(active.scenes.count == 2)
        #expect(active.scenes[0].planeCount == 3)
        #expect(active.scenes[0].stats?.count == 2)
        #expect(active.scenes[0].stats?[0] == ParallaxStoryStat(value: "500 Tbps", label: "Peak fiber pair"))
        #expect(active.scenes[0].layerAssetIds == ["story_v1_scene_0_bg", "story_v1_scene_0_mid", "story_v1_scene_0_near"])
        #expect(active.scenes[1].nearAssetId == nil)
        #expect(active.scenes[1].planeCount == 2)

        // When parallaxStoryActiveVariantId is nil or missing, falls back to the latest variant
        report.parallaxStoryActiveVariantId = nil
        #expect(report.activeParallaxStoryVariant?.id == "ps_v2")
        report.parallaxStoryActiveVariantId = "nonexistent_id"
        #expect(report.activeParallaxStoryVariant?.id == "ps_v2")

        // Running state detection across queued/planning/rendering vs failed/nil
        var runningReport = WhitePaperReport(
            id: "wp_running",
            actionItemId: "act_running",
            query: "Test",
            title: "Test",
            status: .completed,
            parallaxStoryStatus: "rendering",
            parallaxStoryProgress: 42
        )
        #expect(runningReport.hasParallaxStory == false)
        #expect(runningReport.isParallaxStoryRunning == true)
        #expect(runningReport.activeParallaxStoryVariant == nil)

        runningReport.parallaxStoryStatus = "planning"
        #expect(runningReport.isParallaxStoryRunning == true)
        runningReport.parallaxStoryStatus = "queued"
        #expect(runningReport.isParallaxStoryRunning == true)
        runningReport.parallaxStoryStatus = "failed"
        runningReport.parallaxStoryError = "Layer synthesis timeout"
        #expect(runningReport.isParallaxStoryRunning == false)
        #expect(runningReport.hasParallaxStory == false)

        // ReportShareLinkInfo decodes includeParallaxStory (present and omitted)
        let shareWithStory = try JSONDecoder().decode(
            ReportShareLinkInfo.self,
            from: Data(#"{"token":"tok_ps","reportId":"wp_story_270","createdAt":"2026-12-15T08:00:00Z","expiresAt":"2026-12-29T08:00:00Z","revoked":false,"viewCount":1,"includeSlidesLink":true,"includeAudio":true,"includeVideo":true,"includeParallaxStory":true,"shareUrl":"https://meeker.example.run.app/r/tok_ps"}"#.utf8)
        )
        #expect(shareWithStory.includeParallaxStory == true)

        let shareLegacy = try JSONDecoder().decode(
            ReportShareLinkInfo.self,
            from: Data(#"{"token":"tok_old","reportId":"wp_1","createdAt":"2026-12-15T08:00:00Z","expiresAt":"2026-12-29T08:00:00Z","revoked":false,"viewCount":0,"includeSlidesLink":true,"includeAudio":false}"#.utf8)
        )
        #expect(shareLegacy.includeParallaxStory == nil)
    }

    @Test("v2.7.0 ActionItem decodes parallax story fields and ActionSyncMerger preserves & searches them")
    func v270ActionItemParallaxSyncAndSearch() throws {
        let itemJSON = Data(#"{"id":"act_ps_1","userId":"u1","sessionId":"s1","kind":"searchQuery","title":"Subsea Photonic Cables","notes":"Research","status":"completed","whitePaperId":"wp_ps_1","whitePaperStatus":"completed","parallaxStoryStatus":"completed","parallaxStoryCount":2,"uncertain":false,"explicitCommand":true,"createdAt":"2026-12-15T08:00:00Z","updatedAt":"2026-12-15T08:05:00Z"}"#.utf8)
        var localItem = try JSONDecoder().decode(ActionItem.self, from: itemJSON)
        #expect(localItem.parallaxStoryStatus == "completed")
        #expect(localItem.parallaxStoryCount == 2)
        #expect(localItem.hasCompletedParallaxStory == true)
        #expect(localItem.isGeneratingParallaxStory == false)
        #expect(localItem.hasAnyRenderedArtifacts == true)

        // Remote newer item omitting parallax fields must preserve local parallaxStoryStatus & parallaxStoryCount
        let remoteNewer = ActionItem(
            id: "act_ps_1",
            kind: .searchQuery,
            title: "Subsea Photonic Cables (Refined)",
            status: .completed,
            whitePaperId: "wp_ps_1",
            whitePaperStatus: .completed,
            parallaxStoryStatus: nil,
            parallaxStoryCount: nil,
            updatedAt: "2026-12-15T08:15:00Z"
        )
        let mergedRemoteNewer = ActionSyncMerger.mergeActions(local: [localItem], remote: [remoteNewer])
        #expect(mergedRemoteNewer.count == 1)
        #expect(mergedRemoteNewer[0].title == "Subsea Photonic Cables (Refined)")
        #expect(mergedRemoteNewer[0].parallaxStoryStatus == "completed")
        #expect(mergedRemoteNewer[0].parallaxStoryCount == 2)

        // Local newer item omitting parallax fields adopts remote parallax metadata
        let localNewerNoStory = ActionItem(
            id: "act_ps_2",
            kind: .searchQuery,
            title: "Battery Grid Storage",
            status: .completed,
            updatedAt: "2026-12-15T08:20:00Z"
        )
        let remoteOlderWithStory = ActionItem(
            id: "act_ps_2",
            kind: .searchQuery,
            title: "Battery Grid Storage",
            status: .completed,
            parallaxStoryStatus: "rendering",
            parallaxStoryCount: 1,
            updatedAt: "2026-12-15T08:10:00Z"
        )
        let mergedLocalNewer = ActionSyncMerger.mergeActions(local: [localNewerNoStory], remote: [remoteOlderWithStory])
        #expect(mergedLocalNewer.count == 1)
        #expect(mergedLocalNewer[0].parallaxStoryStatus == "rendering")
        #expect(mergedLocalNewer[0].parallaxStoryCount == 1)
        #expect(mergedLocalNewer[0].isGeneratingParallaxStory == true)
        #expect(mergedLocalNewer[0].isAnyBackgroundJobActive == true)

        // Search filter matches "parallax", "story", and "2.5d" only for items with stories
        let plainItem = ActionItem(
            id: "act_plain_ps",
            kind: .searchQuery,
            title: "Coffee Roasters",
            status: .completed,
            updatedAt: "2026-12-15T08:00:00Z"
        )
        let failedNoCount = ActionItem(
            id: "act_failed_ps",
            kind: .searchQuery,
            title: "Broken Draft",
            status: .completed,
            parallaxStoryStatus: "failed",
            parallaxStoryCount: nil,
            updatedAt: "2026-12-15T08:01:00Z"
        )
        let pool = [mergedRemoteNewer[0], plainItem, failedNoCount]
        for kw in ["parallax", "story", "2.5d"] {
            let hits = ActionSyncMerger.filterActions(pool, query: kw)
            #expect(hits.map(\.id) == ["act_ps_1"])
        }

        // applyArtifactMetadata + ResearchArtifactSummary + clearResearchArtifacts
        let variant = ParallaxStoryVariant(
            id: "ps_apply_1",
            title: "Optical Abyss",
            style: "editorial",
            visualThemeId: "editorial_magazine",
            visualThemeName: "Editorial Magazine",
            sceneCount: 1,
            layerCount: 3
        )
        let report = WhitePaperReport(
            id: "wp_apply_ps",
            actionItemId: "act_plain_ps",
            query: "Coffee",
            title: "Coffee",
            status: .completed,
            parallaxStoryStatus: "completed",
            parallaxStoryVariants: [variant]
        )
        var mirrored = plainItem
        mirrored.applyArtifactMetadata(from: report)
        #expect(mirrored.parallaxStoryStatus == "completed")
        #expect(mirrored.parallaxStoryCount == 1)

        let summary = ResearchArtifactSummary.resolve(item: mirrored, primaryReport: report)
        #expect(summary.hasCompletedParallaxStory == true)
        #expect(summary.parallaxStoryCount == 1)
        #expect(summary.parallaxStoryReportId == "wp_apply_ps")
        #expect(summary.artifactBadgeCount == 1)
        #expect(summary.matchesSearchQuery("2.5d parallax story") == true)

        localItem.clearResearchArtifacts()
        #expect(localItem.parallaxStoryStatus == nil)
        #expect(localItem.parallaxStoryCount == nil)
    }

    @Test("v2.7.0 ParallaxStoryCache writes bundles atomically, validates layers, sanitizes paths, and enforces LRU budget")
    func v270ParallaxStoryCacheWriteHitMissAndEviction() throws {
        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-parallax-cache-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        let cache = ParallaxStoryCache(rootDirectory: tmpRoot, maxDiskBytes: 2_000)

        // Path sanitization defends against traversal and special characters
        let safeDir = cache.parallaxStoryDirectory(reportId: "../wp/123", variantId: "var..1/a")
        #expect(safeDir.path.hasPrefix(cache.storiesRootDirectory.path))
        #expect(!safeDir.lastPathComponent.contains(".."))
        #expect(!safeDir.lastPathComponent.contains("/"))

        // Cache miss before writing
        #expect(cache.cachedParallaxStoryIndexURL(reportId: "wp_1", variantId: "v1", expectedLayerFiles: ["s0_bg.webp"]) == nil)

        // Write bundle #1 (HTML + 2 layer files)
        let html1 = Data("<!doctype html><html><body><img src=\"layers/s0_bg.webp\"></body></html>".utf8)
        let bg1 = Data(repeating: 0xAB, count: 400)
        let mid1 = Data(repeating: 0xCD, count: 400)
        let indexURL1 = try cache.writeParallaxStoryBundle(
            reportId: "wp_1",
            variantId: "v1",
            htmlData: html1,
            layers: [
                (fileName: "s0_bg.webp", data: bg1),
                (fileName: "s0_mid.png", data: mid1),
            ]
        )
        #expect(indexURL1.lastPathComponent == "index.html")
        #expect(try Data(contentsOf: indexURL1) == html1)

        // Cache hit when all expected layers exist & are non-empty
        let hit1 = cache.cachedParallaxStoryIndexURL(
            reportId: "wp_1",
            variantId: "v1",
            expectedLayerFiles: ["s0_bg.webp", "s0_mid.png"]
        )
        #expect(hit1?.standardizedFileURL == indexURL1.standardizedFileURL)

        // Cache miss when an expected layer is missing
        let missingLayer = cache.cachedParallaxStoryIndexURL(
            reportId: "wp_1",
            variantId: "v1",
            expectedLayerFiles: ["s0_bg.webp", "s0_near.png"]
        )
        #expect(missingLayer == nil)

        // Cache miss when an expected layer is 0-byte
        let zeroFileURL = cache.parallaxStoryLayersDirectory(reportId: "wp_1", variantId: "v1")
            .appendingPathComponent("s0_zero.png")
        try Data().write(to: zeroFileURL)
        #expect(cache.cachedParallaxStoryIndexURL(
            reportId: "wp_1",
            variantId: "v1",
            expectedLayerFiles: ["s0_bg.webp", "s0_zero.png"]
        ) == nil)
        try? FileManager.default.removeItem(at: zeroFileURL)

        // Validation errors on invalid writes
        #expect(throws: ParallaxStoryCacheError.emptyHTML) {
            try cache.writeParallaxStoryBundle(reportId: "wp_bad", variantId: "v1", htmlData: Data(), layers: [])
        }
        #expect(throws: ParallaxStoryCacheError.invalidLayerFileName("../escape.png")) {
            try cache.writeParallaxStoryBundle(
                reportId: "wp_bad",
                variantId: "v1",
                htmlData: html1,
                layers: [(fileName: "../escape.png", data: bg1)]
            )
        }
        #expect(throws: ParallaxStoryCacheError.emptyLayerData("empty.png")) {
            try cache.writeParallaxStoryBundle(
                reportId: "wp_bad",
                variantId: "v1",
                htmlData: html1,
                layers: [(fileName: "empty.png", data: Data())]
            )
        }

        // Backdate bundle #1 so it is clearly the LRU entry, then write bundle #2 and bundle #3 exceeding 2,000 byte budget
        let oldDate = Date(timeIntervalSinceNow: -3_600)
        let bundleDir1 = cache.parallaxStoryDirectory(reportId: "wp_1", variantId: "v1")
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: indexURL1.path)
        try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: bundleDir1.path)
        for name in ["s0_bg.webp", "s0_mid.png"] {
            let p = cache.parallaxStoryLayersDirectory(reportId: "wp_1", variantId: "v1").appendingPathComponent(name).path
            try FileManager.default.setAttributes([.modificationDate: oldDate], ofItemAtPath: p)
        }

        let indexURL2 = try cache.writeParallaxStoryBundle(
            reportId: "wp_2",
            variantId: "v2",
            htmlData: html1,
            layers: [(fileName: "s0_bg.webp", data: Data(repeating: 0xEF, count: 900))]
        )
        let indexURL3 = try cache.writeParallaxStoryBundle(
            reportId: "wp_3",
            variantId: "v3",
            htmlData: html1,
            layers: [(fileName: "s0_bg.webp", data: Data(repeating: 0x99, count: 900))]
        )

        // Oldest bundle #1 must be evicted while newest bundle #3 remains cached
        #expect(cache.cachedParallaxStoryIndexURL(reportId: "wp_1", variantId: "v1", expectedLayerFiles: ["s0_bg.webp"]) == nil)
        #expect(cache.cachedParallaxStoryIndexURL(reportId: "wp_3", variantId: "v3", expectedLayerFiles: ["s0_bg.webp"])?.standardizedFileURL == indexURL3.standardizedFileURL)
        _ = indexURL2
    }

    @Test("v2.7.0 MeekerAPIClient supports generateParallaxStory, downloadParallaxStoryHTML, downloadParallaxStoryLayer, and share link includeParallaxStory")
    func apiClientV270ParallaxStoryRoutes() async throws {
        final class V270StubProtocol: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) static var records: [(method: String, pathAndQuery: String, body: String, accept: String?)] = []
            nonisolated(unsafe) static var failNextLayerWith503 = false

            static func reset() {
                lock.lock()
                defer { lock.unlock() }
                records = []
                failNextLayerWith503 = false
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let method = request.httpMethod ?? "GET"
                let url = request.url ?? URL(string: "https://meeker.example.run.app")!
                let pathAndQuery = url.absoluteString.replacingOccurrences(of: "https://meeker.example.run.app", with: "")
                let accept = request.value(forHTTPHeaderField: "Accept")
                var bodyStr = ""
                if let body = request.httpBody {
                    bodyStr = String(data: body, encoding: .utf8) ?? ""
                } else if let stream = request.httpBodyStream {
                    stream.open()
                    var data = Data()
                    var buf = [UInt8](repeating: 0, count: 4096)
                    while stream.hasBytesAvailable {
                        let n = stream.read(&buf, maxLength: buf.count)
                        if n > 0 { data.append(buf, count: n) } else { break }
                    }
                    stream.close()
                    bodyStr = String(data: data, encoding: .utf8) ?? ""
                }

                Self.lock.lock()
                Self.records.append((method, pathAndQuery, bodyStr, accept))
                let shouldFail503 = Self.failNextLayerWith503 && url.path.contains("/story/layer/")
                if shouldFail503 {
                    Self.failNextLayerWith503 = false
                }
                Self.lock.unlock()

                if shouldFail503 {
                    let errPayload = Data(#"{"error":"Transient backend reload"}"#.utf8)
                    let resp = HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: errPayload)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                if url.path.hasSuffix("/story/html") {
                    let html = Data("<!doctype html><html><head><title>2.5D Story</title></head><body><section data-scene=\"0\"></section></body></html>".utf8)
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html; charset=utf-8"])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: html)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                if url.path.contains("/story/layer/") {
                    let pngStub = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01])
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "image/png"])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: pngStub)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                if url.path.hasSuffix("/share") && method == "POST" {
                    let payload = Data(#"{"ok":true,"shareLink":{"token":"tok_ps_270","reportId":"wp/270","createdAt":"2026-12-15T08:00:00Z","expiresAt":"2026-12-29T08:00:00Z","revoked":false,"viewCount":0,"includeSlidesLink":true,"includeAudio":true,"includeVideo":true,"includeParallaxStory":false,"shareUrl":"https://meeker.example.run.app/r/tok_ps_270"}}"#.utf8)
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: payload)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                let genPayload = Data(##"{"status":"queued","variantId":"ps_270_1","cached":false,"report":{"id":"wp/270","userId":"u1","actionItemId":"act_270","query":"Photonic Interconnects","title":"Photonic Interconnects","abstract":"Summary","markdown":"# Body","sources":[],"assets":[],"style":"editorial","engine":"vertex-adk","status":"completed","stageLabel":"Complete","progressPercent":100,"wordCount":900,"estimatedReadMinutes":4,"parallaxStoryStatus":"queued","parallaxStoryProgress":5,"parallaxStoryActiveVariantId":"ps_270_1","createdAt":"2026-12-15T08:00:00Z","updatedAt":"2026-12-15T08:00:00Z"}}"##.utf8)
                let resp = HTTPURLResponse(url: url, statusCode: 202, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: genPayload)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        V270StubProtocol.reset()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [V270StubProtocol.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok", sandboxMode: false),
            session: URLSession(configuration: cfg),
            maxGetRetries: 2,
            baseRetryDelayNanos: 0
        )

        func parseJSON(_ raw: String) throws -> [String: Any] {
            let parsed = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
            return try #require(parsed)
        }

        // 1. generateParallaxStory
        let generated = try await client.generateParallaxStory(
            reportId: "wp/270",
            style: "editorial",
            visualThemeId: "editorial_magazine",
            forceRegenerate: true,
            sceneCount: 5
        )
        #expect(generated.status == "queued")
        #expect(generated.variantId == "ps_270_1")
        #expect(generated.cached == false)
        #expect(generated.report.id == "wp/270")
        #expect(generated.report.isParallaxStoryRunning == true)
        #expect(V270StubProtocol.records[0].method == "POST")
        #expect(V270StubProtocol.records[0].pathAndQuery == "/api/research/reports/wp%2F270/story")
        let genBody = try parseJSON(V270StubProtocol.records[0].body)
        #expect(genBody["style"] as? String == "editorial")
        #expect(genBody["visualThemeId"] as? String == "editorial_magazine")
        #expect(genBody["forceRegenerate"] as? Bool == true)
        #expect(genBody["sceneCount"] as? Int == 5)

        // 2. downloadParallaxStoryHTML (default localAssets=true without variantId, and with variantId)
        let htmlDefault = try await client.downloadParallaxStoryHTML(reportId: "wp/270")
        #expect(String(data: htmlDefault, encoding: .utf8)?.contains("2.5D Story") == true)
        #expect(V270StubProtocol.records[1].method == "GET")
        #expect(V270StubProtocol.records[1].pathAndQuery == "/api/research/reports/wp%2F270/story/html?localAssets=1")
        #expect(V270StubProtocol.records[1].accept?.contains("text/html") == true)

        let htmlVariant = try await client.downloadParallaxStoryHTML(
            reportId: "wp/270",
            variantId: "ps/v 1&2",
            localAssets: true
        )
        #expect(!htmlVariant.isEmpty)
        #expect(V270StubProtocol.records[2].pathAndQuery == "/api/research/reports/wp%2F270/story/html?localAssets=1&variantId=ps%2Fv%201%262")

        let htmlRemote = try await client.downloadParallaxStoryHTML(reportId: "wp/270", localAssets: false)
        #expect(!htmlRemote.isEmpty)
        #expect(V270StubProtocol.records[3].pathAndQuery == "/api/research/reports/wp%2F270/story/html?localAssets=0")

        // 3. downloadParallaxStoryLayer (including retry on transient 503)
        V270StubProtocol.failNextLayerWith503 = true
        let layerData = try await client.downloadParallaxStoryLayer(reportId: "wp/270", assetId: "scene/0 near.png")
        #expect(layerData.count == 10)
        #expect(V270StubProtocol.records[4].method == "GET")
        #expect(V270StubProtocol.records[4].pathAndQuery == "/api/research/reports/wp%2F270/story/layer/scene%2F0%20near.png")
        #expect(V270StubProtocol.records[5].pathAndQuery == "/api/research/reports/wp%2F270/story/layer/scene%2F0%20near.png")

        // 4. createReportShareLink with includeParallaxStory
        let share = try await client.createReportShareLink(
            reportId: "wp/270",
            includeParallaxStory: false
        )
        #expect(share.includeParallaxStory == false)
        let shareBody = try parseJSON(V270StubProtocol.records[6].body)
        #expect(shareBody["includeParallaxStory"] as? Bool == false)
    }

    @Test("v2.8.0 ProjectOriginKind, WhitePaperLengthPreset, PeerArtifactKind, and WhitePaperVariant decode & synthesize safely")
    func v280EnumsWhitePaperVariantAndEffectiveVariants() throws {
        // ProjectOriginKind
        #expect(ProjectOriginKind.allCases == [.webResearch, .userSources, .hybrid])
        #expect(ProjectOriginKind.webResearch.rawValue == "web_research")
        #expect(ProjectOriginKind.userSources.rawValue == "user_sources")
        #expect(ProjectOriginKind.hybrid.rawValue == "hybrid")
        #expect(ProjectOriginKind.webResearch.displayBadge == "WEB RESEARCH")
        #expect(ProjectOriginKind.userSources.displayBadge == "USER SOURCES ONLY")
        #expect(ProjectOriginKind.hybrid.displayBadge == "RESEARCH + SOURCES")

        // WhitePaperLengthPreset
        #expect(WhitePaperLengthPreset.allCases == [.brief, .comprehensive])
        #expect(WhitePaperLengthPreset.brief.displayName == "Executive Brief")
        #expect(WhitePaperLengthPreset.brief.detailLabel == "~1.5K words")
        #expect(WhitePaperLengthPreset.comprehensive.displayName == "Comprehensive")
        #expect(WhitePaperLengthPreset.comprehensive.detailLabel == "~3.5K–4.5K words")

        // PeerArtifactKind (all 14 equal peer studio artifact types)
        #expect(PeerArtifactKind.allCases == [
            .whitePaper, .tutorial, .studyDeck, .interactiveExplainer, .knowledgeMap, .practiceExam, .decisionMatrix, .video, .parallaxStory, .audio, .infographic, .slides, .googleDoc, .googleSheet,
        ])
        #expect(PeerArtifactKind.whitePaper.displayName == "White Paper")
        #expect(PeerArtifactKind.tutorial.displayName == "Tutorial")
        #expect(PeerArtifactKind.studyDeck.displayName == "Study Deck")
        #expect(PeerArtifactKind.interactiveExplainer.displayName == "Interactive Explainer")
        #expect(PeerArtifactKind.knowledgeMap.displayName == "Knowledge Map")
        #expect(PeerArtifactKind.practiceExam.displayName == "Practice Exam")
        #expect(PeerArtifactKind.decisionMatrix.displayName == "Decision Matrix")
        #expect(PeerArtifactKind.video.displayName == "Video")
        #expect(PeerArtifactKind.parallaxStory.displayName == "2.5D Story")
        #expect(PeerArtifactKind.audio.displayName == "Audio")
        #expect(PeerArtifactKind.infographic.displayName == "4K Poster")
        #expect(PeerArtifactKind.slides.displayName == "Slides")
        #expect(PeerArtifactKind.googleDoc.displayName == "Google Doc")
        #expect(PeerArtifactKind.googleSheet.displayName == "Google Sheet")
        #expect(PeerArtifactKind.allCases.allSatisfy { !$0.shortLabel.isEmpty && !$0.iconName.isEmpty && !$0.summaryDescription.isEmpty })

        // WhitePaperVariant full encode/decode round-trip
        let fullVariant = WhitePaperVariant(
            id: "wpv_exec_1",
            title: "Grid Battery Economics",
            subtitle: "2026 Storage Cost Curve",
            abstract: "LFP pack pricing crosses $65/kWh.",
            style: "consulting",
            editorialVoice: "analyst",
            visualThemeId: "executive_summary",
            visualThemeName: "Executive Summary",
            lengthPreset: "comprehensive",
            wordCount: 3850,
            estimatedReadMinutes: 17,
            markdownAssetId: "md_wpv_exec_1",
            createdAt: "2026-12-15T12:00:00Z"
        )
        let encodedVariant = try JSONEncoder().encode(fullVariant)
        let decodedVariant = try JSONDecoder().decode(WhitePaperVariant.self, from: encodedVariant)
        #expect(decodedVariant == fullVariant)

        // Resilient decode of partial/minimal payload never throws
        let partialVariant = try JSONDecoder().decode(
            WhitePaperVariant.self,
            from: Data(#"{"id":"wpv_partial","title":"Sparse Draft","wordCount":660.4}"#.utf8)
        )
        #expect(partialVariant.id == "wpv_partial")
        #expect(partialVariant.title == "Sparse Draft")
        #expect(partialVariant.subtitle == nil)
        #expect(partialVariant.abstract == "")
        #expect(partialVariant.style == "editorial")
        #expect(partialVariant.visualThemeId == "editorial_magazine")
        #expect(partialVariant.visualThemeName == "Editorial Magazine")
        #expect(partialVariant.wordCount == 660)
        #expect(partialVariant.estimatedReadMinutes == 3)
        #expect(!partialVariant.createdAt.isEmpty)

        let emptyObjectVariant = try JSONDecoder().decode(WhitePaperVariant.self, from: Data("{}".utf8))
        #expect(emptyObjectVariant.id.hasPrefix("wpv_"))
        #expect(emptyObjectVariant.title == "White Paper")
        #expect(emptyObjectVariant.estimatedReadMinutes == 1)

        // effectiveWhitePaperVariants synthesizes wpv_primary for completed web research reports
        let completedBriefResearch = WhitePaperReport(
            id: "wp_legacy_brief",
            actionItemId: "act_legacy_brief",
            query: "Sodium-Ion Batteries",
            title: "Sodium-Ion Batteries",
            subtitle: "Supply Chain Outlook",
            abstract: "Zero-lithium grid cells scale up.",
            markdown: "# Sodium-Ion\nContent...",
            sources: [GroundingSource(uri: "https://example.com/na", title: "Na-Ion Report")],
            style: .consulting,
            editorialVoice: .briefer,
            engine: "vertex-adk-multi-agent",
            status: .completed,
            wordCount: 1450,
            estimatedReadMinutes: 7,
            createdAt: "2026-12-15T09:00:00Z",
            updatedAt: "2026-12-15T09:05:00Z"
        )
        let synthBrief = completedBriefResearch.effectiveWhitePaperVariants
        #expect(synthBrief.count == 1)
        #expect(synthBrief[0].id == "wpv_primary")
        #expect(synthBrief[0].style == "consulting")
        #expect(synthBrief[0].editorialVoice == "briefer")
        #expect(synthBrief[0].visualThemeId == "consulting")
        #expect(synthBrief[0].visualThemeName == "Strategy Consulting")
        #expect(synthBrief[0].lengthPreset == "brief")
        #expect(synthBrief[0].wordCount == 1450)
        #expect(synthBrief[0].estimatedReadMinutes == 7)
        #expect(synthBrief[0].markdownAssetId == nil)
        #expect(synthBrief[0].createdAt == "2026-12-15T09:00:00Z")

        let completedLongResearch = WhitePaperReport(
            id: "wp_legacy_long",
            actionItemId: "act_legacy_long",
            query: "Photonics",
            title: "Photonics",
            status: .completed,
            wordCount: 3600,
            estimatedReadMinutes: 16
        )
        #expect(completedLongResearch.effectiveWhitePaperVariants.first?.lengthPreset == "comprehensive")

        // Short (<120 words) or incomplete reports do NOT synthesize a primary white paper
        let shortReport = WhitePaperReport(
            id: "wp_short",
            actionItemId: "act_short",
            query: "Quick Fact",
            title: "Quick Fact",
            status: .completed,
            wordCount: 85
        )
        #expect(shortReport.effectiveWhitePaperVariants.isEmpty)

        let runningReport = WhitePaperReport(
            id: "wp_writing",
            actionItemId: "act_writing",
            query: "In Progress",
            title: "In Progress",
            status: .writing,
            wordCount: 1500
        )
        #expect(runningReport.effectiveWhitePaperVariants.isEmpty)

        // BYOS-only report (engine == "byos-source-ingest") returns EMPTY until a variant is explicitly authored
        var byosReport = WhitePaperReport(
            id: "wp_byos_only",
            actionItemId: "act_byos_only",
            query: "Uploaded Q4 Deck",
            title: "Uploaded Q4 Deck",
            userSources: [UserSourceAttachment(id: "src_q4", kind: .pdf, title: "Q4.pdf")],
            engine: "byos-source-ingest",
            status: .completed,
            wordCount: 2400,
            estimatedReadMinutes: 11,
            originKind: "user_sources"
        )
        #expect(byosReport.effectiveWhitePaperVariants.isEmpty)
        #expect(byosReport.activeWhitePaperVariant == nil)

        // Even with another engine, originKind == "user_sources" stays empty until authored
        let userSourcesOriginReport = WhitePaperReport(
            id: "wp_origin_user",
            actionItemId: "act_origin_user",
            query: "Private Notes",
            title: "Private Notes",
            engine: "custom-ingest",
            status: .completed,
            wordCount: 1800,
            originKind: "user_sources"
        )
        #expect(userSourcesOriginReport.effectiveWhitePaperVariants.isEmpty)

        // Once authored on BYOS project, effectiveWhitePaperVariants returns the authored variants
        byosReport.whitePaperVariants = [fullVariant]
        byosReport.whitePaperActiveVariantId = fullVariant.id
        #expect(byosReport.effectiveWhitePaperVariants == [fullVariant])
        #expect(byosReport.activeWhitePaperVariant == fullVariant)

        // Running status helpers
        byosReport.whitePaperVariantStatus = "queued"
        #expect(byosReport.isWhitePaperVariantRunning == true)
        byosReport.whitePaperVariantStatus = "writing"
        #expect(byosReport.isWhitePaperVariantRunning == true)
        byosReport.whitePaperVariantStatus = "completed"
        #expect(byosReport.isWhitePaperVariantRunning == false)
        byosReport.whitePaperVariantStatus = "failed"
        #expect(byosReport.isWhitePaperVariantRunning == false)

        byosReport.enrichStatus = "queued"
        #expect(byosReport.isEnrichingResearch == true)
        byosReport.enrichStatus = "running"
        #expect(byosReport.isEnrichingResearch == true)
        byosReport.enrichStatus = "completed"
        #expect(byosReport.isEnrichingResearch == false)
        byosReport.enrichStatus = "failed"
        #expect(byosReport.isEnrichingResearch == false)
    }

    @Test("v2.8.0 effectiveOriginKind handles explicit values, invalid fallback, and legacy source inference")
    func v280EffectiveOriginKindCases() throws {
        let userSrc = UserSourceAttachment(id: "src_1", kind: .pdf, title: "Filing.pdf")
        let webSrc = GroundingSource(uri: "https://example.com/article", title: "Web Article")

        // Explicit originKind values take precedence
        let explicitWeb = WhitePaperReport(
            id: "r1",
            actionItemId: "a1",
            query: "Q",
            title: "T",
            userSources: [userSrc],
            originKind: "web_research"
        )
        #expect(explicitWeb.effectiveOriginKind == .webResearch)

        let explicitUser = WhitePaperReport(
            id: "r2",
            actionItemId: "a2",
            query: "Q",
            title: "T",
            sources: [webSrc],
            originKind: "user_sources"
        )
        #expect(explicitUser.effectiveOriginKind == .userSources)

        let explicitHybrid = WhitePaperReport(
            id: "r3",
            actionItemId: "a3",
            query: "Q",
            title: "T",
            originKind: "hybrid"
        )
        #expect(explicitHybrid.effectiveOriginKind == .hybrid)

        // Inferred legacy cases (nil or unrecognized originKind)
        let inferredUserSources = WhitePaperReport(
            id: "r4",
            actionItemId: "a4",
            query: "Q",
            title: "T",
            sources: [],
            userSources: [userSrc],
            originKind: nil
        )
        #expect(inferredUserSources.effectiveOriginKind == .userSources)

        let inferredHybrid = WhitePaperReport(
            id: "r5",
            actionItemId: "a5",
            query: "Q",
            title: "T",
            sources: [webSrc],
            userSources: [userSrc],
            originKind: "unknown_future_value"
        )
        #expect(inferredHybrid.effectiveOriginKind == .hybrid)

        let inferredWebWithSources = WhitePaperReport(
            id: "r6",
            actionItemId: "a6",
            query: "Q",
            title: "T",
            sources: [webSrc],
            userSources: nil,
            originKind: nil
        )
        #expect(inferredWebWithSources.effectiveOriginKind == .webResearch)

        let inferredWebEmpty = WhitePaperReport(
            id: "r7",
            actionItemId: "a7",
            query: "Q",
            title: "T",
            sources: [],
            userSources: [],
            originKind: nil
        )
        #expect(inferredWebEmpty.effectiveOriginKind == .webResearch)

        // Full v2.8.0 WhitePaperReport JSON round-trip with new fields
        let reportJSON = Data(
            ##"""
            {
              "id": "wp_v280_json",
              "userId": "u1",
              "actionItemId": "act_280",
              "query": "Solid State Electrolytes",
              "title": "Solid State Electrolytes",
              "abstract": "Sulfide vs oxide cells.",
              "markdown": "# Content",
              "sources": [{"uri": "https://example.com/ss", "title": "Nature Energy"}],
              "userSources": [{"id": "src_ss", "kind": "pdf", "title": "Lab Notes.pdf", "summary": "Internal lab test", "extractedExcerpt": "Data", "wordCount": 500, "addedAt": "2026-12-15T10:00:00Z"}],
              "assets": [],
              "style": "technical",
              "engine": "byos-source-ingest",
              "status": "completed",
              "stageLabel": "Ready",
              "progressPercent": 100,
              "wordCount": 900,
              "estimatedReadMinutes": 4,
              "originKind": "hybrid",
              "whitePaperVariants": [
                {
                  "id": "wpv_1",
                  "title": "Solid State Technical Memo",
                  "abstract": "Compact overview",
                  "style": "technical",
                  "visualThemeId": "data_dashboard",
                  "visualThemeName": "Data Dashboard",
                  "lengthPreset": "brief",
                  "wordCount": 1400,
                  "estimatedReadMinutes": 6,
                  "markdownAssetId": "md_1",
                  "createdAt": "2026-12-15T11:00:00Z"
                }
              ],
              "whitePaperActiveVariantId": "wpv_1",
              "whitePaperVariantStatus": "completed",
              "whitePaperVariantProgress": 100,
              "whitePaperVariantStage": "Done",
              "enrichStatus": "completed",
              "enrichStage": "Enriched with 8 sources",
              "createdAt": "2026-12-15T10:00:00Z",
              "updatedAt": "2026-12-15T11:00:00Z"
            }
            """##.utf8
        )
        let decoded = try JSONDecoder().decode(WhitePaperReport.self, from: reportJSON)
        #expect(decoded.effectiveOriginKind == .hybrid)
        #expect(decoded.whitePaperVariants?.count == 1)
        #expect(decoded.whitePaperActiveVariantId == "wpv_1")
        #expect(decoded.whitePaperVariantStatus == "completed")
        #expect(decoded.whitePaperVariantProgress == 100)
        #expect(decoded.whitePaperVariantStage == "Done")
        #expect(decoded.whitePaperVariantError == nil)
        #expect(decoded.enrichStatus == "completed")
        #expect(decoded.enrichStage == "Enriched with 8 sources")
        #expect(decoded.enrichError == nil)
    }

    @Test("v2.8.0 WhitePaperReport.unifiedArtifacts aggregates all 8 PeerArtifactKind types newest-first and handles legacy fallbacks")
    func v280UnifiedArtifactsAllEightKindsAndLegacyFallbacks() {
        let cover = WhitePaperAsset(
            id: "asset_cover_1",
            kind: .cover,
            title: "Cover",
            caption: "Hero",
            fileName: "cover.png",
            mimeType: "image/png"
        )
        let wp1 = WhitePaperVariant(
            id: "wpv_1",
            title: "Executive Brief Edition",
            abstract: "Concise edition",
            style: "consulting",
            visualThemeId: "executive_summary",
            visualThemeName: "Executive Summary",
            lengthPreset: "brief",
            wordCount: 1500,
            estimatedReadMinutes: 7,
            markdownAssetId: "md_1",
            createdAt: "2026-12-15T08:00:00Z"
        )
        let wp2 = WhitePaperVariant(
            id: "wpv_2",
            title: "Deep Dive Edition",
            abstract: "Full edition",
            style: "editorial",
            visualThemeId: "editorial_magazine",
            visualThemeName: "Editorial Magazine",
            lengthPreset: "comprehensive",
            wordCount: 4100,
            estimatedReadMinutes: 19,
            markdownAssetId: "md_2",
            createdAt: "2026-12-15T15:00:00Z"
        )
        let video = VideoVariant(
            id: "vid_v1",
            assetId: "vid_asset_1",
            thumbnailAssetId: "vid_thumb_1",
            mode: .cinematic,
            aspectRatio: .landscape,
            narrationFormat: .twoHost,
            style: .editorial,
            visualThemeId: "eclipse_dark",
            visualThemeName: "Eclipse Dark",
            title: "Veo Market Explainer",
            durationSeconds: 135,
            driveUrl: "https://drive.google.com/file/d/vid1",
            createdAt: "2026-12-15T14:00:00Z"
        )
        let story = ParallaxStoryVariant(
            id: "ps_v1",
            title: "Interactive Depth Tour",
            style: "editorial",
            visualThemeId: "cypress_gouache",
            visualThemeName: "Cypress Gouache",
            sceneCount: 4,
            layerCount: 12,
            thumbnailAssetId: "ps_thumb_1",
            createdAt: "2026-12-15T13:00:00Z"
        )
        let infographic = InfographicVariant(
            id: "inf_v1",
            assetId: "inf_asset_1",
            orientation: .portrait,
            style: .technical,
            visualThemeId: "vintage_blueprint",
            visualThemeName: "Vintage Blueprint",
            title: "Architecture 4K Poster",
            driveUrl: "https://drive.google.com/file/d/inf1",
            createdAt: "2026-12-15T11:00:00Z"
        )
        let slides = SlidesVariant(
            id: "sl_v1",
            slidesId: "gslides_1",
            slidesUrl: "https://docs.google.com/presentation/d/gslides_1",
            title: "Board Strategy Deck",
            style: .consulting,
            visualThemeId: "aurora_indigo",
            visualThemeName: "Aurora Indigo",
            deckMode: .strategy,
            slideCount: 12,
            createdAt: "2026-12-15T10:00:00Z"
        )
        let gdoc = GoogleDocVariant(
            id: "doc_v1",
            docId: "gdoc_1",
            docUrl: "https://docs.google.com/document/d/gdoc_1",
            title: "Partner Memo Doc",
            style: .editorial,
            visualThemeId: "editorial_magazine",
            visualThemeName: "Editorial Magazine",
            createdAt: "2026-12-15T09:00:00Z"
        )

        // Audio uses report.updatedAt = 12:00:00Z; Sheet uses exportedToSheetAt = 12:00:00.500Z (fractional newer!)
        let richReport = WhitePaperReport(
            id: "wp_all8",
            actionItemId: "act_all8",
            query: "Quantum Networking",
            title: "Quantum Networking 2026",
            assets: [cover],
            status: .completed,
            googleDocVariants: [gdoc],
            googleSlidesStatus: .completed,
            slidesVariants: [slides],
            googleSheetId: "gsheet_1",
            googleSheetUrl: "https://docs.google.com/spreadsheets/d/gsheet_1",
            googleSheetTitle: "Quantum Benchmark Model",
            googleSheetTabCount: 4,
            googleSheetRowCount: 180,
            googleSheetStatus: .completed,
            exportedToSheetAt: "2026-12-15T12:00:00.500Z",
            infographicStatus: .completed,
            infographicVariants: [infographic],
            videoStatus: .completed,
            videoVariants: [video],
            parallaxStoryStatus: "completed",
            parallaxStoryVariants: [story],
            tutorialStatus: "completed",
            tutorialVariants: [
                TutorialVariant(
                    id: "tut_v1",
                    title: "Quantum Circuits Walkthrough",
                    learnerName: "Alexander",
                    subject: "math",
                    coachingMode: "tutor",
                    problemCount: 6,
                    plotCount: 3,
                    pageCount: 12,
                    verifiedMath: true,
                    pdfEngine: "xelatex",
                    pdfAssetId: "tut-tut_v1-pdf",
                    htmlAssetId: "tut-tut_v1-html",
                    thumbnailAssetId: "tut-tut_v1-thumb",
                    createdAt: "2026-12-15T07:30:00Z"
                )
            ],
            studyDeckStatus: "completed",
            studyDeckVariants: [
                StudyDeckVariant(
                    id: "deck_v1",
                    title: "CHEM 110 Polyatomic Ions",
                    subject: "chemistry",
                    cardCount: 18,
                    dueCount: 12,
                    masteredCount: 4,
                    cardsAssetId: "deck-deck_v1-json",
                    createdAt: "2026-12-15T07:15:00Z",
                    updatedAt: "2026-12-15T07:15:00Z"
                )
            ],
            explainerStatus: "completed",
            explainerVariants: [
                InteractiveExplainerVariant(
                    id: "exp_v1",
                    title: "Climate Warming Pathways",
                    domain: "climate",
                    controlCount: 5,
                    visualCount: 4,
                    presetCount: 3,
                    specAssetId: "exp-exp_v1-spec",
                    htmlAssetId: "exp-exp_v1-html",
                    createdAt: "2026-12-15T07:10:00Z",
                    updatedAt: "2026-12-15T07:10:00Z"
                )
            ],
            knowledgeMapStatus: "completed",
            knowledgeMapVariants: [
                KnowledgeMapVariant(
                    id: "km_v1",
                    title: "Quantum Prerequisites",
                    mode: "concept_prerequisite",
                    nodeCount: 12,
                    edgeCount: 16,
                    clusterCount: 4,
                    specAssetId: "kmap-spec-km_v1",
                    svgAssetId: "kmap-svg-km_v1",
                    htmlAssetId: "kmap-html-km_v1",
                    createdAt: "2026-12-15T07:05:00Z",
                    updatedAt: "2026-12-15T07:05:00Z"
                )
            ],
            practiceExamStatus: "completed",
            practiceExamVariants: [
                PracticeExamVariant(
                    id: "ex_v1",
                    title: "Quantum Midterm Practice",
                    mode: "midterm",
                    subject: "stem",
                    questionCount: 12,
                    timeLimitMinutes: 45,
                    totalPoints: 120,
                    passingPercent: 75,
                    attemptCount: 1,
                    lastScorePercent: 88,
                    bestScorePercent: 88,
                    specAssetId: "exam-spec-ex_v1",
                    packetAssetId: "exam-packet-ex_v1",
                    answerKeyAssetId: "exam-key-ex_v1",
                    htmlAssetId: "exam-html-ex_v1",
                    createdAt: "2026-12-15T07:02:00Z",
                    updatedAt: "2026-12-15T07:02:00Z"
                )
            ],
            decisionMatrixStatus: "completed",
            decisionMatrixVariants: [
                DecisionMatrixVariant(
                    id: "dm_v1",
                    title: "Quantum Interconnect Vendor Matrix",
                    decisionQuestion: "Which quantum repeater architecture should we pilot?",
                    optionCount: 3,
                    criterionCount: 5,
                    winnerName: "Photonic Mesh",
                    specAssetId: "dec-spec-dm_v1",
                    memoAssetId: "dec-memo-dm_v1",
                    htmlAssetId: "dec-html-dm_v1",
                    createdAt: "2026-12-15T07:01:00Z",
                    updatedAt: "2026-12-15T07:01:00Z"
                )
            ],
            fullAudioStatus: .completed,
            fullAudioAssetId: "aud_1",
            fullAudioDurationSeconds: 425,
            fullAudioVoiceName: "Aoede",
            fullAudioFormat: .podcast,
            whitePaperVariants: [wp1, wp2],
            createdAt: "2026-12-15T07:00:00Z",
            updatedAt: "2026-12-15T12:00:00Z"
        )

        let artifacts = richReport.unifiedArtifacts()
        #expect(artifacts.count == 15) // 2 whitepapers + 13 other peer kinds
        #expect(Set(artifacts.map(\.kind)) == Set(PeerArtifactKind.allCases))

        // Verify strict newest-first order including fractional second ordering (12:00:00.500Z > 12:00:00Z)
        #expect(artifacts.map(\.variantId) == [
            "wpv_2",      // 15:00:00Z
            "vid_v1",     // 14:00:00Z
            "ps_v1",      // 13:00:00Z
            "gsheet_1",   // 12:00:00.500Z
            "aud_1",      // 12:00:00Z
            "inf_v1",     // 11:00:00Z
            "sl_v1",      // 10:00:00Z
            "doc_v1",     // 09:00:00Z
            "wpv_1",      // 08:00:00Z
            "tut_v1",     // 07:30:00Z
            "deck_v1",    // 07:15:00Z
            "exp_v1",     // 07:10:00Z
            "km_v1",      // 07:05:00Z
            "ex_v1",      // 07:02:00Z
            "dm_v1",      // 07:01:00Z
        ])

        // Check deterministic IDs and key fields
        #expect(artifacts[0].id == "wp_all8::whitepaper::wpv_2")
        #expect(artifacts[0].projectTitle == "Quantum Networking 2026")
        #expect(artifacts[0].actionItemId == "act_all8")
        #expect(artifacts[0].thumbnailAssetId == "asset_cover_1")
        #expect(artifacts[0].badge == "Comprehensive")

        #expect(artifacts[1].id == "wp_all8::video::vid_v1")
        #expect(artifacts[1].thumbnailAssetId == "vid_thumb_1")
        #expect(artifacts[1].externalURL == "https://drive.google.com/file/d/vid1")
        #expect(artifacts[1].badge == "2:15")

        #expect(artifacts[2].id == "wp_all8::parallax_story::ps_v1")
        #expect(artifacts[2].thumbnailAssetId == "ps_thumb_1")
        #expect(artifacts[2].badge == "4 scenes")

        #expect(artifacts[3].id == "wp_all8::google_sheet::gsheet_1")
        #expect(artifacts[3].externalURL == "https://docs.google.com/spreadsheets/d/gsheet_1")
        #expect(artifacts[3].badge == "4 tabs")

        #expect(artifacts[4].id == "wp_all8::audio::aud_1")
        #expect(artifacts[4].badge == "7:05")
        #expect(artifacts[4].subtitle.contains("2-Host Podcast"))

        #expect(artifacts[5].id == "wp_all8::infographic::inf_v1")
        #expect(artifacts[5].thumbnailAssetId == "inf_asset_1")
        #expect(artifacts[5].badge == "Portrait")

        #expect(artifacts[6].id == "wp_all8::slides::sl_v1")
        #expect(artifacts[6].externalURL == "https://docs.google.com/presentation/d/gslides_1")
        #expect(artifacts[6].badge == "12 slides")

        #expect(artifacts[7].id == "wp_all8::google_doc::doc_v1")
        #expect(artifacts[7].externalURL == "https://docs.google.com/document/d/gdoc_1")
        #expect(artifacts[7].badge == "Doc")

        #expect(artifacts[9].id == "wp_all8::tutorial::tut_v1")
        #expect(artifacts[9].thumbnailAssetId == "tut-tut_v1-thumb")
        #expect(artifacts[9].badge == "12p PDF")
        #expect(artifacts[9].subtitle.contains("For Alexander"))

        // Verify Tutorial voice/text routing & batch page limit
        #expect(ProjectFormat("Alex, tutor these for me").target == .tutorial)
        #expect(ProjectFormat("Create a tutorial from these trigonometry problems").target == .tutorial)
        #expect(PageDocument.limit == 25)

        // Legacy fallback without variant arrays still aggregates completed legacy artifacts and ignores in-progress/failed ones
        let legacyReport = WhitePaperReport(
            id: "wp_legacy_all",
            actionItemId: "act_legacy_all",
            query: "Legacy Study",
            title: "Legacy Study",
            status: .completed,
            wordCount: 1800,
            estimatedReadMinutes: 8,
            googleDocId: "gdoc_leg",
            googleDocUrl: "https://docs.google.com/document/d/gdoc_leg",
            exportedToDriveAt: "2026-12-15T10:00:00Z",
            googleSlidesId: "gsl_leg",
            googleSlidesUrl: "https://docs.google.com/presentation/d/gsl_leg",
            googleSlidesCount: 9,
            googleSlidesStatus: .completed,
            exportedToSlidesAt: "2026-12-15T11:00:00Z",
            googleSheetUrl: "https://docs.google.com/spreadsheets/d/failed_sheet",
            googleSheetStatus: .failed,
            infographicStatus: .completed,
            infographicOrientation: .landscape,
            infographicAssetId: "inf_leg",
            exportedInfographicAt: "2026-12-15T12:00:00Z",
            videoStatus: .completed,
            videoAssetId: "vid_leg",
            videoThumbnailAssetId: "vid_leg_thumb",
            exportedVideoAt: "2026-12-15T13:00:00Z",
            fullAudioStatus: .synthesizing,
            fullAudioAssetId: "aud_incomplete",
            createdAt: "2026-12-15T09:00:00Z",
            updatedAt: "2026-12-15T13:00:00Z"
        )
        let legacyArtifacts = legacyReport.unifiedArtifacts()
        #expect(legacyArtifacts.map(\.kind) == [.video, .infographic, .slides, .googleDoc, .whitePaper])
        #expect(legacyArtifacts.last?.variantId == "wpv_primary")

        // Pure BYOS project with no authored artifacts yet yields empty unifiedArtifacts
        let emptyByos = WhitePaperReport(
            id: "wp_byos_empty",
            actionItemId: "act_byos_empty",
            query: "Raw PDF",
            title: "Raw PDF",
            userSources: [UserSourceAttachment(id: "s1", kind: .pdf, title: "Raw.pdf")],
            engine: "byos-source-ingest",
            status: .completed,
            wordCount: 950,
            originKind: "user_sources"
        )
        #expect(emptyByos.unifiedArtifacts().isEmpty)
    }

    @Test("v2.8.0 MeekerAPIClient supports generateWhitePaperVariant, fetchWhitePaperVariantContent, and enrichProjectWithWebResearch")
    func apiClientV280WhitePaperVariantsAndEnrichRoutes() async throws {
        final class V280StubProtocol: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) static var records: [(method: String, pathAndQuery: String, body: String)] = []
            nonisolated(unsafe) static var failNextVariantFetchWith503 = false

            static func reset() {
                lock.lock()
                defer { lock.unlock() }
                records = []
                failNextVariantFetchWith503 = false
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let method = request.httpMethod ?? "GET"
                let url = request.url ?? URL(string: "https://meeker.example.run.app")!
                let pathAndQuery = url.absoluteString.replacingOccurrences(of: "https://meeker.example.run.app", with: "")
                var bodyStr = ""
                if let body = request.httpBody {
                    bodyStr = String(data: body, encoding: .utf8) ?? ""
                } else if let stream = request.httpBodyStream {
                    stream.open()
                    var data = Data()
                    var buf = [UInt8](repeating: 0, count: 4096)
                    while stream.hasBytesAvailable {
                        let n = stream.read(&buf, maxLength: buf.count)
                        if n > 0 { data.append(buf, count: n) } else { break }
                    }
                    stream.close()
                    bodyStr = String(data: data, encoding: .utf8) ?? ""
                }

                Self.lock.lock()
                Self.records.append((method, pathAndQuery, bodyStr))
                let shouldFail503 = Self.failNextVariantFetchWith503 && method == "GET" && url.path.contains("/whitepaper-variant/")
                if shouldFail503 {
                    Self.failNextVariantFetchWith503 = false
                }
                Self.lock.unlock()

                if shouldFail503 {
                    let errPayload = Data(#"{"error":"Transient backend reload"}"#.utf8)
                    let resp = HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: errPayload)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                if method == "POST" && url.path.hasSuffix("/whitepaper-variant") {
                    let payload = Data(##"{"status":"queued","variantId":"wpv_280_1","cached":false,"report":{"id":"wp/280","userId":"u1","actionItemId":"act_280","query":"Grid Batteries","title":"Grid Batteries","abstract":"Summary","markdown":"","sources":[],"assets":[],"style":"consulting","engine":"byos-source-ingest","status":"completed","stageLabel":"Ready","progressPercent":100,"wordCount":400,"estimatedReadMinutes":2,"originKind":"user_sources","whitePaperVariantStatus":"queued","whitePaperVariantProgress":10,"whitePaperVariantStage":"Outlining report","whitePaperActiveVariantId":"wpv_280_1","createdAt":"2026-12-15T10:00:00Z","updatedAt":"2026-12-15T10:01:00Z"}}"##.utf8)
                    let resp = HTTPURLResponse(url: url, statusCode: 202, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: payload)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                if method == "GET" && url.path.contains("/whitepaper-variant/") {
                    let payload = Data(##"{"variant":{"id":"wpv/1","title":"Unit Economics Edition","subtitle":"Q4 Analysis","abstract":"Detailed margin model.","style":"consulting","editorialVoice":"analyst","visualThemeId":"executive_summary","visualThemeName":"Executive Summary","lengthPreset":"comprehensive","wordCount":3900,"estimatedReadMinutes":18,"markdownAssetId":"md_wpv_1","createdAt":"2026-12-15T10:05:00Z"},"markdown":"# Unit Economics Edition\n\nDetailed findings.","html":"<article><h1>Unit Economics Edition</h1></article>"}"##.utf8)
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: payload)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                if method == "POST" && url.path.hasSuffix("/enrich-research") {
                    let payload = Data(##"{"status":"running","report":{"id":"wp/280","userId":"u1","actionItemId":"act_280","query":"Grid Batteries","title":"Grid Batteries","abstract":"Summary","markdown":"","sources":[],"assets":[],"style":"consulting","engine":"byos-source-ingest","status":"completed","stageLabel":"Ready","progressPercent":100,"wordCount":400,"estimatedReadMinutes":2,"originKind":"hybrid","enrichStatus":"running","enrichStage":"Searching latest benchmarks","createdAt":"2026-12-15T10:00:00Z","updatedAt":"2026-12-15T10:02:00Z"}}"##.utf8)
                    let resp = HTTPURLResponse(url: url, statusCode: 202, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: payload)
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                let notFound = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                client?.urlProtocol(self, didReceive: notFound, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(#"{"error":"Not found"}"#.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        V280StubProtocol.reset()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [V280StubProtocol.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok", sandboxMode: false),
            session: URLSession(configuration: cfg),
            maxGetRetries: 2,
            baseRetryDelayNanos: 0
        )

        func parseJSON(_ raw: String) throws -> [String: Any] {
            let parsed = try JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
            return try #require(parsed)
        }

        // 1. generateWhitePaperVariant
        let generated = try await client.generateWhitePaperVariant(
            reportId: "wp/280",
            style: "consulting",
            editorialVoice: "analyst",
            visualThemeId: "executive_summary",
            lengthPreset: "comprehensive",
            instructions: "  Focus on unit economics  ",
            forceRegenerate: true
        )
        #expect(generated.status == "queued")
        #expect(generated.variantId == "wpv_280_1")
        #expect(generated.cached == false)
        #expect(generated.report.id == "wp/280")
        #expect(generated.report.isWhitePaperVariantRunning == true)
        #expect(V280StubProtocol.records[0].method == "POST")
        #expect(V280StubProtocol.records[0].pathAndQuery == "/api/research/reports/wp%2F280/whitepaper-variant")
        let genBody = try parseJSON(V280StubProtocol.records[0].body)
        #expect(genBody["style"] as? String == "consulting")
        #expect(genBody["editorialVoice"] as? String == "analyst")
        #expect(genBody["visualThemeId"] as? String == "executive_summary")
        #expect(genBody["lengthPreset"] as? String == "comprehensive")
        #expect(genBody["instructions"] as? String == "Focus on unit economics")
        #expect(genBody["forceRegenerate"] as? Bool == true)

        // 2. fetchWhitePaperVariantContent (verifying path encoding and transient 503 GET retry)
        V280StubProtocol.failNextVariantFetchWith503 = true
        let content = try await client.fetchWhitePaperVariantContent(
            reportId: "wp/280",
            variantId: "wpv/1"
        )
        #expect(content.variant.id == "wpv/1")
        #expect(content.variant.wordCount == 3900)
        #expect(content.markdown.contains("# Unit Economics Edition"))
        #expect(content.html?.contains("<article>") == true)
        #expect(V280StubProtocol.records[1].method == "GET")
        #expect(V280StubProtocol.records[1].pathAndQuery == "/api/research/reports/wp%2F280/whitepaper-variant/wpv%2F1")
        #expect(V280StubProtocol.records[2].pathAndQuery == "/api/research/reports/wp%2F280/whitepaper-variant/wpv%2F1")

        // 3. enrichProjectWithWebResearch (with instructions and with nil/whitespace instructions)
        let enriched = try await client.enrichProjectWithWebResearch(
            reportId: "wp/280",
            instructions: "Cross-check 2026 benchmarks"
        )
        #expect(enriched.status == "running")
        #expect(enriched.report.isEnrichingResearch == true)
        #expect(enriched.report.effectiveOriginKind == .hybrid)
        #expect(V280StubProtocol.records[3].method == "POST")
        #expect(V280StubProtocol.records[3].pathAndQuery == "/api/research/reports/wp%2F280/enrich-research")
        let enrichBody = try parseJSON(V280StubProtocol.records[3].body)
        #expect(enrichBody["instructions"] as? String == "Cross-check 2026 benchmarks")

        let enrichedDefault = try await client.enrichProjectWithWebResearch(
            reportId: "wp/280",
            instructions: "   "
        )
        #expect(enrichedDefault.status == "running")
        let enrichDefaultBody = try parseJSON(V280StubProtocol.records[4].body)
        #expect(enrichDefaultBody["instructions"] == nil)
    }

    // MARK: - Lift-Up 2.1.0 Security, Reliability, Usability & Functionality Tests

    @Test("SEC-1: ResearchMarkdownHTMLConverter sanitizes active SVGs, validates data URI mimeTypes, and emits strict CSP")
    func liftUpSec1SVGSanitizationMimeTypeAndCSP() {
        let hostileSVG = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 120 60">
          <script>alert(1)</script>
          <scr<script>x</script>ipt>alert(2)</scr</script>ipt>
          <foreignObject width="100" height="50"><body xmlns="http://www.w3.org/1999/xhtml"><img src="x" onerror="alert(3)"/></body></foreignObject>
          <iframe src="https://evil.example"></iframe>
          <object data="https://evil.example/a"></object>
          <embed src="https://evil.example/b"/>
          <rect onload="fetch('https://evil.example')" onclick='alert(4)' onmouseover=alert(5) width="100" height="40" fill="url(#safeGrad)"/>
          <a xlink:href="javascript:alert(6)"><text>click</text></a>
          <a href="&#106;avascript:alert(7)"><text>enc</text></a>
          <image href="https://evil.example/pixel.png" width="10" height="10"/>
          <image href="data:text/html,<script>alert(8)</script>"/>
          <use href="#safeGrad"/>
          <image href="data:image/png;base64,iVBORw0="/>
        </svg>
        """
        let cleanSVG = ResearchMarkdownHTMLConverter.sanitizeSVG(hostileSVG)
        #expect(!cleanSVG.lowercased().contains("<script"))
        #expect(!cleanSVG.lowercased().contains("<foreignobject"))
        #expect(!cleanSVG.lowercased().contains("<iframe"))
        #expect(!cleanSVG.lowercased().contains("<object"))
        #expect(!cleanSVG.lowercased().contains("<embed"))
        #expect(!cleanSVG.lowercased().contains("onload="))
        #expect(!cleanSVG.lowercased().contains("onclick="))
        #expect(!cleanSVG.lowercased().contains("onmouseover="))
        #expect(!cleanSVG.lowercased().contains("javascript:"))
        #expect(!cleanSVG.lowercased().contains("https://evil.example"))
        #expect(!cleanSVG.lowercased().contains("data:text/html"))
        #expect(cleanSVG.contains("xmlns=\"http://www.w3.org/2000/svg\""))
        #expect(cleanSVG.contains("fill=\"url(#safeGrad)\""))
        #expect(cleanSVG.contains("href=\"#safeGrad\""))
        #expect(cleanSVG.contains("href=\"data:image/png;base64,iVBORw0=\""))

        // Hardened SVG sanitizer: envelope trimming, SMIL/meta/link/base removal, #fragment CSS url() allowlist, non-SVG fail-closed.
        let smuggledSVG = """
        <!DOCTYPE svg [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>
        <meta http-equiv="refresh" content="0;url=https://evil.example"/>
        <svg xmlns="http://www.w3.org/2000/svg" xml:base="https://evil.example/">
          <style>
            @import"https://evil.example/a.css";
            .a { fill: url(#safe-grad_1); stroke: url('#clip.2'); background: url(file:///etc/passwd); }
            .b { filter: url(\\68ttps://evil.example/f.svg#x); mask: url(ftp://evil.example/m); }
          </style>
          <meta name="x" content="y"/>
          <link rel="stylesheet" href="https://evil.example/x.css"/>
          <base href="https://evil.example/"/>
          <animate attributeName="href" to="javascript:alert(9)"/>
          <set attributeName="onmouseover" to="alert(10)"/>
          <animateTransform attributeName="transform" type="rotate"/>
          <rect width="10" height="10" fill="url(#safe-grad_1)"/>
        </svg>
        <script>alert(11)</script>
        """
        let hardened = ResearchMarkdownHTMLConverter.sanitizeSVG(smuggledSVG)
        #expect(hardened.hasPrefix("<svg"))
        #expect(hardened.hasSuffix("</svg>"))
        #expect(!hardened.lowercased().contains("doctype"))
        #expect(!hardened.lowercased().contains("<meta"))
        #expect(!hardened.lowercased().contains("<link"))
        #expect(!hardened.lowercased().contains("<base"))
        #expect(!hardened.lowercased().contains("<animate"))
        #expect(!hardened.lowercased().contains("<set"))
        #expect(!hardened.lowercased().contains("<script"))
        #expect(!hardened.lowercased().contains("xml:base"))
        #expect(!hardened.lowercased().contains("@import"))
        #expect(!hardened.lowercased().contains("file:///etc/passwd"))
        #expect(!hardened.lowercased().contains("evil.example"))
        #expect(hardened.contains("url(#safe-grad_1)"))
        #expect(hardened.contains("url('#clip.2')"))
        #expect(hardened.contains("background: none"))

        // Negative control: non-SVG HTML input fails closed to empty string.
        #expect(ResearchMarkdownHTMLConverter.sanitizeSVG("<img src=\"x\" onerror=\"alert(1)\"/>").isEmpty)
        #expect(ResearchMarkdownHTMLConverter.sanitizeSVG("<svg>unclosed").isEmpty)

        // Red-team envelope breakouts: sibling HTML, self-closing <svg/>, commented <svg>, nested <svg>.
        let sibling = ResearchMarkdownHTMLConverter.sanitizeSVG("<svg><rect width=\"5\"/></svg><h1>Smuggled</h1><svg></svg>")
        #expect(!sibling.contains("Smuggled"))
        #expect(sibling == "<svg><rect width=\"5\"/></svg>")

        let selfClosing = ResearchMarkdownHTMLConverter.sanitizeSVG("<svg/><h1>Smuggled</h1></svg>")
        #expect(selfClosing == "<svg/>")
        #expect(!selfClosing.contains("Smuggled"))

        #expect(ResearchMarkdownHTMLConverter.sanitizeSVG("<!-- <svg> --><img src=x onerror=alert(1)><!-- </svg> -->").isEmpty)

        let nested = ResearchMarkdownHTMLConverter.sanitizeSVG("<svg><svg width=\"10\"><rect width=\"5\"/></svg></svg>")
        #expect(nested == "<svg><svg width=\"10\"><rect width=\"5\"/></svg></svg>")

        // Red-team cross-pass reassembly, deep nesting, zero-whitespace attributes, and quote-eating.
        let reassembly = ResearchMarkdownHTMLConverter.sanitizeSVG("""
        <svg>
          <@import;script>alert(1)</@import;script>
          <rect on@import;load="alert(1)" width="100"onload="alert(2)"/>
          <a id="x"href="javascript:alert(3)"><text>x</text></a>
          <a href="#ok"><se<se<se<se<se<set>t>t>t>t>t attributeName="href" to="javascript:alert(4)"/></a>
          <animateColor attributeName="fill" to="red"/>
          <discard begin="0s"/>
          <img src="https://evil.example/p.png"/>
          <rect data-a=' src=x' data-b='onload="alert(5)" x='/>
        </svg>
        """)
        #expect(!reassembly.lowercased().contains("<script"))
        #expect(!reassembly.lowercased().contains("<set"))
        #expect(!reassembly.lowercased().contains("<animatecolor"))
        #expect(!reassembly.lowercased().contains("<discard"))
        #expect(!reassembly.lowercased().contains("<img"))
        #expect(!reassembly.lowercased().contains(" onload="))
        #expect(!reassembly.lowercased().contains("on@import"))
        #expect(!reassembly.lowercased().contains("alert(2)"))
        #expect(!reassembly.lowercased().contains("alert(3)"))
        #expect(!reassembly.lowercased().contains("alert(4)"))
        #expect(!reassembly.lowercased().contains("javascript:"))
        #expect(!reassembly.lowercased().contains("evil.example"))
        #expect(reassembly.contains("<rect width=\"100\"/>"))
        #expect(reassembly.contains("<a id=\"x\"><text>x</text></a>"))
        #expect(reassembly.contains("<a href=\"#ok\"></a>"))
        #expect(reassembly.contains("data-a=\" src=x\""))
        #expect(reassembly.contains("data-b=\"onload=&quot;alert(5)&quot; x=\""))

        // Red-team CSS/entity/escape/unclosed url()/image-set()/@import/style-breakout bypasses.
        let cssBypass = ResearchMarkdownHTMLConverter.sanitizeSVG("""
        <svg>
          <style>
            &#64;import 'https://evil.example/e1.css';
            @\\69mport "data:text/css;base64,YWJj";
            @im\\port "https://evil.example/e2.css";
            .c1 { background: \\75rl(https://evil.example/e3); fill: ur\\l(https://evil.example/e4); }
            .c2 { background-image: image-set('https://evil.example/e5.png' 1x); mask: -webkit-image-set('data:image/svg+xml,<svg/>' 1x); }
            &lt;/style&gt;&lt;script&gt;alert(6)&lt;/script&gt;
          </style>
          <rect style="background: &#117;rl(https://evil.example/e6)"/>
          <rect fill="url&#40;file:///etc/passwd&#41;"/>
          <rect style="background: url(data:image/svg+xml;base64,PHN2ZyBvbmxvYWQ9YWxlcnQoMSk+"/>
        </svg>
        """)
        #expect(!cssBypass.lowercased().contains("evil.example"))
        #expect(!cssBypass.lowercased().contains("@import"))
        #expect(!cssBypass.lowercased().contains("image-set"))
        #expect(!cssBypass.lowercased().contains("file:///etc/passwd"))
        #expect(!cssBypass.lowercased().contains("data:image/svg+xml"))
        #expect(!cssBypass.lowercased().contains("<script"))
        #expect(!cssBypass.lowercased().contains("</style><script"))
        #expect(cssBypass.contains("fill=\"none\""))

        // Red-team r2 tokenizer differentials: dummy unmatched-quote attribute names, </svg foo> end-tag attrs,
        // unquoted quote-containing values, and double-entity-encoded href bypass.
        let dummyQuoteScript = ResearchMarkdownHTMLConverter.sanitizeSVG("<svg><script x'>alert(1)</script y\"></svg>")
        #expect(dummyQuoteScript == "<svg></svg>")

        let dummyQuoteSet = ResearchMarkdownHTMLConverter.sanitizeSVG(
            "<svg><rect width=\"100\" height=\"100\"><set x' attributeName=\"onmouseover\" to=\"alert(1)\"/></rect></svg>"
        )
        #expect(!dummyQuoteSet.lowercased().contains("<set"))
        #expect(!dummyQuoteSet.lowercased().contains("alert(1)"))

        let dummyQuoteStyle = ResearchMarkdownHTMLConverter.sanitizeSVG(
            "<svg><style x'>@import \"https://evil.example/a.css\"; .a { background: url(file:///etc/passwd); }</style y\"></svg>"
        )
        #expect(!dummyQuoteStyle.lowercased().contains("@import"))
        #expect(!dummyQuoteStyle.lowercased().contains("evil.example"))
        #expect(!dummyQuoteStyle.lowercased().contains("file:///etc/passwd"))
        #expect(dummyQuoteStyle.contains("background: none"))

        let endTagAttrBreakout = ResearchMarkdownHTMLConverter.sanitizeSVG(
            "<svg><rect width=\"5\"/></svg foo><div style=\"position:fixed\">Smuggled</div></svg>"
        )
        #expect(endTagAttrBreakout == "<svg><rect width=\"5\"/></svg>")

        let doubleEncodedHref = ResearchMarkdownHTMLConverter.sanitizeSVG(
            "<svg><image href=\"&amp;#35;/../../etc/passwd\"/></svg>"
        )
        #expect(!doubleEncodedHref.lowercased().contains("href="))
        #expect(!doubleEncodedHref.lowercased().contains("etc/passwd"))

        let report = WhitePaperReport(
            id: "wp_sec1",
            actionItemId: "act_sec1",
            query: "Security check",
            title: "Security Check",
            abstract: "Abstract",
            markdown: """
            ## Figures

            ![Chart](assets/chart.svg)

            ![Bad Mime](assets/bad.png)

            ![Good Mime](assets/good.png)
            """,
            sources: [],
            assets: [
                WhitePaperAsset(id: "cover", kind: .cover, title: "Cover", caption: "Cover", fileName: "cover.png", mimeType: "image/png"),
                WhitePaperAsset(id: "fig1", kind: .chart, figureNumber: 1, title: "Chart", caption: "Chart", fileName: "chart.svg", mimeType: "image/svg+xml"),
                WhitePaperAsset(id: "fig2", kind: .photo, figureNumber: 2, title: "Bad", caption: "Bad", fileName: "bad.png", mimeType: "image/png"),
                WhitePaperAsset(id: "fig3", kind: .photo, figureNumber: 3, title: "Good", caption: "Good", fileName: "good.png", mimeType: "image/png"),
            ],
            style: .consulting,
            status: .completed,
            stageLabel: "Ready",
            progressPercent: 100,
            wordCount: 50,
            estimatedReadMinutes: 1
        )

        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47])
        let html = ResearchMarkdownHTMLConverter.buildWhitePaperPrintableHTML(
            report: report,
            assetsByFileName: [
                "cover.png": WhitePaperAssetPayload(mimeType: #"image/png" onerror="alert(9)"#, data: pngBytes),
                "chart.svg": WhitePaperAssetPayload(mimeType: "image/svg+xml; charset=utf-8", data: Data(hostileSVG.utf8)),
                "bad.png": WhitePaperAssetPayload(mimeType: #"image/png" onerror="alert(10)"#, data: pngBytes),
                "good.png": WhitePaperAssetPayload(mimeType: "IMAGE/PNG; charset=binary", data: pngBytes),
            ]
        )

        #expect(html.contains(#"<meta http-equiv="Content-Security-Policy" content="default-src 'none'; img-src data:; style-src 'unsafe-inline';" />"#))
        #expect(!html.contains("<script"))
        #expect(!html.contains("onerror="))
        #expect(!html.contains("onload="))
        #expect(!html.contains("<div class=\"cover-hero-wrap\">"))
        #expect(!html.contains("<img class=\"cover-hero\""))
        #expect(html.contains("<div class=\"svg-frame\"><svg"))
        #expect(html.contains("data:image/png;base64,\(pngBytes.base64EncodedString())"))

        let briefHTML = ResearchMarkdownHTMLConverter.buildPrintableHTML(
            title: "Brief",
            condensed: "Summary",
            detailed: "Body",
            sources: nil
        )
        #expect(briefHTML.contains("Content-Security-Policy"))
    }

    @Test("USE-3: ResearchMarkdownHTMLConverter preserves link hrefs, handles nested 4-backtick fences, and renders H5/H6")
    func liftUpUse3LinkHrefNestedFencesAndH5H6() {
        let inline1 = ResearchMarkdownHTMLConverter.renderInline(
            "See [Python init](https://docs.python.org/3/reference/datamodel.html#object.__init__) and [ref](https://example.com/v1/[2]/a*b*c/~~old~~) [1]."
        )
        #expect(inline1.contains(#"href="https://docs.python.org/3/reference/datamodel.html#object.__init__""#))
        #expect(!inline1.contains("object.<strong>init</strong>"))
        #expect(inline1.contains(#"href="https://example.com/v1/[2]/a*b*c/~~old~~""#))
        #expect(inline1.contains(#"<sup class="cite">[1]</sup>"#))

        let inlineLabelFormatting = ResearchMarkdownHTMLConverter.renderInline(
            "[**Bold** and `__init__`](https://docs.python.org/3/reference/datamodel.html#object.__init__)"
        )
        #expect(inlineLabelFormatting == #"<a href="https://docs.python.org/3/reference/datamodel.html#object.__init__"><strong>Bold</strong> and <code>__init__</code></a>"#)

        let md = """
        ##### Appendix Note

        ###### Fine Print

        ````markdown
        ```swift
        let x = 42
        ```
        ````

        After fence.
        """
        let rendered = ResearchMarkdownHTMLConverter.renderMarkdownBlocks(md)
        #expect(rendered.contains("<h5>Appendix Note</h5>"))
        #expect(rendered.contains("<h6>Fine Print</h6>"))
        let preCount = rendered.components(separatedBy: "<pre><code>").count - 1
        #expect(preCount == 1)
        #expect(rendered.contains("<pre><code>```swift\nlet x = 42\n```</code></pre>"))
        #expect(rendered.contains("<p>After fence.</p>"))
    }

    @Test("SEC-5: MeekerAPIClient enforces HTTPS/WSS for remote URLs, allows loopback HTTP, and sanitizes Workspace tokens")
    func liftUpSec5HTTPSEnforcementAndTokenSanitization() async throws {
        // Remote cleartext HTTP and non-HTTP schemes must be rejected.
        for badURL in [
            "http://api.example.com",
            "http://localhost.evil.com:8080",
            "ws://api.example.com",
            "ftp://example.com",
            "",
        ] {
            let client = MeekerAPIClient(
                settings: CloudSettings(serverURL: badURL, firebaseIdToken: "secret_jwt", googleAccessToken: "ya29.valid-secret-token")
            )
            await #expect(throws: MeekerAPIError.self) {
                _ = try await client.fetchConfig()
            }
            #expect(throws: MeekerAPIError.self) {
                _ = try client.makeLiveWebSocketRequest()
            }
        }

        // Loopback cleartext URLs remain allowed for local dev.
        for localURL in ["http://127.0.0.1:8080", "http://localhost:8080", "http://[::1]:8080"] {
            let client = MeekerAPIClient(settings: CloudSettings(serverURL: localURL, firebaseIdToken: "tok"))
            let wsReq = try client.makeLiveWebSocketRequest()
            #expect(wsReq.url?.scheme == "ws")
        }

        // Placeholder ("sandbox") and short tokens must be omitted from headers and all 6 Workspace POST payloads.
        final class Sec5StubProtocol: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) static var headers: [[String: String]] = []
            nonisolated(unsafe) static var bodies: [String] = []

            static func reset() {
                lock.lock()
                defer { lock.unlock() }
                headers = []
                bodies = []
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let url = request.url!
                var bodyData = request.httpBody ?? Data()
                if bodyData.isEmpty, let stream = request.httpBodyStream {
                    stream.open()
                    let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 4096)
                    defer { buf.deallocate(); stream.close() }
                    while stream.hasBytesAvailable {
                        let read = stream.read(buf, maxLength: 4096)
                        if read > 0 { bodyData.append(buf, count: read) } else { break }
                    }
                }
                Self.lock.lock()
                Self.headers.append(request.allHTTPHeaderFields ?? [:])
                Self.bodies.append(String(data: bodyData, encoding: .utf8) ?? "")
                Self.lock.unlock()

                let sampleReport = WhitePaperReport(
                    id: "wp_1",
                    userId: "u1",
                    actionItemId: "act_1",
                    query: "Q",
                    title: "T",
                    abstract: "A",
                    markdown: "M",
                    sources: [],
                    assets: [],
                    style: .editorial,
                    status: .completed,
                    stageLabel: "Ready",
                    progressPercent: 100,
                    wordCount: 10,
                    estimatedReadMinutes: 1
                )
                let sampleItem = ActionItem(
                    id: "act_1",
                    userId: "u1",
                    sessionId: "s1",
                    kind: .searchQuery,
                    title: "Q",
                    status: .completed
                )
                let enc = JSONEncoder()
                let payloadData: Data
                if url.path.hasSuffix("/google-doc") {
                    struct DocEnv: Encodable {
                        let ok = true
                        let report: WhitePaperReport
                        let googleDocId = "doc1"
                        let googleDocUrl = "https://docs.google.com/document/d/doc1"
                    }
                    payloadData = (try? enc.encode(DocEnv(report: sampleReport))) ?? Data()
                } else if url.path == "/api/research/google-sheet" {
                    struct SheetEnv: Encodable {
                        let item: ActionItem
                        let report: WhitePaperReport
                    }
                    payloadData = (try? enc.encode(SheetEnv(item: sampleItem, report: sampleReport))) ?? Data()
                } else {
                    struct ReportEnv: Encodable { let report: WhitePaperReport }
                    payloadData = (try? enc.encode(ReportEnv(report: sampleReport))) ?? Data()
                }
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: payloadData)
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        Sec5StubProtocol.reset()
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [Sec5StubProtocol.self]
        let sandboxClient = MeekerAPIClient(
            settings: CloudSettings(
                serverURL: "https://meeker.example.run.app",
                userId: "u1",
                firebaseIdToken: "fb_tok",
                googleAccessToken: "sandbox"
            ),
            session: URLSession(configuration: cfg)
        )
        let wsSandbox = try sandboxClient.makeLiveWebSocketRequest()
        #expect(wsSandbox.value(forHTTPHeaderField: "X-Meeker-Workspace-Token") == nil)

        _ = try await sandboxClient.exportWhitePaperToGoogleDocs(reportId: "wp_1")
        _ = try await sandboxClient.startWhitePaperGoogleSlides(reportId: "wp_1")
        _ = try await sandboxClient.startWhitePaperGoogleSheet(reportId: "wp_1")
        _ = try await sandboxClient.startStandaloneGoogleSheet(query: "EV sales")
        _ = try await sandboxClient.refineWhitePaperGoogleSlides(reportId: "wp_1", instructions: "tighten")
        _ = try await sandboxClient.refineWhitePaperGoogleSheet(reportId: "wp_1", instructions: "add totals")

        #expect(Sec5StubProtocol.headers.count == 6)
        for hdrs in Sec5StubProtocol.headers {
            #expect(hdrs["X-Meeker-Workspace-Token"] == nil)
        }
        for rawBody in Sec5StubProtocol.bodies {
            let obj = try #require(try JSONSerialization.jsonObject(with: Data(rawBody.utf8)) as? [String: Any])
            #expect(obj["accessToken"] == nil)
        }

        // Valid OAuth token (>= 10 chars, non-sandbox) IS forwarded on headers and Workspace JSON payloads.
        Sec5StubProtocol.reset()
        let validClient = MeekerAPIClient(
            settings: CloudSettings(
                serverURL: "https://meeker.example.run.app",
                userId: "u1",
                firebaseIdToken: "fb_tok",
                googleAccessToken: "ya29.valid-oauth-token"
            ),
            session: URLSession(configuration: cfg)
        )
        _ = try await validClient.exportWhitePaperToGoogleDocs(reportId: "wp_1")
        #expect(Sec5StubProtocol.headers.first?["X-Meeker-Workspace-Token"] == "ya29.valid-oauth-token")
        let validBody = try #require(try JSONSerialization.jsonObject(with: Data((Sec5StubProtocol.bodies.first ?? "").utf8)) as? [String: Any])
        #expect(validBody["accessToken"] as? String == "ya29.valid-oauth-token")
    }

    @Test("REL-4: MeekerAPIClient cancels retry backoff cleanly, retries binary GETs with 429 handling, and streams video with range integrity")
    func liftUpRel4RetryCancellationBinaryGetsAndStreamingVideo() async throws {
        // 1. Cancelled GET retry aborts during backoff with CancellationError without issuing attempt #2.
        final class CancelBackoffStubProtocol: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) static var requestCount = 0

            static func reset() {
                lock.lock(); defer { lock.unlock() }
                requestCount = 0
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                Self.lock.lock()
                Self.requestCount += 1
                Self.lock.unlock()
                let resp = HTTPURLResponse(url: request.url!, statusCode: 503, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(#"{"error":"transient"}"#.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        CancelBackoffStubProtocol.reset()
        let cancelCfg = URLSessionConfiguration.ephemeral
        cancelCfg.protocolClasses = [CancelBackoffStubProtocol.self]
        let slowRetryClient = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok"),
            session: URLSession(configuration: cancelCfg),
            maxGetRetries: 3,
            baseRetryDelayNanos: 5_000_000_000 // 5s backoff so cancellation happens during sleep
        )

        let fetchTask = Task {
            try await slowRetryClient.fetchConfig()
        }
        // Wait briefly for request 1 to hit the stub and enter retry backoff sleep.
        for _ in 0..<40 {
            if CancelBackoffStubProtocol.requestCount >= 1 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        #expect(CancelBackoffStubProtocol.requestCount == 1)
        fetchTask.cancel()
        do {
            _ = try await fetchTask.value
            Issue.record("Expected CancellationError")
        } catch is CancellationError {
            // Expected!
        } catch {
            Issue.record("Expected CancellationError, got \(error)")
        }
        #expect(CancelBackoffStubProtocol.requestCount == 1)

        // 2. All 5 binary GET endpoints retry 503, surface 429 .rateLimited, and sanitize Content-Disposition filenames.
        final class BinaryRetryStubProtocol: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) static var force429 = false
            nonisolated(unsafe) static var attemptsByPath: [String: Int] = [:]

            static func reset(force429: Bool) {
                lock.lock(); defer { lock.unlock() }
                self.force429 = force429
                self.attemptsByPath = [:]
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let url = request.url!
                Self.lock.lock()
                let is429 = Self.force429
                let attempt = (Self.attemptsByPath[url.path] ?? 0) + 1
                Self.attemptsByPath[url.path] = attempt
                Self.lock.unlock()

                if is429 {
                    let resp = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "42", "Content-Type": "application/json"])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: Data(#"{"error":"Slow down"}"#.utf8))
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                if attempt == 1 {
                    let resp = HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: Data(#"{"error":"Try again"}"#.utf8))
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                var headers: [String: String] = ["Content-Type": "application/octet-stream"]
                if url.path.hasSuffix("/audio/download") {
                    headers["Content-Type"] = "audio/mp4"
                    headers["Content-Disposition"] = #"attachment; filename="../../dir\audio-track.m4a""#
                } else if url.path.hasSuffix("/infographic/image") {
                    headers["Content-Type"] = "image/png; charset=binary"
                }
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: headers)!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data([0x01, 0x02, 0x03, 0x04]))
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        let binCfg = URLSessionConfiguration.ephemeral
        binCfg.protocolClasses = [BinaryRetryStubProtocol.self]
        let binClient = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok"),
            session: URLSession(configuration: binCfg),
            maxGetRetries: 2,
            baseRetryDelayNanos: 0
        )

        BinaryRetryStubProtocol.reset(force429: false)
        let asset = try await binClient.fetchWhitePaperAssetData(reportId: "r1", assetId: "a1")
        #expect(asset.data == Data([0x01, 0x02, 0x03, 0x04]))
        let zip = try await binClient.downloadWhitePaperBundleZip(reportId: "r1", style: .editorial)
        #expect(zip.count == 4)
        let info = try await binClient.fetchWhitePaperInfographicImage(reportId: "r1")
        #expect(info.mimeType == "image/png")
        let thumb = try await binClient.fetchWhitePaperVideoThumbnail(reportId: "r1")
        #expect(thumb.count == 4)
        let audio = try await binClient.downloadWhitePaperFullAudio(reportId: "r1")
        #expect(audio.data.count == 4)
        #expect(!audio.fileName.contains("/"))
        #expect(!audio.fileName.contains("\\"))
        #expect(!audio.fileName.contains(".."))
        #expect(!audio.fileName.contains("\r"))
        #expect(!audio.fileName.contains("\n"))
        #expect(audio.fileName == "audio-track.m4a")

        BinaryRetryStubProtocol.reset(force429: true)
        do {
            _ = try await binClient.fetchWhitePaperAssetData(reportId: "r1", assetId: "a1")
            Issue.record("Expected rateLimited error")
        } catch let MeekerAPIError.rateLimited(retryAfterSeconds: secs, message: _) {
            #expect(secs == 42)
        }
        do {
            _ = try await binClient.downloadWhitePaperBundleZip(reportId: "r1", style: .editorial)
            Issue.record("Expected rateLimited error")
        } catch let MeekerAPIError.rateLimited(retryAfterSeconds: secs, message: _) {
            #expect(secs == 42)
        }
        do {
            _ = try await binClient.downloadWhitePaperFullAudio(reportId: "r1")
            Issue.record("Expected rateLimited error")
        } catch let MeekerAPIError.rateLimited(retryAfterSeconds: secs, message: _) {
            #expect(secs == 42)
        }

        // Filename traversal & control-char sanitization edge cases.
        #expect(MeekerAPIClient.parseContentDispositionFilename(#"attachment; filename="../../..""#, defaultName: "fallback.mp4") == "fallback.mp4")
        #expect(MeekerAPIClient.parseContentDispositionFilename(#"attachment; filename="../../secret/video.mp4""#, defaultName: "fallback.mp4") == "video.mp4")
        #expect(MeekerAPIClient.parseContentDispositionFilename("attachment; filename=\"../../dir\\bad\r\nname.m4a\"", defaultName: "fallback.m4a") == "badname.m4a")

        // 3. Streaming downloadWhitePaperVideoToFile: sends If-Range, retries transient chunk 503, and throws on stalled Content-Range.
        final class VideoStreamStubProtocol: URLProtocol, @unchecked Sendable {
            enum Mode { case retryChunk2, stalledChunk2 }
            private static let lock = NSLock()
            nonisolated(unsafe) static var mode: Mode = .retryChunk2
            nonisolated(unsafe) static var chunk2Attempts = 0
            nonisolated(unsafe) static var observedIfRanges: [String] = []
            nonisolated(unsafe) static var fullPayload = Data()

            static func configure(mode: Mode, payload: Data) {
                lock.lock(); defer { lock.unlock() }
                self.mode = mode
                self.chunk2Attempts = 0
                self.observedIfRanges = []
                self.fullPayload = payload
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let url = request.url!
                let range = request.value(forHTTPHeaderField: "Range") ?? ""
                let ifRange = request.value(forHTTPHeaderField: "If-Range")

                Self.lock.lock()
                let currentMode = Self.mode
                let payload = Self.fullPayload
                if let ifRange { Self.observedIfRanges.append(ifRange) }
                let isChunk2 = !range.hasPrefix("bytes=0-")
                var attempt = 0
                if isChunk2 {
                    Self.chunk2Attempts += 1
                    attempt = Self.chunk2Attempts
                }
                Self.lock.unlock()

                let chunkSize = 8 * 1024 * 1024
                if !isChunk2 {
                    let end = min(chunkSize - 1, payload.count - 1)
                    let headers = [
                        "Content-Type": "video/mp4",
                        "Content-Range": "bytes 0-\(end)/\(payload.count)",
                        "ETag": "\"etag-video-v1\"",
                        "Content-Disposition": #"attachment; filename="streamed.mp4""#,
                    ]
                    let resp = HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil, headerFields: headers)!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: payload.subdata(in: 0..<(end + 1)))
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                switch currentMode {
                case .retryChunk2:
                    if attempt == 1 {
                        let resp = HTTPURLResponse(url: url, statusCode: 503, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                        client?.urlProtocol(self, didLoad: Data(#"{"error":"transient chunk error"}"#.utf8))
                        client?.urlProtocolDidFinishLoading(self)
                        return
                    }
                    let start = chunkSize
                    let end = payload.count - 1
                    let headers = [
                        "Content-Type": "video/mp4",
                        "Content-Range": "bytes \(start)-\(end)/\(payload.count)",
                        "ETag": "\"etag-video-v1\"",
                    ]
                    let resp = HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil, headerFields: headers)!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: payload.subdata(in: start..<(end + 1)))
                    client?.urlProtocolDidFinishLoading(self)

                case .stalledChunk2:
                    // Return a stalled/repeated range bytes 0-100 instead of advancing past 8 MiB.
                    let headers = [
                        "Content-Type": "video/mp4",
                        "Content-Range": "bytes 0-100/\(payload.count)",
                        "ETag": "\"etag-video-v1\"",
                    ]
                    let resp = HTTPURLResponse(url: url, statusCode: 206, httpVersion: nil, headerFields: headers)!
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    client?.urlProtocol(self, didLoad: payload.subdata(in: 0..<101))
                    client?.urlProtocolDidFinishLoading(self)
                }
            }

            override func stopLoading() {}
        }

        let payloadSize = 8 * 1024 * 1024 + 512
        let videoBytes = Data((0..<payloadSize).map { UInt8(($0 &* 17 &+ 3) & 0xFF) })
        let videoCfg = URLSessionConfiguration.ephemeral
        videoCfg.protocolClasses = [VideoStreamStubProtocol.self]
        let videoClient = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.example.run.app", firebaseIdToken: "tok"),
            session: URLSession(configuration: videoCfg),
            maxGetRetries: 2,
            baseRetryDelayNanos: 0
        )

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("meeker-vid-stream-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let destURL = tmpDir.appendingPathComponent("overview.mp4")

        VideoStreamStubProtocol.configure(mode: .retryChunk2, payload: videoBytes)
        let streamed = try await videoClient.downloadWhitePaperVideoToFile(reportId: "r_vid", destinationURL: destURL)
        #expect(streamed.fileURL == destURL)
        #expect(streamed.fileName == "streamed.mp4")
        #expect(try Data(contentsOf: destURL) == videoBytes)
        #expect(VideoStreamStubProtocol.observedIfRanges == ["\"etag-video-v1\"", "\"etag-video-v1\""])
        #expect(VideoStreamStubProtocol.chunk2Attempts == 2)

        // Stalled range MUST throw rather than silently returning truncated data.
        let badDestURL = tmpDir.appendingPathComponent("stalled.mp4")
        VideoStreamStubProtocol.configure(mode: .stalledChunk2, payload: videoBytes)
        await #expect(throws: MeekerAPIError.self) {
            _ = try await videoClient.downloadWhitePaperVideoToFile(reportId: "r_vid", destinationURL: badDestURL)
        }
        #expect(!FileManager.default.fileExists(atPath: badDestURL.path))
    }

    @Test("REL-3: Firebase token refresh exchanges refresh token, persists under account fence, and aborts on mid-flight switch")
    func liftUpRel3FirebaseTokenRefreshAndAccountFence() async throws {
        final class FirebaseRefreshStubProtocol: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) static var requestCount = 0
            nonisolated(unsafe) static var lastURL: String = ""
            nonisolated(unsafe) static var lastBody: String = ""
            nonisolated(unsafe) static var onRequest: (@Sendable () -> Void)?

            static func reset(onRequest: (@Sendable () -> Void)? = nil) {
                lock.lock(); defer { lock.unlock() }
                self.requestCount = 0
                self.lastURL = ""
                self.lastBody = ""
                self.onRequest = onRequest
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                let url = request.url!
                var bodyData = request.httpBody ?? Data()
                if bodyData.isEmpty, let stream = request.httpBodyStream {
                    stream.open()
                    let buf = UnsafeMutablePointer<UInt8>.allocate(capacity: 1024)
                    defer { buf.deallocate(); stream.close() }
                    while stream.hasBytesAvailable {
                        let read = stream.read(buf, maxLength: 1024)
                        if read > 0 { bodyData.append(buf, count: read) } else { break }
                    }
                }
                Self.lock.lock()
                Self.requestCount += 1
                Self.lastURL = url.absoluteString
                Self.lastBody = String(data: bodyData, encoding: .utf8) ?? ""
                let hook = Self.onRequest
                Self.lock.unlock()

                hook?()

                let json = #"{"id_token":"fresh_id_tok_999","refresh_token":"rotated_refresh_888","expires_in":"3600","user_id":"uid_alpha"}"#
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
                client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(json.utf8))
                client?.urlProtocolDidFinishLoading(self)
            }

            override func stopLoading() {}
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [FirebaseRefreshStubProtocol.self]
        let session = URLSession(configuration: cfg)

        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("meeker-rel3-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let backend = InMemoryTokenBackend()
        let store = SharedStore(directoryURL: tmpDir, tokenStore: backend)

        // 1. Expired Firebase ID token triggers securetoken refresh and persists updated token.
        let expiredISO = DateFormatting.isoString(Date().addingTimeInterval(-600))
        let seeded = store.mutate {
            $0.cloudSettings = CloudSettings(
                serverURL: "https://meeker.example.run.app",
                userId: "uid_alpha",
                firebaseIdToken: "expired_id_tok",
                firebaseRefreshToken: "ref_tok_123+abc",
                firebaseTokenExpiresAtISO: expiredISO,
                firebaseWebApiKey: "AIzaFakeKey123",
                sandboxMode: false
            )
        }
        let accountKey = AccountSession.key(for: seeded.cloudSettings)

        FirebaseRefreshStubProtocol.reset()
        let result = try #require(
            await MeekerAPIClient.clientWithFreshFirebaseToken(
                store: store,
                expectedAccountKey: accountKey,
                session: session
            )
        )
        #expect(result.refreshed == true)
        #expect(result.client.settings.firebaseIdToken == "fresh_id_tok_999")
        #expect(result.client.settings.firebaseRefreshToken == "rotated_refresh_888")
        #expect(FirebaseRefreshStubProtocol.lastURL == "https://securetoken.googleapis.com/v1/token?key=AIzaFakeKey123")
        #expect(FirebaseRefreshStubProtocol.lastBody == "grant_type=refresh_token&refresh_token=ref_tok_123%2Babc")

        let persisted = store.load().cloudSettings
        #expect(persisted.firebaseIdToken == "fresh_id_tok_999")
        #expect(persisted.firebaseRefreshToken == "rotated_refresh_888")
        #expect(!persisted.needsFirebaseTokenRefresh())

        // 2. Subsequent call without forceRefresh skips network round-trip.
        let cached = try #require(
            await MeekerAPIClient.clientWithFreshFirebaseToken(
                store: store,
                expectedAccountKey: accountKey,
                session: session
            )
        )
        #expect(cached.refreshed == false)
        #expect(FirebaseRefreshStubProtocol.requestCount == 1)

        // 3. Mid-flight account switch prevents stale refreshed token from overwriting the new account.
        FirebaseRefreshStubProtocol.reset {
            store.mutate {
                $0.cloudSettings = CloudSettings(
                    serverURL: "https://meeker.example.run.app",
                    userId: "uid_beta",
                    firebaseIdToken: "beta_id_tok",
                    firebaseRefreshToken: "beta_refresh",
                    firebaseTokenExpiresAtISO: DateFormatting.isoString(Date().addingTimeInterval(3600)),
                    firebaseWebApiKey: "AIzaFakeKey123",
                    sandboxMode: false
                )
            }
        }
        let fenced = await MeekerAPIClient.clientWithFreshFirebaseToken(
            store: store,
            expectedAccountKey: accountKey,
            forceRefresh: true,
            session: session
        )
        #expect(fenced == nil)
        #expect(store.load().cloudSettings.userId == "uid_beta")
        #expect(store.load().cloudSettings.firebaseIdToken == "beta_id_tok")
    }

    @Test("FUNC-1: ReminderMatcher blocks stop-word false positives, missing-list fallback, and destructive ambiguity")
    func liftUpFunc1ReminderMatcherSafetyAndPrecision() {
        let items: [ReminderCandidate] = [
            ReminderCandidate(id: "r1", title: "Prepare deck for board", listName: "Work", isCompleted: false, dueDate: "2026-12-20"),
            ReminderCandidate(id: "r2", title: "Call Maya Monday", listName: "Personal", isCompleted: false, dueDate: "2026-12-18"),
            ReminderCandidate(id: "r3", title: "Call Maya Friday", listName: "Personal", isCompleted: false, dueDate: "2026-12-22"),
            ReminderCandidate(id: "r4", title: "Buy oat milk", listName: "Groceries", isCompleted: false, dueDate: "2026-12-18"),
            ReminderCandidate(id: "r5", title: "Buy oat milk", listName: "Groceries", isCompleted: true, dueDate: "2026-12-10"),
            ReminderCandidate(id: "r6", title: "Dentist", listName: "Personal", isCompleted: false, dueDate: nil),
        ]

        // 1. Stop-word-only overlap ("for") must NEVER match unrelated reminder.
        #expect(ReminderMatcher.bestMatch(in: items, titleQuery: "buy milk for dinner", listName: "Work", preferIncomplete: true, strictness: .standard) == nil)
        #expect(ReminderMatcher.bestMatch(in: [items[0]], titleQuery: "buy milk for dinner", listName: nil, preferIncomplete: true, strictness: .standard) == nil)
        #expect(ReminderMatcher.bestMatch(in: [items[0]], titleQuery: "buy milk for dinner", listName: nil, preferIncomplete: true, strictness: .destructive) == nil)

        // 2. Explicit missing listName must NEVER fall back to all lists.
        #expect(ReminderMatcher.bestMatch(in: items, titleQuery: "Prepare deck for board", listName: "Costco", preferIncomplete: true, strictness: .standard) == nil)
        #expect(ReminderMatcher.bestMatch(in: items, titleQuery: "Dentist", listName: "Costco", preferIncomplete: true, strictness: .destructive) == nil)

        // 3. Today list scopes strictly to ReminderDay.isToday with no fallback when empty.
        let todayMilk = ReminderMatcher.bestMatch(in: items, titleQuery: "oat milk", listName: "Today", preferIncomplete: true, strictness: .destructive, todayYMD: "2026-12-18")
        #expect(todayMilk?.id == "r4")
        #expect(ReminderMatcher.bestMatch(in: items, titleQuery: "Prepare deck for board", listName: "due today", preferIncomplete: true, strictness: .standard, todayYMD: "2026-12-18") == nil)
        #expect(ReminderMatcher.bestMatch(in: [items[0]], titleQuery: "Prepare deck for board", listName: "today's", preferIncomplete: true, strictness: .standard, todayYMD: "2026-12-18") == nil)

        // 4. Ambiguous substring matches return nil in destructive mode.
        #expect(ReminderMatcher.bestMatch(in: items, titleQuery: "call maya", listName: "Personal", preferIncomplete: true, strictness: .destructive) == nil)

        // 5. Exact match and unique substring work smoothly, and preferIncomplete picks open item.
        #expect(ReminderMatcher.bestMatch(in: items, titleQuery: "dentist", listName: nil, preferIncomplete: true, strictness: .destructive)?.id == "r6")
        #expect(ReminderMatcher.bestMatch(in: items, titleQuery: "Buy oat milk", listName: "Groceries", preferIncomplete: true, strictness: .destructive)?.id == "r4")
        #expect(ReminderMatcher.bestMatch(in: items, titleQuery: "call maya monday", listName: "Personal", preferIncomplete: true, strictness: .destructive)?.id == "r2")

        // 6. Token coverage thresholds: 2/2 tokens (1.0) matches destructive; 2/4 tokens (0.5) rejected.
        #expect(ReminderMatcher.bestMatch(in: items, titleQuery: "buy milk", listName: "Groceries", preferIncomplete: true, strictness: .destructive)?.id == "r4")
        #expect(ReminderMatcher.bestMatch(in: items, titleQuery: "buy milk tomorrow morning", listName: "Groceries", preferIncomplete: true, strictness: .destructive) == nil)

        // 7. Ambiguous single-token tie returns nil even in standard mode.
        let tiePool = [
            ReminderCandidate(id: "t1", title: "Renew passport", listName: "Admin", isCompleted: false, dueDate: nil),
            ReminderCandidate(id: "t2", title: "Renew driver license", listName: "Admin", isCompleted: false, dueDate: nil),
        ]
        #expect(ReminderMatcher.bestMatch(in: tiePool, titleQuery: "renew", listName: nil, preferIncomplete: true, strictness: .standard) == nil)
    }

    @Test("SEC-2: ParallaxStoryCache.clearAll synchronously deletes all cached story bundles from disk")
    func liftUpSec2ParallaxStoryCacheClearAll() throws {
        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("meeker-story-clear-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tmpRoot) }
        let cache = ParallaxStoryCache(rootDirectory: tmpRoot, maxDiskBytes: 1024 * 1024)

        _ = try cache.writeParallaxStoryBundle(
            reportId: "rep_1",
            variantId: "v1",
            htmlData: Data("<html>story 1</html>".utf8),
            layers: [("scene_01.png", Data([0x89, 0x50, 0x4E, 0x47]))]
        )
        _ = try cache.writeParallaxStoryBundle(
            reportId: "rep_2",
            variantId: "v2",
            htmlData: Data("<html>story 2</html>".utf8),
            layers: [("scene_02.png", Data([0x89, 0x50, 0x4E, 0x47]))]
        )
        #expect(cache.cachedParallaxStoryIndexURL(reportId: "rep_1", variantId: "v1", expectedLayerFiles: ["scene_01.png"]) != nil)
        #expect(cache.cachedParallaxStoryIndexURL(reportId: "rep_2", variantId: "v2", expectedLayerFiles: ["scene_02.png"]) != nil)

        cache.clearAll()

        #expect(cache.cachedParallaxStoryIndexURL(reportId: "rep_1", variantId: "v1", expectedLayerFiles: ["scene_01.png"]) == nil)
        #expect(cache.cachedParallaxStoryIndexURL(reportId: "rep_2", variantId: "v2", expectedLayerFiles: ["scene_02.png"]) == nil)
        #expect(!FileManager.default.fileExists(atPath: cache.storiesRootDirectory.path))

        // Writing a new bundle after clearAll works cleanly.
        let recreated = try cache.writeParallaxStoryBundle(
            reportId: "rep_3",
            variantId: "v1",
            htmlData: Data("<html>story 3</html>".utf8),
            layers: [("scene_03.png", Data([0x89, 0x50, 0x4E, 0x47]))]
        )
        #expect(FileManager.default.fileExists(atPath: recreated.path))
    }

    @Test("Tufte Evidence style renders warm ivory HTML, omits figure numbers, and resolves across styles/themes")
    func tufteEvidenceStyleRendering() {
        #expect(ReportStyle.allCases.contains(.tufte))
        #expect(ReportStyle.tufte.displayName == "Crispy")
        #expect(ReportStyle.tufte.shortName == "Crispy")
        #expect(ReportStyle.tufte.badgeLabel == "CRISPY")
        #expect(ReportStyle.tufte.accentHex == "#A62C2B")

        let asset = WhitePaperAsset(
            id: "fig-1",
            kind: .chart,
            figureNumber: 1,
            title: "Battery Cost Curve",
            caption: "Pack cost decline, 2015–2025.",
            fileName: "fig-1.svg",
            mimeType: "image/svg+xml"
        )
        let payload = WhitePaperAssetPayload(
            mimeType: "image/svg+xml",
            data: Data("<svg viewBox=\"0 0 100 50\"><line x1=\"0\" y1=\"40\" x2=\"100\" y2=\"10\"/></svg>".utf8)
        )
        let report = WhitePaperReport(
            id: "wp_tufte_1",
            actionItemId: "act_1",
            query: "Grid storage",
            title: "Grid-Scale Storage & Dispatch Economics",
            subtitle: "An empirical analysis, 2014–2025",
            abstract: "Battery storage fell 82%.",
            markdown: "## Dispatch\n\nCosts fell rapidly [1].\n\n![Battery Cost Curve](assets/fig-1.svg)\n*Figure 1: Pack cost decline, 2015–2025.*",
            sources: [GroundingSource(uri: "https://nrel.gov/atb", title: "NREL ATB 2025")],
            assets: [asset],
            style: .tufte
        )
        let html = ResearchMarkdownHTMLConverter.buildWhitePaperPrintableHTML(
            report: report,
            assetsByFileName: ["fig-1.svg": payload],
            style: .tufte
        )
        #expect(html.contains("class=\"tufte-mode\""))
        #expect(html.contains("background: #ffffff;"))
        #expect(!html.contains("#fffff8"))
        #expect(!html.contains("class=\"fig-tag\""))
        #expect(html.contains("Pack cost decline, 2015–2025."))
        #expect(html.contains("1 visual · 1 verified sources"))
    }

    @Test("ReportStyle decodes Crispy aliases and unknown future styles safely, and Crispy variants display as Crispy")
    func reportStyleForwardCompatAndCrispyVariantSubtitle() throws {
        let decoder = JSONDecoder()
        #expect(try decoder.decode(ReportStyle.self, from: Data("\"tufte\"".utf8)) == .tufte)
        #expect(try decoder.decode(ReportStyle.self, from: Data("\"crispy\"".utf8)) == .tufte)
        #expect(try decoder.decode(ReportStyle.self, from: Data("\"tufte_evidence\"".utf8)) == .tufte)
        #expect(try decoder.decode(ReportStyle.self, from: Data("\"future_unknown_style\"".utf8)) == .editorial)

        let mismatchedVariant = WhitePaperVariant(
            id: "wpv_crispy_legacy",
            title: "The Class of 2030",
            abstract: "Summary",
            style: "tufte",
            visualThemeId: "editorial_magazine",
            visualThemeName: "Editorial Magazine",
            lengthPreset: "comprehensive",
            wordCount: 4400,
            estimatedReadMinutes: 20,
            createdAt: "2026-12-23T23:27:41.156Z"
        )
        let report = WhitePaperReport(
            id: "wp_test_crispy",
            actionItemId: "act_test_crispy",
            query: "Class of 2030",
            title: "The Class of 2030",
            abstract: "Summary",
            markdown: "## Intro\n\nBody text.",
            sources: [],
            assets: [],
            style: .tufte,
            whitePaperVariants: [mismatchedVariant],
            whitePaperActiveVariantId: "wpv_crispy_legacy"
        )
        let artifacts = report.unifiedArtifacts()
        #expect(artifacts.count == 1)
        #expect(artifacts[0].kind == .whitePaper)
        #expect(artifacts[0].subtitle == "Crispy · 20 min read")
    }

    @Test("REL-1: parseRetryAfterSeconds and rateLimitError handle delta-seconds, RFC 9110 HTTP-dates, clamping, and JSON fallbacks")
    func liftUpRel1RetryAfterParsingAndRateLimitError() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .gmt
        // Sunday, Dec 13, 2026 10:00:00 GMT
        let fixedNow = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 10, minute: 0, second: 0)))
        // Sunday, Dec 6, 2026 10:00:00 GMT (single-digit day for asctime double-space format)
        let singleDigitDayNow = try #require(cal.date(from: DateComponents(year: 2026, month: 12, day: 6, hour: 10, minute: 0, second: 0)))

        // Integer & fractional delta-seconds (trimming, ceiling, clamped >= 1)
        #expect(MeekerAPIClient.parseRetryAfterSeconds("0", now: fixedNow) == 1)
        #expect(MeekerAPIClient.parseRetryAfterSeconds("-5", now: fixedNow) == 1)
        #expect(MeekerAPIClient.parseRetryAfterSeconds("-0.5", now: fixedNow) == 1)
        #expect(MeekerAPIClient.parseRetryAfterSeconds(" 12 ", now: fixedNow) == 12)
        #expect(MeekerAPIClient.parseRetryAfterSeconds("1.5", now: fixedNow) == 2)
        #expect(MeekerAPIClient.parseRetryAfterSeconds("1.0", now: fixedNow) == 1)
        #expect(MeekerAPIClient.parseRetryAfterSeconds("0.1", now: fixedNow) == 1)

        // RFC 9110 HTTP-date formats: IMF-fixdate, RFC 850, and asctime (1-digit & 2-digit day)
        #expect(MeekerAPIClient.parseRetryAfterSeconds("Sun, 13 Dec 2026 10:00:23 GMT", now: fixedNow) == 23)
        #expect(MeekerAPIClient.parseRetryAfterSeconds("  Sun, 13 Dec 2026 10:00:23 GMT  ", now: fixedNow) == 23)
        #expect(MeekerAPIClient.parseRetryAfterSeconds("Sunday, 13-Dec-26 10:00:23 GMT", now: fixedNow) == 23)
        #expect(MeekerAPIClient.parseRetryAfterSeconds("Sun Dec 13 10:00:23 2026", now: fixedNow) == 23)
        #expect(MeekerAPIClient.parseRetryAfterSeconds("Sun Dec  6 10:00:23 2026", now: singleDigitDayNow) == 23)

        // Past HTTP-date clamps >= 1
        #expect(MeekerAPIClient.parseRetryAfterSeconds("Sun, 13 Dec 2026 09:59:00 GMT", now: fixedNow) == 1)

        // Malformed / blank / non-finite strings return nil
        #expect(MeekerAPIClient.parseRetryAfterSeconds(nil, now: fixedNow) == nil)
        #expect(MeekerAPIClient.parseRetryAfterSeconds("", now: fixedNow) == nil)
        #expect(MeekerAPIClient.parseRetryAfterSeconds("   \t\n ", now: fixedNow) == nil)
        #expect(MeekerAPIClient.parseRetryAfterSeconds("not-a-retry-after", now: fixedNow) == nil)
        #expect(MeekerAPIClient.parseRetryAfterSeconds("12s", now: fixedNow) == nil)
        #expect(MeekerAPIClient.parseRetryAfterSeconds("NaN", now: fixedNow) == nil)
        #expect(MeekerAPIClient.parseRetryAfterSeconds("Infinity", now: fixedNow) == nil)
        #expect(MeekerAPIClient.parseRetryAfterSeconds("Sun, 13 Dec 2026 10:00:23 GMT trailing", now: fixedNow) == nil)

        // rateLimitError fallback chain: malformed header -> JSON retryAfterSeconds -> default 30, ignoring empty/whitespace error strings
        let url = try #require(URL(string: "https://meeker.test/api/test"))
        let malformedWithJSON = MeekerAPIClient.rateLimitError(
            HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "bogus"])!,
            data: Data(#"{"error":"Slow down","retryAfterSeconds":19}"#.utf8),
            now: fixedNow
        )
        if case .rateLimited(let secs, let msg) = malformedWithJSON {
            #expect(secs == 19)
            #expect(msg == "Slow down")
        } else {
            Issue.record("Expected .rateLimited, got \(malformedWithJSON)")
        }

        let malformedNoJSON = MeekerAPIClient.rateLimitError(
            HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "bogus"])!,
            data: Data(),
            now: fixedNow
        )
        if case .rateLimited(let secs, let msg) = malformedNoJSON {
            #expect(secs == 30)
            #expect(msg == "Rate limit exceeded. Retry in 30s.")
        } else {
            Issue.record("Expected .rateLimited, got \(malformedNoJSON)")
        }

        let whitespaceErrorWithFallback = MeekerAPIClient.rateLimitError(
            HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "1.5"])!,
            data: Data(#"{"error":"   \n  ","retryAfterSeconds":0}"#.utf8),
            fallbackMessage: "Custom limit fallback.",
            now: fixedNow
        )
        if case .rateLimited(let secs, let msg) = whitespaceErrorWithFallback {
            #expect(secs == 2)
            #expect(msg == "Custom limit fallback.")
        } else {
            Issue.record("Expected .rateLimited, got \(whitespaceErrorWithFallback)")
        }

        let httpDateError = MeekerAPIClient.rateLimitError(
            HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: ["retry-after": "Sun, 13 Dec 2026 10:00:23 GMT"])!,
            data: Data(#"{"error":""}"#.utf8),
            now: fixedNow
        )
        if case .rateLimited(let secs, let msg) = httpDateError {
            #expect(secs == 23)
            #expect(msg == "Rate limit exceeded. Retry in 23s.")
        } else {
            Issue.record("Expected .rateLimited, got \(httpDateError)")
        }
    }

    @Test("REL-1: streamUserSyncEvents and streamLivePipeline parse 429 rate limits, cap error bodies at 64 KiB, and preserve 401/403/404/200 behavior")
    func liftUpRel1StreamingRateLimitsBoundedErrorBodyAndRegressions() async throws {
        final class StreamRel1StubProtocol: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

            static func setHandler(_ block: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) {
                lock.lock()
                defer { lock.unlock() }
                handler = block
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                Self.lock.lock()
                let fn = Self.handler
                Self.lock.unlock()
                guard let fn else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                    return
                }
                do {
                    let (resp, data) = try fn(request)
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    if !data.isEmpty {
                        client?.urlProtocol(self, didLoad: data)
                    }
                    client?.urlProtocolDidFinishLoading(self)
                } catch {
                    client?.urlProtocol(self, didFailWithError: error)
                }
            }

            override func stopLoading() {}
        }

        // Direct bounded async byte reader check: stops pulling at exactly 64 KiB out of 128 KiB.
        final class CountedByteStream: AsyncSequence, @unchecked Sendable {
            typealias Element = UInt8
            private let totalBytes: Int
            private let lock = NSLock()
            private var consumed = 0

            init(totalBytes: Int) {
                self.totalBytes = totalBytes
            }

            var bytesConsumed: Int {
                lock.lock()
                defer { lock.unlock() }
                return consumed
            }

            fileprivate func recordByte() -> Bool {
                lock.lock()
                defer { lock.unlock() }
                guard consumed < totalBytes else { return false }
                consumed += 1
                return true
            }

            struct Iterator: AsyncIteratorProtocol {
                let owner: CountedByteStream
                mutating func next() async -> UInt8? {
                    guard owner.recordByte() else { return nil }
                    return UInt8(ascii: "x")
                }
            }

            func makeAsyncIterator() -> Iterator {
                Iterator(owner: self)
            }
        }

        let oversizedSequence = CountedByteStream(totalBytes: 128 * 1024)
        let boundedData = try await MeekerAPIClient.readBoundedErrorBody(oversizedSequence)
        #expect(boundedData.count == 64 * 1024)
        #expect(oversizedSequence.bytesConsumed == 64 * 1024)

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [StreamRel1StubProtocol.self]
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.test", userId: "u1", firebaseIdToken: "tok"),
            session: URLSession(configuration: cfg),
            maxGetRetries: 0,
            baseRetryDelayNanos: 0
        )

        // 1a. GET /api/events/stream HTTP 429 without Retry-After defaults to 30s and preserves server JSON message.
        StreamRel1StubProtocol.setHandler { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (resp, Data(#"{"error":"Too many concurrent event streams for this account."}"#.utf8))
        }
        do {
            for try await _ in client.streamUserSyncEvents() {}
            Issue.record("Expected rateLimited error for streamUserSyncEvents without Retry-After")
        } catch let err as MeekerAPIError {
            #expect(err.isRateLimited)
            if case .rateLimited(let secs, let msg) = err {
                #expect(secs == 30)
                #expect(msg == "Too many concurrent event streams for this account.")
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        // 1b. GET /api/events/stream HTTP 429 with Retry-After: 45 honors header and preserves message.
        StreamRel1StubProtocol.setHandler { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 429,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json", "Retry-After": "45"]
            )!
            return (resp, Data(#"{"error":"Too many concurrent event streams for this account."}"#.utf8))
        }
        do {
            for try await _ in client.streamUserSyncEvents() {}
            Issue.record("Expected rateLimited error for streamUserSyncEvents with Retry-After: 45")
        } catch let err as MeekerAPIError {
            #expect(err.isRateLimited)
            if case .rateLimited(let secs, let msg) = err {
                #expect(secs == 45)
                #expect(msg == "Too many concurrent event streams for this account.")
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        // 2a. POST /api/live HTTP 429 with Retry-After: 14 and JSON error/retryAfterSeconds.
        StreamRel1StubProtocol.setHandler { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 429,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json", "Retry-After": "14"]
            )!
            return (resp, Data(#"{"error":"Rate limit exceeded. Retry in 14s.","retryAfterSeconds":14}"#.utf8))
        }
        do {
            for try await _ in client.streamLivePipeline(text: "hello", liveSummary: "", withPlan: false, sessionId: "s1") {}
            Issue.record("Expected rateLimited error for streamLivePipeline")
        } catch let err as MeekerAPIError {
            #expect(err.isRateLimited)
            if case .rateLimited(let secs, let msg) = err {
                #expect(secs == 14)
                #expect(msg == "Rate limit exceeded. Retry in 14s.")
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        // 2b. POST /api/live HTTP 429 with oversized (>64 KiB) JSON body truncates cleanly at 64 KiB and still honors Retry-After.
        let oversizedPayload = Data((#"{"error":""# + String(repeating: "a", count: 72 * 1024) + #""}"#).utf8)
        StreamRel1StubProtocol.setHandler { req in
            let resp = HTTPURLResponse(
                url: req.url!,
                statusCode: 429,
                httpVersion: nil,
                headerFields: ["Content-Type": "application/json", "Retry-After": "14"]
            )!
            return (resp, oversizedPayload)
        }
        do {
            for try await _ in client.streamLivePipeline(text: "hello", liveSummary: "", withPlan: false, sessionId: "s1") {}
            Issue.record("Expected rateLimited error for oversized streamLivePipeline 429")
        } catch let err as MeekerAPIError {
            if case .rateLimited(let secs, let msg) = err {
                #expect(secs == 14)
                #expect(msg == "Rate limit exceeded. Retry in 14s.")
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        // 3a. Non-429 regression checks on streamUserSyncEvents (401 JSON message, 403 empty fallback, 404 non-JSON fallback).
        StreamRel1StubProtocol.setHandler { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (resp, Data(#"{"error":"Firebase token expired"}"#.utf8))
        }
        do {
            for try await _ in client.streamUserSyncEvents() {}
            Issue.record("Expected 401 httpError")
        } catch let err as MeekerAPIError {
            #expect(err.isUnauthorized)
            #expect(!err.isRateLimited)
            if case .httpError(let code, let msg) = err {
                #expect(code == 401)
                #expect(msg == "Firebase token expired")
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        StreamRel1StubProtocol.setHandler { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 403, httpVersion: nil, headerFields: nil)!
            return (resp, Data())
        }
        do {
            for try await _ in client.streamUserSyncEvents() {}
            Issue.record("Expected 403 httpError")
        } catch let err as MeekerAPIError {
            if case .httpError(let code, let msg) = err {
                #expect(code == 403)
                #expect(msg == "Sync event stream rejected")
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        StreamRel1StubProtocol.setHandler { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (resp, Data("Not found".utf8))
        }
        do {
            for try await _ in client.streamUserSyncEvents() {}
            Issue.record("Expected 404 httpError")
        } catch let err as MeekerAPIError {
            if case .httpError(let code, let msg) = err {
                #expect(code == 404)
                #expect(msg == "Sync event stream rejected")
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        // 3b. Non-429 regression checks on streamLivePipeline (401 JSON message, 403 whitespace-only JSON fallback, 404 empty fallback).
        StreamRel1StubProtocol.setHandler { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 401, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (resp, Data(#"{"error":"Session unauthorized"}"#.utf8))
        }
        do {
            for try await _ in client.streamLivePipeline(text: "hi", liveSummary: "", withPlan: false, sessionId: "s1") {}
            Issue.record("Expected 401 httpError")
        } catch let err as MeekerAPIError {
            #expect(err.isUnauthorized)
            if case .httpError(let code, let msg) = err {
                #expect(code == 401)
                #expect(msg == "Session unauthorized")
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        StreamRel1StubProtocol.setHandler { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 403, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            return (resp, Data(#"{"error":"   "}"#.utf8))
        }
        do {
            for try await _ in client.streamLivePipeline(text: "hi", liveSummary: "", withPlan: false, sessionId: "s1") {}
            Issue.record("Expected 403 httpError")
        } catch let err as MeekerAPIError {
            if case .httpError(let code, let msg) = err {
                #expect(code == 403)
                #expect(msg == "Live stream rejected")
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        StreamRel1StubProtocol.setHandler { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (resp, Data())
        }
        do {
            for try await _ in client.streamLivePipeline(text: "hi", liveSummary: "", withPlan: false, sessionId: "s1") {}
            Issue.record("Expected 404 httpError")
        } catch let err as MeekerAPIError {
            if case .httpError(let code, let msg) = err {
                #expect(code == 404)
                #expect(msg == "Live stream rejected")
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        // 4a. Valid HTTP 200 SSE stream still yields decoded LiveSyncEvent frames.
        StreamRel1StubProtocol.setHandler { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/event-stream"])!
            let sse = """
            : heartbeat
            data: {"type":"connected","userId":"u1"}

            data: {"type":"action_delete","itemId":"act_42"}

            """
            return (resp, Data(sse.utf8))
        }
        var syncEvents: [LiveSyncEvent] = []
        for try await event in client.streamUserSyncEvents() {
            syncEvents.append(event)
        }
        #expect(syncEvents.count == 2)
        if case .connected(let uid) = syncEvents.first {
            #expect(uid == "u1")
        } else {
            Issue.record("Expected .connected event first")
        }
        if case .actionDelete(let itemId) = syncEvents.last {
            #expect(itemId == "act_42")
        } else {
            Issue.record("Expected .actionDelete event second")
        }

        // 4b. Valid HTTP 200 NDJSON stream still yields decoded LiveStreamFrame items.
        StreamRel1StubProtocol.setHandler { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "application/x-ndjson"])!
            let ndjson = """
            {"stage":"summary","sessionId":"s1","summary":"- Pick up espresso beans"}
            {"stage":"done","sessionId":"s1"}
            """
            return (resp, Data(ndjson.utf8))
        }
        var liveFrames: [LiveStreamFrame] = []
        for try await frame in client.streamLivePipeline(text: "Pick up espresso beans", liveSummary: "", withPlan: false, sessionId: "s1") {
            liveFrames.append(frame)
        }
        #expect(liveFrames.count == 2)
        #expect(liveFrames[0].stage == "summary")
        #expect(liveFrames[0].summary == "- Pick up espresso beans")
        #expect(liveFrames[1].stage == "done")
    }

    @Test("REL-1: synthesizeSpeech and refreshFirebaseIdToken share rateLimitError clamping, whitespace/fractional/HTTP-date Retry-After, and JSON fallbacks")
    func liftUpRel1TtsAndTokenRefreshRateLimits() async throws {
        final class TtsAndRefresh429StubProtocol: URLProtocol, @unchecked Sendable {
            private static let lock = NSLock()
            nonisolated(unsafe) private static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, Data))?

            static func setHandler(_ block: @escaping @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)) {
                lock.lock()
                defer { lock.unlock() }
                handler = block
            }

            override class func canInit(with request: URLRequest) -> Bool { true }
            override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

            override func startLoading() {
                Self.lock.lock()
                let fn = Self.handler
                Self.lock.unlock()
                guard let fn else {
                    client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                    return
                }
                do {
                    let (resp, data) = try fn(request)
                    client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
                    if !data.isEmpty {
                        client?.urlProtocol(self, didLoad: data)
                    }
                    client?.urlProtocolDidFinishLoading(self)
                } catch {
                    client?.urlProtocol(self, didFailWithError: error)
                }
            }

            override func stopLoading() {}
        }

        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [TtsAndRefresh429StubProtocol.self]
        let session = URLSession(configuration: cfg)
        let client = MeekerAPIClient(
            settings: CloudSettings(serverURL: "https://meeker.test", userId: "u1", firebaseIdToken: "tok"),
            session: session,
            maxGetRetries: 0,
            baseRetryDelayNanos: 0
        )

        // 1a. synthesizeSpeech clamps Retry-After: 0 to 1s.
        TtsAndRefresh429StubProtocol.setHandler { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "0"])!
            return (resp, Data())
        }
        do {
            _ = try await client.synthesizeSpeech(text: "Hello")
            Issue.record("Expected rateLimited error")
        } catch let err as MeekerAPIError {
            if case .rateLimited(let secs, let msg) = err {
                #expect(secs == 1)
                #expect(msg == "Rate limit exceeded. Retry in 1s.")
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        // 1b. synthesizeSpeech decodes JSON retryAfterSeconds and error message when Retry-After header is absent/malformed.
        TtsAndRefresh429StubProtocol.setHandler { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "malformed"])!
            return (resp, Data(#"{"error":"Slow down","retryAfterSeconds":19}"#.utf8))
        }
        do {
            _ = try await client.synthesizeSpeech(text: "Hello")
            Issue.record("Expected rateLimited error")
        } catch let err as MeekerAPIError {
            if case .rateLimited(let secs, let msg) = err {
                #expect(secs == 19)
                #expect(msg == "Slow down")
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        // 1c. synthesizeSpeech supports fractional Retry-After and ignores whitespace-only JSON error.
        TtsAndRefresh429StubProtocol.setHandler { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "1.5"])!
            return (resp, Data(#"{"error":"   "}"#.utf8))
        }
        do {
            _ = try await client.synthesizeSpeech(text: "Hello")
            Issue.record("Expected rateLimited error")
        } catch let err as MeekerAPIError {
            if case .rateLimited(let secs, let msg) = err {
                #expect(secs == 2)
                #expect(msg == "Rate limit exceeded. Retry in 2s.")
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        // 2a. refreshFirebaseIdToken trims whitespace Retry-After and preserves fallback message on empty body.
        TtsAndRefresh429StubProtocol.setHandler { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": " 12 "])!
            return (resp, Data())
        }
        do {
            _ = try await MeekerAPIClient.refreshFirebaseIdToken(refreshToken: "ref", webApiKey: "key", session: session)
            Issue.record("Expected rateLimited error")
        } catch let err as MeekerAPIError {
            if case .rateLimited(let secs, let msg) = err {
                #expect(secs == 12)
                #expect(msg == "Firebase token refresh rate limited.")
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        // 2b. refreshFirebaseIdToken parses fractional Retry-After and JSON error/retryAfterSeconds fallback.
        TtsAndRefresh429StubProtocol.setHandler { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "not-a-number"])!
            return (resp, Data(#"{"error":"Slow down","retryAfterSeconds":19}"#.utf8))
        }
        do {
            _ = try await MeekerAPIClient.refreshFirebaseIdToken(refreshToken: "ref", webApiKey: "key", session: session)
            Issue.record("Expected rateLimited error")
        } catch let err as MeekerAPIError {
            if case .rateLimited(let secs, let msg) = err {
                #expect(secs == 19)
                #expect(msg == "Slow down")
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }

        // 2c. refreshFirebaseIdToken clamps negative delta-seconds and decodes nested Firebase error message.
        TtsAndRefresh429StubProtocol.setHandler { req in
            let resp = HTTPURLResponse(url: req.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "-5"])!
            return (resp, Data(#"{"error":{"code":429,"message":"TOO_MANY_ATTEMPTS_TRY_LATER"}}"#.utf8))
        }
        do {
            _ = try await MeekerAPIClient.refreshFirebaseIdToken(refreshToken: "ref", webApiKey: "key", session: session)
            Issue.record("Expected rateLimited error")
        } catch let err as MeekerAPIError {
            if case .rateLimited(let secs, let msg) = err {
                #expect(secs == 1)
                #expect(msg == "TOO_MANY_ATTEMPTS_TRY_LATER")
            } else {
                Issue.record("Unexpected error: \(err)")
            }
        }
    }
}
