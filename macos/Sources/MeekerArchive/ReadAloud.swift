import AVFoundation
import NaturalLanguage
import Observation
import SwiftUI

enum ReadingPace: String, CaseIterable {
    case relaxed = "Relaxed"
    case standard = "Standard"
    case brisk = "Brisk"

    var rate: Float {
        switch self {
        case .relaxed: AVSpeechUtteranceDefaultSpeechRate * 0.85
        case .standard: AVSpeechUtteranceDefaultSpeechRate
        case .brisk: AVSpeechUtteranceDefaultSpeechRate * 1.15
        }
    }
}

enum ReadingEvent: Sendable {
    case position(Int)
    case ended
}

@MainActor
protocol ReadingEngine: AnyObject {
    func begin(_ text: String, pace: ReadingPace, receive: @escaping (ReadingEvent) -> Void) -> Bool
    func pause() -> Bool
    func resume() -> Bool
    func stop()
}

/// One synthesizer and delegate per reading. Only a position or completion
/// crosses back to the main actor, never the utterance or its contents.
@MainActor
final class MacReadingEngine: NSObject, ReadingEngine, AVSpeechSynthesizerDelegate {
    private let speaker = AVSpeechSynthesizer()
    private let submit: @MainActor (AVSpeechSynthesizer, AVSpeechUtterance) -> Void
    private var report: ((ReadingEvent) -> Void)?

    init(submit: @escaping @MainActor (AVSpeechSynthesizer, AVSpeechUtterance) -> Void = { $0.speak($1) }) {
        self.submit = submit
        super.init()
    }

    static func utterance(_ text: String, pace: ReadingPace) -> AVSpeechUtterance? {
        let sample = String(text.prefix(1_024))
        let language = NLLanguageRecognizer.dominantLanguage(for: sample)?.rawValue
        let preferred = AVSpeechSynthesisVoice(language: language)
        func eligible(_ voice: AVSpeechSynthesisVoice) -> Bool {
            voice.identifier.hasPrefix("com.apple.") &&
                !voice.voiceTraits.contains(.isPersonalVoice) && !voice.voiceTraits.contains(.isNoveltyVoice)
        }
        let voice: AVSpeechSynthesisVoice?
        if let preferred, eligible(preferred) {
            voice = preferred
        } else {
            let target = (language ?? AVSpeechSynthesisVoice.currentLanguageCode()).split(separator: "-").first
            voice = AVSpeechSynthesisVoice.speechVoices().first {
                eligible($0) && $0.language.split(separator: "-").first == target
            }
        }
        guard let voice else { return nil }
        let phrase = AVSpeechUtterance(string: text)
        phrase.voice = voice
        phrase.rate = pace.rate
        return phrase
    }

    func begin(_ text: String, pace: ReadingPace, receive: @escaping (ReadingEvent) -> Void) -> Bool {
        guard let phrase = Self.utterance(text, pace: pace) else { return false }
        report = receive
        speaker.delegate = self
        submit(speaker, phrase)
        return true
    }

    func pause() -> Bool { speaker.pauseSpeaking(at: .immediate) }
    func resume() -> Bool { speaker.continueSpeaking() }

    func stop() {
        report = nil
        speaker.delegate = nil
        speaker.stopSpeaking(at: .immediate)
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance
    ) {
        let offset = range.location
        Task { @MainActor [weak self] in self?.report?(.position(offset)) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.report?(.ended) }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in self?.report?(.ended) }
    }
}

@MainActor @Observable
final class ReadAloud {
    enum Phase { case idle, reading, paused }

    var pace: ReadingPace = .standard
    private(set) var phase: Phase = .idle
    private(set) var progress = 0.0
    private(set) var issue: String?
    private let makeEngine: @MainActor () -> any ReadingEngine
    private var engine: (any ReadingEngine)?
    private var generation = UUID()

    init(makeEngine: @escaping @MainActor () -> any ReadingEngine = { MacReadingEngine() }) {
        self.makeEngine = makeEngine
    }

    func toggle(_ text: String) {
        switch phase {
        case .reading:
            if engine?.pause() == true, phase == .reading { phase = .paused }
        case .paused:
            if engine?.resume() == true, phase == .paused { phase = .reading }
        case .idle:
            issue = nil
            guard text.utf8.count <= 64 * 1_024 else {
                issue = "Read aloud supports transcripts up to 64 KiB."
                return
            }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let current = makeEngine()
            let ticket = UUID()
            generation = ticket
            let length = Double(text.utf16.count)
            engine = current
            phase = .reading
            let started = current.begin(text, pace: pace) { [weak self] event in
                guard let self, ticket == self.generation else { return }
                switch event {
                case .position(let offset):
                    guard offset >= 0, Double(offset) <= length else { return }
                    self.progress = max(self.progress, Double(offset) / length)
                case .ended:
                    self.reset()
                }
            }
            if !started, generation == ticket {
                reset()
                issue = "No system voice is available for this language."
            }
        }
    }

    private func reset() {
        generation = UUID()
        engine = nil
        phase = .idle
        progress = 0
        issue = nil
    }

    func stop() {
        let previous = engine
        reset()
        previous?.stop()
    }
}

struct ReadAloudBar: View {
    @Bindable var narration: ReadAloud
    let toggle: () -> Void

    private var label: String {
        switch narration.phase {
        case .idle: "Read aloud"
        case .reading: "Pause"
        case .paused: "Resume"
        }
    }

    private var icon: String {
        switch narration.phase {
        case .idle: "speaker.wave.2.fill"
        case .reading: "pause.fill"
        case .paused: "play.fill"
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            if narration.phase != .idle {
                ProgressView(value: narration.progress)
                    .progressViewStyle(.linear)
                    .accessibilityLabel("Transcript position")
                    .accessibilityValue(narration.progress.formatted(.percent.precision(.fractionLength(0))))
            }
            HStack(spacing: 12) {
                Button(label, systemImage: icon, action: toggle)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut("r", modifiers: [.option, .command])
                    .help("\(label) (⌥⌘R)")
                if narration.phase == .idle {
                    Spacer(minLength: 0)
                    Picker("Reading speed", selection: $narration.pace) {
                        ForEach(ReadingPace.allCases, id: \.self) { speed in
                            Text(speed.rawValue).tag(speed)
                        }
                    }
                    .labelsHidden().fixedSize()
                    .help("Reading speed")
                } else {
                    Button("Stop", systemImage: "stop.fill") { narration.stop() }
                        .keyboardShortcut(".", modifiers: [.option, .command])
                        .help("Stop reading (⌥⌘.)")
                    Spacer(minLength: 0)
                    Text(narration.progress, format: .percent.precision(.fractionLength(0)))
                        .font(.body.monospacedDigit()).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }
            if let issue = narration.issue {
                Text(issue).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 12)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}
