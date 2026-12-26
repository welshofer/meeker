import AVFoundation
import Foundation
import MeekerCore
import Testing
@testable import MeekerArchive

@MainActor
private final class SilentReader: ReadingEngine {
    var plays: [String] = []
    var speeds: [ReadingPace] = []
    var stops = 0
    var available = true
    var acceptsControl = true
    var receive: ((ReadingEvent) -> Void)?

    func begin(_ text: String, pace: ReadingPace, receive: @escaping (ReadingEvent) -> Void) -> Bool {
        self.receive = receive
        guard available else { return false }
        plays.append(text)
        speeds.append(pace)
        return true
    }

    func pause() -> Bool { acceptsControl }
    func resume() -> Bool { acceptsControl }
    func stop() { stops += 1 }
}

@MainActor
struct ReadAloudTests {
    private func isolated(_ verify: @MainActor (UserDefaults) async throws -> Void) async throws {
        let name = "read-aloud-tests-\(UUID().uuidString)"
        let suite = try #require(UserDefaults(suiteName: name))
        defer { suite.removePersistentDomain(forName: name) }
        try await verify(suite)
    }

    @Test func playbackRespectsEngineStateAndIgnoresObsoleteCallbacks() async throws {
        try await isolated { suite in
            let engine = SilentReader()
            let narration = ReadAloud(defaults: suite) { engine }
            narration.pace = .brisk
            let text = "Field 🌊 log"
            narration.toggle(text)
            #expect(narration.phase == .reading)
            #expect(engine.speeds == [.brisk])
            let old = try #require(engine.receive)
            old(.position(6))
            #expect(narration.progress == 6 / Double(text.utf16.count))
            old(.position(1))
            old(.position(NSNotFound))
            #expect(narration.progress == 6 / Double(text.utf16.count))
            engine.acceptsControl = false
            narration.toggle(text)
            #expect(narration.phase == .reading)
            engine.acceptsControl = true
            narration.toggle(text)
            #expect(narration.phase == .paused)
            engine.acceptsControl = false
            narration.toggle(text)
            #expect(narration.phase == .paused)
            engine.acceptsControl = true
            narration.toggle(text)
            #expect(narration.phase == .reading)
            #expect(engine.plays == [text])
            narration.stop()
            #expect(engine.stops == 1 && narration.phase == .idle && narration.progress == 0)
            narration.toggle("Next")
            old(.position(2))
            old(.ended)
            #expect(narration.phase == .reading && narration.progress == 0)
            engine.receive?(.ended)
            #expect(narration.phase == .idle)
        }
    }

    @Test func noTruncationOrPlaybackWhenInputIsUnsuitable() async throws {
        try await isolated { suite in
            let engine = SilentReader()
            let narration = ReadAloud(defaults: suite) { engine }
            narration.toggle("  \n")
            #expect(narration.phase == .idle)
            let text = String(repeating: "海", count: 22_000)
            narration.toggle(text)
            #expect(narration.issue != nil && engine.plays.isEmpty)
            engine.available = false
            narration.toggle("No voice")
            #expect(narration.issue != nil && narration.phase == .idle && engine.plays.isEmpty)
            engine.available = true
            narration.toggle("Again")
            #expect(narration.issue == nil && engine.plays == ["Again"])
            #expect(ReadingPace.relaxed.rate < ReadingPace.standard.rate)
            #expect(ReadingPace.brisk.rate > ReadingPace.standard.rate)
            #expect(ReadingPace.standard.rate == AVSpeechUtteranceDefaultSpeechRate)
        }
    }

