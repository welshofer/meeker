import Foundation
import Testing
@testable import MeekerCore

@Suite("SpotlightIndexCacheTests")
struct SpotlightIndexCacheTests {
    private static func makeSession(id: String, title: String, body: String, ideas: String = "", updatedAt: String = "2026-12-24T10:00:00Z") -> MeekerSession {
        MeekerSession(
            id: id,
            userId: "u1",
            title: title,
            rawText: body,
            liveSummary: "",
            ideasSummary: ideas,
            actionItemIds: [],
            createdAt: "2026-12-24T09:00:00Z",
            updatedAt: updatedAt
        )
    }

    private static func makeAction(id: String, title: String, status: ActionItemStatus = .created, progress: Int? = nil) -> ActionItem {
        var item = ActionItem(
            id: id,
            userId: "u1",
            sessionId: "s0",
            kind: .searchQuery,
            title: title,
            status: status,
            createdAt: "2026-12-24T09:00:00Z",
            updatedAt: "2026-12-24T10:00:00Z"
        )
        item.whitePaperProgress = progress
        return item
    }

    @Test("Incremental Spotlight build skips NLP extraction for all 150 unchanged sessions and rebuilds only mutated sessions")
    func incrementalCacheReusesUnchangedSessionsAndInvalidatesMutations() {
        var sessions = (0..<150).map { i in
            Self.makeSession(id: "sess-\(i)", title: "Planning sprint \(i)", body: "Discuss milestone \(i) with Elena in Cupertino.")
        }
        var actions = [Self.makeAction(id: "act-1", title: "Battery Economics", status: .pending, progress: 10)]

        var nlpCalls = 0
        let countingExtractor: (String, Int) -> [String] = { text, _ in
            nlpCalls += 1
            return text.contains("Cupertino") ? ["Cupertino"] : ["Berlin"]
        }

        // Pass 1: cold cache builds all 150 sessions.
        let pass1 = SpotlightIndexBuilder.buildRecordsIncremental(
            sessions: sessions,
            actionItems: actions,
            enabled: true,
            sessionCache: [:],
            entityExtractor: countingExtractor
        )
        #expect(nlpCalls == 150)
        #expect(pass1.records.count == 151)
        #expect(pass1.updatedSessionCache.count == 150)

        // Pass 2: only an action changes -> 0 NLP invocations across all 150 sessions!
        nlpCalls = 0
        actions[0].condensedAnswer = "Solid-state energy density rose 18%."
        let pass2 = SpotlightIndexBuilder.buildRecordsIncremental(
            sessions: sessions,
            actionItems: actions,
            enabled: true,
            sessionCache: pass1.updatedSessionCache,
            entityExtractor: countingExtractor
        )
        #expect(nlpCalls == 0)
        let diff2 = SpotlightIndexDiff.compute(previous: pass1.records, current: pass2.records)
        #expect(diff2.removedIDs.isEmpty)
        #expect(diff2.upserted.count == 1)
        #expect(diff2.upserted.first?.id == SpotlightIndexRecord.uniqueIdentifier(for: .project, rawId: "act-1"))

        // Negative control 1: mutating 1 session's transcript triggers exactly 1 NLP rebuild and upserts it.
        nlpCalls = 0
        sessions[42].rawText = "Met Jonas in Berlin to review grid storage."
        let pass3 = SpotlightIndexBuilder.buildRecordsIncremental(
            sessions: sessions,
            actionItems: actions,
            enabled: true,
            sessionCache: pass2.updatedSessionCache,
            entityExtractor: countingExtractor
        )
        #expect(nlpCalls == 1)
        let diff3 = SpotlightIndexDiff.compute(previous: pass2.records, current: pass3.records)
        #expect(diff3.upserted.count == 1)
        #expect(diff3.upserted.first?.id == SpotlightIndexRecord.uniqueIdentifier(for: .session, rawId: "sess-42"))
        #expect(diff3.upserted.first?.keywords.contains("Berlin") == true)

        // Negative control 2: mutating ideasSummary (used by MemoryTopicExtractor) invalidates only that session.
        nlpCalls = 0
        sessions[7].ideasSummary = "Quantum Photonics Quantum Photonics"
        let pass4 = SpotlightIndexBuilder.buildRecordsIncremental(
            sessions: sessions,
            actionItems: actions,
            enabled: true,
            sessionCache: pass3.updatedSessionCache,
            entityExtractor: countingExtractor
        )
        #expect(nlpCalls == 1)
        let diff4 = SpotlightIndexDiff.compute(previous: pass3.records, current: pass4.records)
        #expect(diff4.upserted.count == 1)
        #expect(diff4.upserted.first?.id == SpotlightIndexRecord.uniqueIdentifier(for: .session, rawId: "sess-7"))

        // Deletion prunes session from updatedSessionCache and emits removedID.
        nlpCalls = 0
        sessions.remove(at: 0)
        let pass5 = SpotlightIndexBuilder.buildRecordsIncremental(
            sessions: sessions,
            actionItems: actions,
            enabled: true,
            sessionCache: pass4.updatedSessionCache,
            entityExtractor: countingExtractor
        )
        #expect(nlpCalls == 0)
        #expect(pass5.updatedSessionCache["sess-0"] == nil)
        let diff5 = SpotlightIndexDiff.compute(previous: pass4.records, current: pass5.records)
        #expect(diff5.removedIDs == [SpotlightIndexRecord.uniqueIdentifier(for: .session, rawId: "sess-0")])
    }

