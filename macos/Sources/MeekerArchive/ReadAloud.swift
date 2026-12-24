import AVFoundation
import MeekerCore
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
    case word(location: Int, length: Int)
    case ended
}

@MainActor
protocol ReadingEngine: AnyObject {
    func begin(_ text: String, pace: ReadingPace, receive: @escaping (ReadingEvent) -> Void) -> Bool
    func begin(_ text: String, pace: ReadingPace, preferredVoiceIdentifier: String?, receive: @escaping (ReadingEvent) -> Void) -> Bool
    func pause() -> Bool
    func resume() -> Bool
    func stop()
}

extension ReadingEngine {
    func begin(
        _ text: String,
        pace: ReadingPace,
        preferredVoiceIdentifier: String?,
        receive: @escaping (ReadingEvent) -> Void
    ) -> Bool {
        begin(text, pace: pace, receive: receive)
    }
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

    struct VoiceDescriptor: Equatable, Sendable {
        let identifier: String
        let language: String
        let quality: AVSpeechSynthesisVoiceQuality
        let traits: AVSpeechSynthesisVoice.Traits

        init(
            identifier: String,
            language: String,
            quality: AVSpeechSynthesisVoiceQuality = .default,
            traits: AVSpeechSynthesisVoice.Traits = []
        ) {
            self.identifier = identifier
            self.language = language
            self.quality = quality
            self.traits = traits
        }

        nonisolated init(_ voice: AVSpeechSynthesisVoice) {
            identifier = voice.identifier
            language = voice.language
            quality = voice.quality
            traits = voice.voiceTraits
        }
    }

    nonisolated static func isEligibleVoice(_ voice: VoiceDescriptor) -> Bool {
        let id = voice.identifier.lowercased()
        return id.hasPrefix("com.apple.")
            && !id.hasPrefix("com.apple.eloquence.")
            && !voice.traits.contains(.isPersonalVoice)
            && !voice.traits.contains(.isNoveltyVoice)
    }

    nonisolated static func qualityRank(_ quality: AVSpeechSynthesisVoiceQuality) -> Int {
        switch quality {
        case .premium: 3
        case .enhanced: 2
        case .default: 1
        @unknown default: 0
        }
    }

    private static func normalizedLanguagePrefix(_ code: String?) -> String? {
        guard let code, !code.isEmpty else { return nil }
        return code.split(whereSeparator: { $0 == "-" || $0 == "_" }).first?.lowercased()
    }

    static func bestFallbackVoiceIndex(
        in voices: [VoiceDescriptor],
        targetLanguage: String?
    ) -> Int? {
        guard let targetPrefix = normalizedLanguagePrefix(targetLanguage) else { return nil }
        let normalizedTarget = targetLanguage?.replacingOccurrences(of: "_", with: "-").lowercased()
        var bestIndex: Int?
        var bestScore = (-1, -1)
        for (index, voice) in voices.enumerated() {
            guard isEligibleVoice(voice),
                  normalizedLanguagePrefix(voice.language) == targetPrefix else { continue }
            let qualityScore = qualityRank(voice.quality)
            let voiceLocale = voice.language.replacingOccurrences(of: "_", with: "-").lowercased()
            let exactLocaleMatch = (normalizedTarget != nil && voiceLocale == normalizedTarget) ? 1 : 0
            let score = (qualityScore, exactLocaleMatch)
            if bestIndex == nil || score > bestScore {
                bestIndex = index
                bestScore = score
            }
        }
        return bestIndex
    }

    static func bestFallbackVoice(
        from voices: [AVSpeechSynthesisVoice],
        targetLanguage: String?
    ) -> AVSpeechSynthesisVoice? {
        let descriptors = voices.map(VoiceDescriptor.init)
        guard let index = bestFallbackVoiceIndex(in: descriptors, targetLanguage: targetLanguage) else {
            return nil
        }
        return voices[index]
    }

    struct VoiceOption: Identifiable, Equatable, Sendable {
        let id: String
        let displayName: String
        let language: String
        let qualityLabel: String?
    }

    private nonisolated static let voiceCacheLock = NSLock()
    private nonisolated(unsafe) static var cachedVoices: [VoiceOption]?

