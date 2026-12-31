import Foundation
import Testing
@testable import MeekerCore

@Suite("Interactive Audio Studio v2")
struct AudioStudioV2Tests {
    @Test("AudioTranscriptPayload tracks active turn, chapter, and Ask-the-Hosts excerpt")
    func transcriptTimelineLookupAndExcerpt() {
        let turns: [AudioTranscriptTurn] = [
            AudioTranscriptTurn(
                index: 0,
                speaker: "Host",
                voiceName: "Aoede",
                text: "Solar deployment hit 440 gigawatts last year.",
                startMs: 900,
                endMs: 4900,
                chapterIndex: 0,
                chapterTitle: "Opening"
            ),
            AudioTranscriptTurn(
                index: 1,
                speaker: "Cohost",
                voiceName: "Puck",
                text: "Grid storage capacity doubled over the same window.",
                startMs: 5620,
                endMs: 9800,
                chapterIndex: 1,
                chapterTitle: "Grid Storage Surge"
            ),
            AudioTranscriptTurn(
                index: 2,
                speaker: "Guest",
                voiceName: "Charon",
                text: "Interconnection queues remain the top bottleneck.",
                startMs: 10000,
                endMs: 14200,
                chapterIndex: 1,
                chapterTitle: "Grid Storage Surge"
            ),
        ]
        let chapters: [AudioChapter] = [
            AudioChapter(index: 0, title: "Opening", startMs: 900, endMs: 4900, turnStartIndex: 0, turnEndIndex: 0),
            AudioChapter(index: 1, title: "Grid Storage Surge", startMs: 5620, endMs: 14200, turnStartIndex: 1, turnEndIndex: 2),
        ]
        let payload = AudioTranscriptPayload(
            variantId: "aud_test1",
            format: .immersive,
            title: "Energy Grid 2026 (Immersive)",
            durationSeconds: 15,
            chapters: chapters,
            turns: turns,
            createdAt: "2026-12-31T00:00:00Z"
        )

        #expect(payload.activeTurn(at: 2.0)?.index == 0)
        #expect(payload.activeTurn(at: 6.5)?.index == 1)
        #expect(payload.activeChapter(at: 6.5)?.title == "Grid Storage Surge")

        let excerpt = payload.excerptUpTo(seconds: 7.0)
        #expect(excerpt.contains("Host (Aoede): Solar deployment"))
        #expect(excerpt.contains("Cohost (Puck): Grid storage"))
        #expect(!excerpt.contains("Interconnection queues"))
    }

    @Test("WhitePaperReport emits multiple AudioVariant editions alongside legacy fallback")
    func multiVariantAudioUnifiedArtifacts() {
        let v1 = AudioVariant(
            id: "aud_1",
            title: "Energy Grid (Audiobook)",
            format: .audiobook,
            voiceName: "Aoede",
            assetId: "audio-aud_1",
            transcriptAssetId: "audio-meta-aud_1",
            durationSeconds: 320,
            chapterCount: 4,
            turnCount: 8,
            createdAt: "2026-12-31T00:00:00Z",
            updatedAt: "2026-12-31T00:00:00Z"
        )
        let v2 = AudioVariant(
            id: "aud_2",
            title: "Energy Grid (2-Host · Debate)",
            format: .podcast,
            podcastStyle: .debate,
            voiceName: "Aoede",
            cohostVoiceName: "Puck",
            assetId: "audio-aud_2",
            transcriptAssetId: "audio-meta-aud_2",
            durationSeconds: 215,
            chapterCount: 3,
            turnCount: 16,
            createdAt: "2026-12-31T01:00:00Z",
            updatedAt: "2026-12-31T01:00:00Z"
        )

        let report = WhitePaperReport(
            id: "wp_audio_v2",
            actionItemId: "act_audio_v2",
            query: "Energy Grid",
            title: "Energy Grid",
            markdown: "## Intro\nBody",
            status: .completed,
            fullAudioStatus: .completed,
            fullAudioAssetId: "audio-aud_2",
            fullAudioDurationSeconds: 215,
            fullAudioFormat: .podcast,
            audioVariants: [v1, v2],
            audioActiveVariantId: "aud_2"
        )

        let audioArtifacts = report.unifiedArtifacts().filter { $0.kind == .audio }
        #expect(audioArtifacts.count == 2)
        // unifiedArtifacts() sorts newest-first by createdAt
        #expect(audioArtifacts[0].variantId == "aud_2")
        #expect(audioArtifacts[0].badge == "3:35")
        #expect(audioArtifacts[0].subtitle.contains("Debate"))
        #expect(audioArtifacts[0].subtitle.contains("Aoede & Puck"))
        #expect(audioArtifacts[1].variantId == "aud_1")
        #expect(audioArtifacts[1].badge == "5:20")
    }
}