    @Test func onlyTheCurrentTranscriptCanPlayAndChangingNotesStopsIt() async throws {
        try await isolated { suite in
            var first = MeekerSession(id: "alpha", title: "Hidden title", rawText: "Old", correctedText: "Final words")
            first.composerDraft = "Not ready"
            first.captureAnswers = ["cached": "Hidden answer"]
            let bytes = try MeekerBackupCodec.encode(
                sessions: [first, MeekerSession(id: "beta", title: "Other note", rawText: "Second")],
                actionItems: [ActionItem(id: "a", sessionId: "alpha", kind: .task, title: "Hidden action")],
                preferences: .init()
            )
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
            defer { try? FileManager.default.removeItem(at: url) }
            try bytes.write(to: url)
            let engine = SilentReader()
            let narration = ReadAloud(defaults: suite) { engine }
            let reader = ArchiveReader(narration: narration)
            await reader.open(url).value
            let archive = try #require(reader.archive)
            let selected = try #require(archive.entries.first { $0.transcript == "Final words" })
            let other = try #require(archive.entries.first { $0.transcript == "Second" })
            reader.selection = selected.id
            reader.toggleNarration(archiveID: archive.id, entryID: other.id)
            #expect(engine.plays.isEmpty)
            reader.toggleNarration(archiveID: archive.id, entryID: selected.id)
            #expect(engine.plays == ["Final words"])
            reader.search = "Second"
            await reader.searchTask?.value
            #expect(reader.selection == other.id && narration.phase == .idle && engine.stops == 1)
            reader.search = ""
            reader.selection = selected.id
            reader.toggleNarration(archiveID: archive.id, entryID: selected.id)
            await reader.open(url).value
            #expect(narration.phase == .idle && engine.stops == 2)
            reader.selection = selected.id
            reader.toggleNarration(archiveID: archive.id, entryID: selected.id)
            #expect(engine.plays.count == 2)
            let replacement = try #require(reader.archive)
            reader.toggleNarration(archiveID: replacement.id, entryID: selected.id)
            reader.close()
            #expect(engine.stops == 3 && narration.phase == .idle)
            #expect(try Data(contentsOf: url) == bytes)
        }
    }

    @Test func voiceRankingPrefersPremiumOverEnhancedOverDefaultAndExcludesEloquencePersonalAndNovelty() {
        typealias Voice = MacReadingEngine.VoiceDescriptor
        let candidates = [
            Voice(identifier: "com.apple.eloquence.en-US.Eddy", language: "en-US", quality: .premium),
            Voice(identifier: "com.thirdparty.voice.en-US", language: "en-US", quality: .premium),
            Voice(identifier: "com.apple.voice.personal.en-US.Me", language: "en-US", quality: .premium, traits: .isPersonalVoice),
            Voice(identifier: "com.apple.speech.synthesis.voice.Bells", language: "en-US", quality: .premium, traits: .isNoveltyVoice),
            Voice(identifier: "com.apple.voice.premium.fr-FR.Thomas", language: "fr-FR", quality: .premium),
            Voice(identifier: "com.apple.voice.compact.en-US.Samantha", language: "en-US", quality: .default),
            Voice(identifier: "com.apple.voice.enhanced.en-GB.Daniel", language: "en-GB", quality: .enhanced),
            Voice(identifier: "com.apple.voice.enhanced.en-US.Zoe", language: "en-US", quality: .enhanced),
            Voice(identifier: "com.apple.voice.premium.en-GB.Serena", language: "en-GB", quality: .premium),
        ]

        // Premium beats enhanced/default even across regional variants of the same language.
        #expect(MacReadingEngine.bestFallbackVoiceIndex(in: candidates, targetLanguage: "en-US") == 8)

        // Without premium, enhanced beats default and prefers exact locale match.
        let withoutPremium = Array(candidates.dropLast())
        #expect(MacReadingEngine.bestFallbackVoiceIndex(in: withoutPremium, targetLanguage: "en-US") == 7)
        #expect(MacReadingEngine.bestFallbackVoiceIndex(in: withoutPremium, targetLanguage: "en-GB") == 6)

        // Only default available -> picks default, skipping Eloquence/Personal/Novelty/third-party.
        let defaultOnly = Array(candidates.prefix(6))
        #expect(MacReadingEngine.bestFallbackVoiceIndex(in: defaultOnly, targetLanguage: "en-US") == 5)

        // Only disallowed or wrong-language voices -> returns nil.
        let ineligibleOnly = Array(candidates.prefix(5))
        #expect(MacReadingEngine.bestFallbackVoiceIndex(in: ineligibleOnly, targetLanguage: "en-US") == nil)
    }