    /// Returns cached eligible macOS speech voices off `@MainActor` without re-enumerating
    /// `AVSpeechSynthesisVoice.speechVoices()` inside SwiftUI `View.body`.
    nonisolated static func cachedInstalledEligibleVoices(forceRefresh: Bool = false) -> [VoiceOption] {
        if !forceRefresh, let existing = voiceCacheLock.withLock({ cachedVoices }) {
            return existing
        }
        let loaded = installedEligibleVoices()
        voiceCacheLock.withLock { cachedVoices = loaded }
        return loaded
    }

    nonisolated static func installedEligibleVoices() -> [VoiceOption] {
        let voices = AVSpeechSynthesisVoice.speechVoices()
            .filter { isEligibleVoice(VoiceDescriptor($0)) }
            .sorted { lhs, rhs in
                let qrL = qualityRank(lhs.quality)
                let qrR = qualityRank(rhs.quality)
                if qrL != qrR { return qrL > qrR }
                if lhs.language != rhs.language { return lhs.language < rhs.language }
                return lhs.name < rhs.name
            }
        var seen = Set<String>()
        var options: [VoiceOption] = []
        for voice in voices where seen.insert(voice.identifier).inserted {
            let qualityLabel: String? = switch voice.quality {
            case .premium: "Premium"
            case .enhanced: "Enhanced"
            default: nil
            }
            let suffix = qualityLabel.map { " (\($0))" } ?? ""
            options.append(VoiceOption(
                id: voice.identifier,
                displayName: "\(voice.name) · \(voice.language)\(suffix)",
                language: voice.language,
                qualityLabel: qualityLabel
            ))
            if options.count >= 40 { break }
        }
        return options
    }