    @Test("Incremental build matches non-incremental buildRecords identically and clears cache when disabled")
    func incrementalBuildParityAndDisableReset() {
        let sessions = [
            Self.makeSession(id: "s1", title: "Garden Plan", body: "Plant basil and rosemary near the patio."),
            Self.makeSession(id: "s2", title: "", body: ""), // empty session skipped
        ]
        let actions = [Self.makeAction(id: "a1", title: "Buy soil", status: .created)]

        let baseline = SpotlightIndexBuilder.buildRecords(sessions: sessions, actionItems: actions, enabled: true)
        let inc1 = SpotlightIndexBuilder.buildRecordsIncremental(sessions: sessions, actionItems: actions, enabled: true, sessionCache: [:])
        let inc2 = SpotlightIndexBuilder.buildRecordsIncremental(sessions: sessions, actionItems: actions, enabled: true, sessionCache: inc1.updatedSessionCache)
        #expect(inc1.records == baseline)
        #expect(inc2.records == baseline)

        let disabled = SpotlightIndexBuilder.buildRecordsIncremental(sessions: sessions, actionItems: actions, enabled: false, sessionCache: inc2.updatedSessionCache)
        #expect(disabled.records.isEmpty)
        #expect(disabled.updatedSessionCache.isEmpty)
    }

    @Test("actionNeedsSurfaceRefresh suppresses studio poll progress ticks while catching user-visible and job-active changes")
    func surfaceRefreshPredicateGatesPollProgressTicks() {
        var base = Self.makeAction(id: "wp-1", title: "Ocean Acoustics", status: .pending, progress: 25)
        base.whitePaperStatus = .writing
        var progressTick = base
        progressTick.whitePaperProgress = 55
        progressTick.whitePaperStage = "Synthesizing chapters"
        progressTick.updatedAt = "2026-12-24T10:02:00Z"
        #expect(!SpotlightIndexBuilder.actionNeedsSurfaceRefresh(from: base, to: progressTick))

        var slidesRunning = base
        slidesRunning.googleSlidesStatus = .building
        var slidesFinished = slidesRunning
        slidesFinished.whitePaperStatus = .completed
        slidesFinished.googleSlidesStatus = .completed
        #expect(SpotlightIndexBuilder.actionNeedsSurfaceRefresh(from: slidesRunning, to: slidesFinished))

        var completed = progressTick
        completed.status = .completed
        #expect(SpotlightIndexBuilder.actionNeedsSurfaceRefresh(from: base, to: completed))

        var answered = progressTick
        answered.condensedAnswer = "Deep sound channels refract low-frequency waves."
        #expect(SpotlightIndexBuilder.actionNeedsSurfaceRefresh(from: base, to: answered))

        var allDayToggled = progressTick
        allDayToggled.allDay = true
        #expect(SpotlightIndexBuilder.actionNeedsSurfaceRefresh(from: base, to: allDayToggled))
    }

    @Test("SpotlightIndexRecord.rawSessionId extracts raw session IDs and rejects non-session identifiers")
    func rawSessionIdExtractsExactSessionPrefix() {
        let sessionUID = SpotlightIndexRecord.uniqueIdentifier(for: .session, rawId: "sess_abc")
        #expect(SpotlightIndexRecord.rawSessionId(fromUniqueIdentifier: sessionUID) == "sess_abc")
        #expect(SpotlightIndexRecord.rawSessionId(fromUniqueIdentifier: SpotlightIndexRecord.uniqueIdentifier(for: .project, rawId: "p1")) == nil)
        #expect(SpotlightIndexRecord.rawSessionId(fromUniqueIdentifier: SpotlightIndexRecord.uniqueIdentifier(for: .action, rawId: "a1")) == nil)
        #expect(SpotlightIndexRecord.rawSessionId(fromUniqueIdentifier: "com.meeker.spotlight.session:sess_abc") == nil)
        #expect(SpotlightIndexRecord.rawSessionId(fromUniqueIdentifier: "session:") == nil)
    }
}
