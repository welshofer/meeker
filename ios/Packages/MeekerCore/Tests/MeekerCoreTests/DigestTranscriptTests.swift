import Foundation
import Testing
@testable import MeekerCore

struct DigestTranscriptTests {
    @Test func correctionsReplaceRawExcerptsAndCounts() throws {
        let stamp = "2026-12-08T12:00:00Z"
        let date = try #require(DateFormatting.parseISO(stamp))
        var session = MeekerSession(title: "Workshop", rawText: "Superseded words from the microphone",
                                    correctedText: "Revised text", liveSummary: " ", ideasSummary: "\n",
                                    wordCount: 42, updatedAt: stamp)
        session.composerDraft = "Unsent draft"
        let digest = WeeklyDigestBuilder.build(sessions: [session], actionItems: [], referenceDate: date)
        #expect(digest.markdownBody.contains("\nRevised text"))
        #expect(!digest.markdownBody.contains("Superseded"))
        #expect(!digest.markdownBody.contains("Unsent"))
        #expect(digest.markdownBody.contains("2 total words distilled"))
        #expect(digest.executiveSummary.contains("(2 words)"))
    }

    @Test func keepsSummaryOrderAndRawFallback() throws {
        let stamp = "2026-12-08T12:00:00Z"
        let date = try #require(DateFormatting.parseISO(stamp))
        let raw = String(repeating: "a", count: 180) + "truncated"
        var session = MeekerSession(rawText: raw, correctedText: "", liveSummary: "Live notes",
                                    ideasSummary: "Main ideas", wordCount: 17, updatedAt: stamp)
        func digest(_ input: MeekerSession) -> WeeklyDigest {
            WeeklyDigestBuilder.build(sessions: [input], actionItems: [], referenceDate: date)
        }
        #expect(digest(session).markdownBody.hasSuffix("\nMain ideas"))
        session.ideasSummary = ""
        #expect(digest(session).markdownBody.hasSuffix("\nLive notes"))
        session.liveSummary = ""
        let fallback = digest(session)
        #expect(fallback.markdownBody.hasSuffix("\n" + String(raw.prefix(180))))
        #expect(fallback.executiveSummary.contains("(17 words)"))
    }
}