    @Test func readingPacePersistsInUserDefaultsAndFallsBackCleanly() async throws {
        try await isolated { suite in
            suite.set("untouched", forKey: "other")
            let initial = ReadAloud(defaults: suite) { SilentReader() }
            #expect(initial.pace == .standard)

            for speed in ReadingPace.allCases {
                initial.pace = speed
                let reopened = ReadAloud(defaults: suite) { SilentReader() }
                #expect(reopened.pace == speed)
            }

            suite.set("not-a-speed", forKey: "reading.pace")
            let fallback = ReadAloud(defaults: suite) { SilentReader() }
            #expect(fallback.pace == .standard)
            #expect(suite.string(forKey: "other") == "untouched")
        }
    }

    @Test func spokenWordRangeTracksUTF16BoundsHighlightsWordAndPersistsVoicePreference() async throws {
        try await isolated { suite in
            let engine = SilentReader()
            let narration = ReadAloud(defaults: suite) { engine }
            narration.preferredVoiceIdentifier = "com.apple.voice.enhanced.en-US.Zoe"
            let reopened = ReadAloud(defaults: suite) { SilentReader() }
            #expect(reopened.preferredVoiceIdentifier == "com.apple.voice.enhanced.en-US.Zoe")

            let text = "Hello Apple Silicon"
            narration.toggle(text)
            let receive = try #require(engine.receive)
            receive(.word(location: 6, length: 5))
            #expect(narration.spokenRange == NSRange(location: 6, length: 5))

            // Out-of-bounds UTF-16 ranges are safely ignored.
            receive(.word(location: 50, length: 5))
            #expect(narration.spokenRange == NSRange(location: 6, length: 5))

            let highlighted = TranscriptHighlighting.attributed(
                text,
                query: "Hello",
                highlightColor: .yellow,
                spokenRange: narration.spokenRange,
                spokenColor: .blue
            )
            let blueRuns = highlighted.runs.compactMap { run -> String? in
                run.backgroundColor == .blue ? String(highlighted[run.range].characters) : nil
            }
            #expect(blueRuns == ["Apple"])

            narration.stop()
            #expect(narration.spokenRange == nil)
        }
    }

    @Test func voicePickerBoundingPreservesEligiblePreferredPastCapAndReconcilesUninstalledVoices() {
        let allVoices = (1...45).map { idx in
            MacReadingEngine.VoiceOption(
                id: "com.apple.voice.enhanced.en-US.Voice\(idx)",
                displayName: "Voice \(idx) · en-US (Enhanced)",
                language: "en-US",
                qualityLabel: "Enhanced"
            )
        }

        // Standard cap truncates at 40 when no preferred voice is past the cap.
        let capped = MacReadingEngine.boundedPickerVoices(from: allVoices, preferredIdentifier: nil, limit: 40)
        #expect(capped.count == 40)

        // Persisted eligible voice at index 44 (past cap 40) is appended so Picker keeps it matched.
        let preferred44 = allVoices[43].id
        let withPreferred44 = MacReadingEngine.boundedPickerVoices(from: allVoices, preferredIdentifier: preferred44, limit: 40)
        #expect(withPreferred44.count == 41)
        #expect(withPreferred44.last?.id == preferred44)
        #expect(MacReadingEngine.reconciledVoiceSelection(preferred: preferred44, available: withPreferred44) == preferred44)

        // Preferred voice already within top 40 is not duplicated.
        let preferred5 = allVoices[4].id
        let withPreferred5 = MacReadingEngine.boundedPickerVoices(from: allVoices, preferredIdentifier: preferred5, limit: 40)
        #expect(withPreferred5.count == 40)
        #expect(MacReadingEngine.reconciledVoiceSelection(preferred: preferred5, available: withPreferred5) == preferred5)

        // Uninstalled / missing voice reconciles cleanly to "" ("Automatic Voice") instead of a blank unmatched tag.
        let uninstalled = "com.apple.voice.premium.en-US.RemovedVoice"
        let withUninstalled = MacReadingEngine.boundedPickerVoices(from: allVoices, preferredIdentifier: uninstalled, limit: 40)
        #expect(withUninstalled.count == 40)
        #expect(MacReadingEngine.reconciledVoiceSelection(preferred: uninstalled, available: withUninstalled) == "")
        #expect(MacReadingEngine.reconciledVoiceSelection(preferred: "  ", available: withUninstalled) == "")
    }
}
