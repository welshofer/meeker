import AVFoundation
import CryptoKit
import Foundation
import MeekerCore
import Observation

/// Lightweight studio-grade audio brief player backed by Meeker Cloud's Gemini 3.8 Flash TTS
/// with persistent disk + memory caching, background pre-rendering, in-flight deduplication,
/// and automatic on-device AVSpeechSynthesizer fallback when offline.
@MainActor
@Observable
final class AudioBriefPlayer: NSObject {
    static let shared = AudioBriefPlayer()

    var activeItemId: String?
    var isLoading = false
    var isPlaying = false
    var isPaused = false
    var usingOfflineVoice = false
    var lastError: String?
    var currentTime: TimeInterval = 0
    var duration: TimeInterval = 0
    var playbackRate: Float = 1.0
    /// Incremented whenever background audio pre-rendering caches a new clip so SwiftUI views can refresh.
    var cacheGeneration = 0

    private var avPlayer: AVAudioPlayer?
    private var speechSynthesizer: AVSpeechSynthesizer?
    private var activeTask: Task<Void, Never>?
    private var progressTask: Task<Void, Never>?

    private var memoryCache: [String: Data] = [:]
    private var inflightFetches: [String: Task<Data, Error>] = [:]
    private let cacheDirectory: URL

    private override init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.cacheDirectory = caches.appendingPathComponent("MeekerAudioCache", isDirectory: true)
        super.init()
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }

    func isActive(id: String) -> Bool {
        activeItemId == id && (isLoading || isPlaying || isPaused)
    }

    func isCurrentlyPlaying(id: String) -> Bool {
        activeItemId == id && isPlaying && !isPaused
    }

    private func toggleActivePlayback(id: String, rate: Float) -> Bool {
        if activeItemId == id {
            if isPlaying {
                avPlayer?.pause()
                isPlaying = false
                isPaused = true
                stopProgressTicker()
                return true
            } else if isPaused, let player = avPlayer {
                player.enableRate = true
                player.rate = rate
                if player.play() {
                    isPlaying = true
                    isPaused = false
                    startProgressTicker()
                    return true
                }
            } else if isLoading {
                stop()
                return true
            }
        }
        return false
    }

    /// Audition a mix at its rendered pace. The only copy lives in the creator sheet.
    func togglePreview(id: String, data: Data) throws {
        if toggleActivePlayback(id: id, rate: 1) { return }
        stop()
        lastError = nil
        try playWavData(data, rate: 1)
        activeItemId = id
    }

    /// Plays or toggles pause/resume on a downloaded local audio file (e.g., full white-paper M4A audiobook).
    func togglePlayFile(
        id: String,
        loadLocalFile: @escaping @Sendable () async throws -> URL
    ) {
        if toggleActivePlayback(id: id, rate: playbackRate) { return }
        stop()
        activeItemId = id
        isLoading = true
        isPlaying = false
        isPaused = false
        usingOfflineVoice = false
        lastError = nil

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                let fileURL = try await loadLocalFile()
                guard !Task.isCancelled, self.activeItemId == id else { return }
                try self.playAudioFileURL(fileURL)
            } catch {
                guard !Task.isCancelled, self.activeItemId == id else { return }
                self.lastError = error.localizedDescription
                self.stop()
            }
        }
    }

    func seek(to time: TimeInterval) {
        guard let player = avPlayer else { return }
        let clamped = max(0, min(player.duration, time))
        player.currentTime = clamped
        currentTime = clamped
    }

    func skip(by delta: TimeInterval) {
        guard let player = avPlayer else { return }
        seek(to: player.currentTime + delta)
    }

    func cyclePlaybackRate() {
        let rates: [Float] = [1.0, 1.25, 1.5, 2.0]
        let nextIndex = ((rates.firstIndex(where: { abs($0 - playbackRate) < 0.05 }) ?? 0) + 1) % rates.count
        playbackRate = rates[nextIndex]
        if let player = avPlayer {
            player.enableRate = true
            player.rate = playbackRate
        }
    }

    func isAudioCached(script: String, style: String, voiceName: String) -> Bool {
        let cleaned = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        let key = cacheKey(script: cleaned, style: style, voiceName: voiceName)
        if memoryCache[key] != nil { return true }
        return FileManager.default.fileExists(atPath: cacheFileURL(for: key).path)
    }

    /// Pre-renders spoken audio in the background and persists it to disk so tapping "Listen" starts instantly.
    func prefetch(
        script: String,
        style: String,
        voiceName: String,
        fetchCloudAudio: @escaping @Sendable (String, String, String) async throws -> Data
    ) {
        let cleaned = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let key = cacheKey(script: cleaned, style: style, voiceName: voiceName)
        if memoryCache[key] != nil || loadDiskCache(for: key) != nil || inflightFetches[key] != nil {
            return
        }

        let task = Task<Data, Error>(priority: .utility) {
            try await fetchCloudAudio(cleaned, voiceName, style)
        }
        inflightFetches[key] = task

        Task { [weak self] in
            guard let self else { return }
            defer { self.inflightFetches.removeValue(forKey: key) }
            if let wav = try? await task.value, wav.count > 44 {
                self.storeCache(wav, for: key)
                self.cacheGeneration += 1
            }
        }
    }

    /// Briefs that include device calendar or reminder details must never enter cloud TTS or its cache.
    func toggleDeviceSpeech(id: String, script: String) {
        let wasActive = isActive(id: id)
        stop()
        guard !wasActive, !script.isEmpty else { return }
        activeItemId = id
        lastError = nil
        playOfflineFallback(text: script)
    }

    func togglePlay(
        id: String,
        script: String,
        style: String,
        voiceName: String,
        fetchCloudAudio: @escaping @Sendable (String, String, String) async throws -> Data
    ) {
        if isActive(id: id) {
            stop()
            return
        }

        stop()
        let cleaned = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        let key = cacheKey(script: cleaned, style: style, voiceName: voiceName)

        // 1. Instant 0 ms playback from memory or persistent disk cache
        if let cached = memoryCache[key] ?? loadDiskCache(for: key) {
            memoryCache[key] = cached
            activeItemId = id
            lastError = nil
            do {
                try playWavData(cached)
                return
            } catch {
                // Corrupt cache entry — evict and re-synthesize cleanly
                evictCache(for: key)
            }
        }

        activeItemId = id
        isLoading = true
        isPlaying = false
        usingOfflineVoice = false
        lastError = nil

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                // 2. Join existing in-flight background prefetch if one is already running!
                let wavData: Data
                if let existing = self.inflightFetches[key] {
                    wavData = try await existing.value
                } else {
                    let fetchTask = Task<Data, Error> {
                        try await fetchCloudAudio(cleaned, voiceName, style)
                    }
                    self.inflightFetches[key] = fetchTask
                    defer { self.inflightFetches.removeValue(forKey: key) }
                    wavData = try await fetchTask.value
                }
                self.storeCache(wavData, for: key)
                self.cacheGeneration += 1
                guard !Task.isCancelled, self.activeItemId == id else { return }
                try self.playWavData(wavData)
            } catch {
                guard !Task.isCancelled, self.activeItemId == id else { return }
                // Seamless offline fallback so Listen works even on an airplane!
                self.playOfflineFallback(text: cleaned)
            }
        }
    }

    func stop() {
        activeTask?.cancel()
        activeTask = nil
        stopProgressTicker()
        avPlayer?.stop()
        avPlayer = nil
        if let synth = speechSynthesizer, synth.isSpeaking {
            synth.stopSpeaking(at: .immediate)
        }
        speechSynthesizer = nil
        activeItemId = nil
        isLoading = false
        isPlaying = false
        isPaused = false
        currentTime = 0
        duration = 0
        usingOfflineVoice = false
    }

    private func startProgressTicker() {
        progressTask?.cancel()
        progressTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, let player = self.avPlayer else { return }
                self.currentTime = player.currentTime
                self.duration = player.duration
                if !player.isPlaying && !self.isPaused {
                    return
                }
            }
        }
    }

    private func stopProgressTicker() {
        progressTask?.cancel()
        progressTask = nil
    }

    private func cacheKey(script: String, style: String, voiceName: String) -> String {
        let digest = SHA256.hash(data: Data("v2|\(voiceName)|\(style)|\(script)".utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func cacheFileURL(for key: String) -> URL {
        cacheDirectory.appendingPathComponent("\(key).wav")
    }

    private func loadDiskCache(for key: String) -> Data? {
        let url = cacheFileURL(for: key)
        guard let data = try? Data(contentsOf: url), data.count > 44 else { return nil }
        return data
    }

    private func storeCache(_ data: Data, for key: String) {
        if memoryCache.count >= 8 {
            if let first = memoryCache.keys.first {
                memoryCache.removeValue(forKey: first)
            }
        }
        memoryCache[key] = data
        let url = cacheFileURL(for: key)
        try? data.write(to: url, options: .atomic)
        pruneDiskCacheIfNeeded(maxFiles: 24)
    }

    private func evictCache(for key: String) {
        memoryCache.removeValue(forKey: key)
        try? FileManager.default.removeItem(at: cacheFileURL(for: key))
    }

    private func pruneDiskCacheIfNeeded(maxFiles: Int) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ), urls.count > maxFiles else { return }

        let sorted = urls.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
        for stale in sorted.dropFirst(maxFiles) {
            try? FileManager.default.removeItem(at: stale)
        }
    }

    private func playWavData(_ wavData: Data, rate: Float? = nil) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try session.setActive(true)

        let player = try AVAudioPlayer(data: wavData)
        player.delegate = self
        player.enableRate = true
        player.rate = rate ?? playbackRate
        player.prepareToPlay()
        guard player.play() else {
            throw NSError(domain: "MeekerTTS", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unable to start audio playback."])
        }
        self.avPlayer = player
        self.duration = player.duration
        self.currentTime = 0
        self.isLoading = false
        self.isPlaying = true
        self.isPaused = false
        self.usingOfflineVoice = false
        startProgressTicker()
    }

    private func playAudioFileURL(_ url: URL) throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try session.setActive(true)

        let player = try AVAudioPlayer(contentsOf: url)
        player.delegate = self
        player.enableRate = true
        player.rate = playbackRate
        player.prepareToPlay()
        guard player.play() else {
            throw NSError(domain: "MeekerTTS", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unable to play audio file."])
        }
        self.avPlayer = player
        self.duration = player.duration
        self.currentTime = 0
        self.isLoading = false
        self.isPlaying = true
        self.isPaused = false
        self.usingOfflineVoice = false
        startProgressTicker()
    }

    private func playOfflineFallback(text: String) {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)

        let synth = AVSpeechSynthesizer()
        synth.delegate = self
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.02
        utterance.voice = AVSpeechSynthesisVoice(language: Locale.current.identifier) ?? AVSpeechSynthesisVoice(language: "en-US")
        self.speechSynthesizer = synth
        self.isLoading = false
        self.isPlaying = true
        self.usingOfflineVoice = true
        synth.speak(utterance)
    }

    // MARK: - Spoken Script Builders

    static func briefingScript(from briefing: DailyBriefing) -> String {
        var parts: [String] = []
        parts.append("\(briefing.greeting).")
        parts.append("\(briefing.headline).")
        if !briefing.focusBullets.isEmpty {
            parts.append("Here are your key focus points:")
            for bullet in briefing.focusBullets.prefix(4) {
                parts.append("\(bullet).")
            }
        }
        if !briefing.conflicts.isEmpty {
            for conflict in briefing.conflicts.prefix(2) {
                parts.append("Heads up: \(conflict.proposedTitle) overlaps with \(conflict.conflictingTitle).")
            }
        }
        return parts.joined(separator: " ")
    }

    /// Builds a crisp, executive spoken summary (matching Cloud Run's background pre-warm script
    /// for completed white papers so playback hits cache with zero synthesis lag).
    static func researchScript(for item: ActionItem, whitePaper: WhitePaperReport? = nil) -> String {
        if let wp = whitePaper, wp.status == .completed {
            var parts: [String] = []
            let title = wp.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty {
                parts.append("\(title).")
            }
            if let sub = wp.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines),
               !sub.isEmpty,
               sub.lowercased() != title.lowercased() {
                parts.append("\(sub).")
            }
            let abstract = wp.abstract.trimmingCharacters(in: .whitespacesAndNewlines)
            if !abstract.isEmpty {
                parts.append(abstract)
            }
            if let metrics = wp.keyMetrics, !metrics.isEmpty {
                let metricBits = metrics.prefix(4).map { m -> String in
                    let note = (m.note?.isEmpty == false) ? ", \(m.note!)" : ""
                    return "\(m.label): \(m.value)\(note)"
                }
                parts.append("Key figures at a glance. \(metricBits.joined(separator: ". ")).")
            }
            let joined = parts.joined(separator: " ")
                .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                return joined
            }
        }

        var parts: [String] = ["\(item.title)."]
        if let summary = item.condensedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            parts.append(summary)
        }
        if let detailed = item.detailedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines), !detailed.isEmpty {
            parts.append(String(detailed.prefix(750)))
        }
        return parts.joined(separator: "\n\n")
    }
}

extension AudioBriefPlayer: AVAudioPlayerDelegate {
    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            self?.stop()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        Task { @MainActor [weak self] in
            self?.lastError = error?.localizedDescription
            self?.stop()
        }
    }
}

extension AudioBriefPlayer: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.stop()
        }
    }
}
