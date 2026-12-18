import Foundation
import Testing
@testable import MeekerCore

struct ConversationMetadataTests {
    @Test func metricsUseTheTranscriptTheReaderSees() {
        let revised = MeekerSession(rawText: String(repeating: "Before ", count: 30),
                                    correctedText: "Three saved words", wordCount: 30)
        let stats = ActionSyncMerger.computeLocalMemoryStats(sessions: [revised], actionItems: [])
        #expect(stats.totalWords == 3)
        #expect(stats.rawTokensEstimate == TokenMetrics.estimateTokens("Three saved words"))
        #expect(stats.savedTokensEstimate == 0)
    }

    @Test func captureAndEditDatesHaveDifferentRoles() throws {
        let stamp = "2025-07-02T08:00:00Z"
        let capture = try #require(DateFormatting.parseISO(stamp))
        let export = try #require(DateFormatting.parseISO("2026-12-01T09:00:00Z"))
        let early = MeekerSession(id: "b", title: "First edit", rawText: "Early", createdAt: "missing",
                                  updatedAt: "2026-03-05T12:00:00+05:00")
        let late = MeekerSession(id: "a", title: "Last edit", rawText: "Late", createdAt: stamp,
                                 updatedAt: "2026-03-05T08:00:00Z")
        let archive = MemoryTopicExtractor.formatFullArchiveMarkdown(sessions: [early, late], actionItems: [], exportedAt: export)
        let single = MarkdownExporter.formatSession(late, actionItems: [], exportedAt: export)
        #expect(single.contains("Captured \(DateFormatting.ymdString(capture))"))
        #expect(archive.contains(single))
        let undated = MeekerSession(rawText: "Missing", createdAt: "?", updatedAt: "?")
        let fallback = MarkdownExporter.formatSession(undated, actionItems: [], exportedAt: export)
        #expect(fallback.contains("Captured \(DateFormatting.ymdString(export))"))
        let first = try #require(archive.range(of: "# Last edit"))
        let second = try #require(archive.range(of: "# First edit"))
        #expect(first.lowerBound < second.lowerBound)
        #expect(archive.contains("Captured \(DateFormatting.ymdString(capture))"))
        let updated = try #require(DateFormatting.parseISO(early.updatedAt))
        #expect(archive.contains("Captured \(DateFormatting.ymdString(updated))"))
        #expect(archive.contains("Exported \(DateFormatting.ymdString(export))"))
    }

    @Test func pdfUsesRecordedDayInBothPlaces() throws {
        let old = MeekerSession(rawText: "Two words", createdAt: "2020-04-05T23:15:00-07:00",
                                updatedAt: "2024-02-01T10:00:00Z")
        let date = try #require(old.captureDate)
        let content = MarkdownExporter.sessionPDFContent(
            title: old.title, transcript: old.memoryTranscript, liveSummary: "", ideasSummary: "",
            actionItems: [], compaction: nil, capturedAt: date
        )
        let expected = try #require(DateFormatting.parseISO("2020-04-06T06:15:00Z"))
        let label = "Captured \(DateFormatting.ymdString(expected))"
        #expect(content.subtitle == "\(label) · 2 words")
        #expect(content.body.contains(label))
        #expect(content.body.contains(old.rawText))
        #expect(!content.body.contains("# \(old.title)"))
        var imported = old
        imported.createdAt = "bad"
        #expect(imported.captureDate == DateFormatting.parseISO(old.updatedAt))
        imported.updatedAt = ""
        #expect(imported.captureDate == nil)
    }
}