    static func utterance(_ text: String, pace: ReadingPace, preferredVoiceIdentifier: String? = nil) -> AVSpeechUtterance? {
        if let requested = preferredVoiceIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines),
           !requested.isEmpty,
           let explicit = AVSpeechSynthesisVoice(identifier: requested),
           isEligibleVoice(VoiceDescriptor(explicit)) {
            let phrase = AVSpeechUtterance(string: text)
            phrase.voice = explicit
            phrase.rate = pace.rate
            return phrase
        }
        let sample = String(text.prefix(1_024))
        let language = NLLanguageRecognizer.dominantLanguage(for: sample)?.rawValue
        let currentLocale = AVSpeechSynthesisVoice.currentLanguageCode()
        let targetLanguage: String
        if let language, language.contains("-") || language.contains("_") {
            targetLanguage = language
        } else if let language,
                  normalizedLanguagePrefix(currentLocale) == normalizedLanguagePrefix(language) {
            targetLanguage = currentLocale
        } else {
            targetLanguage = language ?? currentLocale
        }
        let preferred = AVSpeechSynthesisVoice(language: language).flatMap {
            isEligibleVoice(VoiceDescriptor($0)) ? $0 : nil
        }
        let fallback = bestFallbackVoice(from: AVSpeechSynthesisVoice.speechVoices(), targetLanguage: targetLanguage)
        let voice: AVSpeechSynthesisVoice?
        if let preferred, let fallback {
            voice = qualityRank(fallback.quality) > qualityRank(preferred.quality) ? fallback : preferred
        } else {
            voice = preferred ?? fallback
        }
        guard let voice else { return nil }
        let phrase = AVSpeechUtterance(string: text)
        phrase.voice = voice
        phrase.rate = pace.rate
        return phrase
    }

    func begin(_ text: String, pace: ReadingPace, receive: @escaping (ReadingEvent) -> Void) -> Bool {
        begin(text, pace: pace, preferredVoiceIdentifier: nil, receive: receive)
    }

    func begin(
        _ text: String,
        pace: ReadingPace,
        preferredVoiceIdentifier: String?,
        receive: @escaping (ReadingEvent) -> Void
    ) -> Bool {
        guard let phrase = Self.utterance(text, pace: pace, preferredVoiceIdentifier: preferredVoiceIdentifier) else {
            return false
        }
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
        let location = range.location
        let length = range.length
        Task { @MainActor [weak self] in self?.report?(.word(location: location, length: length)) }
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

    private static let paceKey = "reading.pace"
    private static let voiceKey = "reading.voiceIdentifier"
    private let defaults: UserDefaults

    var pace: ReadingPace {
        didSet { defaults.set(pace.rawValue, forKey: Self.paceKey) }
    }
    var preferredVoiceIdentifier: String {
        didSet {
            let trimmed = preferredVoiceIdentifier.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                defaults.removeObject(forKey: Self.voiceKey)
            } else {
                defaults.set(trimmed, forKey: Self.voiceKey)
            }
        }
    }
    private(set) var phase: Phase = .idle
    private(set) var progress = 0.0
    private(set) var spokenRange: NSRange?
    private(set) var issue: String?
    private let makeEngine: @MainActor () -> any ReadingEngine
    private var engine: (any ReadingEngine)?
    private var generation = UUID()

    init(
        defaults: UserDefaults = .standard,
        makeEngine: @escaping @MainActor () -> any ReadingEngine = { MacReadingEngine() }
    ) {
        self.defaults = defaults
        self.pace = ReadingPace(rawValue: defaults.string(forKey: Self.paceKey) ?? "") ?? .standard
        self.preferredVoiceIdentifier = defaults.string(forKey: Self.voiceKey) ?? ""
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
            let totalUTF16 = text.utf16.count
            let length = Double(totalUTF16)
            engine = current
            phase = .reading
            let started = current.begin(
                text,
                pace: pace,
                preferredVoiceIdentifier: preferredVoiceIdentifier.isEmpty ? nil : preferredVoiceIdentifier
            ) { [weak self] event in
                guard let self, ticket == self.generation else { return }
                switch event {
                case .position(let offset):
                    guard offset >= 0, Double(offset) <= length else { return }
                    self.progress = max(self.progress, Double(offset) / length)
                case .word(let location, let wordLength):
                    guard location >= 0, wordLength >= 0, location + wordLength <= totalUTF16 else { return }
                    self.progress = max(self.progress, Double(location) / length)
                    self.spokenRange = wordLength > 0 ? NSRange(location: location, length: wordLength) : nil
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
        spokenRange = nil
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
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @State private var eligibleVoices: [MacReadingEngine.VoiceOption] = []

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
                    if !eligibleVoices.isEmpty {
                        Picker("Voice", selection: $narration.preferredVoiceIdentifier) {
                            Text("Automatic Voice").tag("")
                            ForEach(eligibleVoices) { voice in
                                Text(voice.displayName).tag(voice.id)
                            }
                        }
                        .labelsHidden()
                        .frame(maxWidth: 210)
                        .help("Apple speech voice")
                    }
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
        .modifier(AdaptiveReadAloudBarChrome(
            reduceTransparency: reduceTransparency,
            highContrast: colorSchemeContrast == .increased
        ))
        .task {
            let loaded = await Task.detached(priority: .utility) {
                MacReadingEngine.cachedInstalledEligibleVoices()
            }.value
            guard !Task.isCancelled else { return }
            eligibleVoices = loaded
        }
    }
}

private struct AdaptiveReadAloudBarChrome: ViewModifier {
    let reduceTransparency: Bool
    let highContrast: Bool

    func body(content: Content) -> some View {
        let supportsGlass: Bool = {
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) { return true }
            #endif
            return false
        }()
        let style = AppleSurfaceStyle.resolve(
            reduceTransparency: reduceTransparency,
            highContrast: highContrast,
            supportsLiquidGlass: supportsGlass
        )
        switch style {
        case .liquidGlass:
            #if compiler(>=6.2)
            if #available(macOS 26.0, *) {
                content
                    .glassEffect(.regular, in: .rect(cornerRadius: 14))
                    .padding(.horizontal, 14)
                    .padding(.bottom, 10)
            } else {
                content
                    .background(.regularMaterial)
                    .overlay(alignment: .top) { Divider() }
            }
            #else
            content
                .background(.regularMaterial)
                .overlay(alignment: .top) { Divider() }
            #endif
        case .translucentMaterial:
            content
                .background(.regularMaterial)
                .overlay(alignment: .top) { Divider() }
        case .highContrastOpaque:
            content
                .background(.bar)
                .overlay(alignment: .top) { Divider() }
        }
    }
}
