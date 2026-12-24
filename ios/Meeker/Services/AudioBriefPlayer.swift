import AVFoundation
import CryptoKit
import Foundation
import MeekerCore
import MediaPlayer
import UIKit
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

    @ObservationIgnored private var reportControls: ReportControls?

    var reportPlayback: ReportPlayback? {
        guard let reportControls, let player = avPlayer else { return nil }
        return ReportPlayback(sessionID: reportControls.sessionID, duration: player.duration,
                              elapsed: player.currentTime, rate: Double(playbackRate), playing: isPlaying)
    }

    private func updateNowPlaying() {
        // MediaPlayer advances elapsed time using the published rate.
        // Send changes, never the four progress ticks per second.
        if let reportPlayback { reportControls?.publish(reportPlayback) }
    }

    func controlReport(_ command: ReportPlayback.Command, from session: UUID) {
        guard let state = reportPlayback, let action = state.resolve(command, from: session),
              let player = avPlayer else { return }
        pausedByInterruption = false
        switch action {
        case .play:
            guard isPaused else { return }
            let audio = AVAudioSession.sharedInstance()
            guard audio.category == .playback, audio.mode == .spokenAudio else {
                stop()
                return
            }
            prepareForSessionActivation()
            do {
                try audio.setActive(true)
                ownsActiveAudioSession = true
                player.rate = playbackRate
                guard player.play() else {
                    lastError = "Unable to resume this recording."
                    stop()
                    return
                }
                isPlaying = true
                isPaused = false
                startProgressTicker()
            } catch {
                lastError = error.localizedDescription
                stop()
                return
            }
        case .pause:
            guard isPlaying else { return }
            player.pause()
            currentTime = player.currentTime
            isPlaying = false
            isPaused = true
            stopProgressTicker()
        case .stop:
            stop()
            return
        case .seek(let time):
            seek(to: time)
            return
        case .forward, .backward, .toggle:
            return // Normalized by ReportPlayback.resolve.
        }
        updateNowPlaying()
    }

    private static let maxMemoryCacheEntries = 6
    private static let maxMemoryCacheBytes = 24 * 1024 * 1024
    @ObservationIgnored private var memoryCache: [String: Data] = [:]
    @ObservationIgnored private var memoryCacheOrder: [String] = []
    @ObservationIgnored private var cachedDiskKeys: Set<String> = []
    @ObservationIgnored private var inflightFetches: [String: Task<(data: Data, fromDisk: Bool), Error>] = [:]
    @ObservationIgnored private var cacheEpoch: Int = 0
    @ObservationIgnored private var ownsActiveAudioSession = false
    @ObservationIgnored private var pausedByInterruption = false
    @ObservationIgnored private var activeWavRate: Float?
    @ObservationIgnored private var sessionObservers: [NSObjectProtocol] = []
    @ObservationIgnored private let sessionFence = AudioSessionGenerationFence()
    @ObservationIgnored nonisolated(unsafe) private var memoryWarningObserver: NSObjectProtocol?
    private let cacheDirectory: URL
    private let diskIOQueue = DispatchQueue(label: "com.meeker.audiocache", qos: .utility)
    private let audioSessionQueue = DispatchQueue(label: "com.meeker.audiosession", qos: .userInitiated)

    private override init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.cacheDirectory = caches.appendingPathComponent("MeekerAudioCache", isDirectory: true)
        super.init()
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.clearMemoryCache()
            }
        }
        let dir = cacheDirectory
        let queue = diskIOQueue
        let epoch = cacheEpoch
        queue.async { [weak self] in
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            AppleDataProtection.applyProtection(to: dir, excludeFromBackup: true)
            let existing = Self.scanDiskCacheKeys(in: dir)
            guard !existing.isEmpty else { return }
            Task { @MainActor in
                guard let self, self.cacheEpoch == epoch else { return }
                self.cachedDiskKeys.formUnion(existing)
            }
        }
    }

    /// Evicts in-memory WAV buffers without interrupting playback or deleting disk cache.
    func clearMemoryCache() {
        memoryCache.removeAll()
        memoryCacheOrder.removeAll()
    }

    func isActive(id: String) -> Bool {
        activeItemId == id && (isLoading || isPlaying || isPaused)
    }

    func isCurrentlyPlaying(id: String) -> Bool {
        activeItemId == id && isPlaying && !isPaused
    }

    private var currentPlaybackKind: AudioBriefSessionPolicy.PlaybackKind {
        if reportControls != nil, avPlayer != nil {
            return .reportFile
        }
        if avPlayer != nil {
            return .wav
        }
        if speechSynthesizer != nil {
            return .speechSynthesizer
        }
        return .none
    }

    private func installSessionObservers() {
        removeSessionObservers()
        let session = AVAudioSession.sharedInstance()
        let center = NotificationCenter.default

        let routeObserver = center.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleRouteChange(reasonRawValue: raw)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleRouteChange(reasonRawValue: raw)
                }
            }
        }

        let interruptionObserver = center.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            guard let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw) else {
                return
            }
            let optionsRaw = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume)
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    self?.handleAudioInterruption(type: type, shouldResume: shouldResume)
                }
            } else {
                Task { @MainActor [weak self] in
                    self?.handleAudioInterruption(type: type, shouldResume: shouldResume)
                }
            }
        }

        let resetObserver = center.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            if Thread.isMainThread {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.ownsActiveAudioSession = false
                    self.stop(deactivateAudioSession: false)
                }
            } else {
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    self.ownsActiveAudioSession = false
                    self.stop(deactivateAudioSession: false)
                }
            }
        }

        sessionObservers = [routeObserver, interruptionObserver, resetObserver]
    }

    private func removeSessionObservers() {
        guard !sessionObservers.isEmpty else { return }
        let center = NotificationCenter.default
        for observer in sessionObservers {
            center.removeObserver(observer)
        }
        sessionObservers.removeAll()
    }

    private func handleRouteChange(reasonRawValue: UInt?) {
        let action = AudioBriefSessionPolicy.actionForRouteChange(
            reasonRawValue: reasonRawValue,
            activeKind: currentPlaybackKind,
            isPlaying: isPlaying
        )
        switch action {
        case .none:
            return
        case .pause:
            pausedByInterruption = false
            if let controls = reportControls {
                controlReport(.pause, from: controls.sessionID)
            } else if let player = avPlayer {
                player.pause()
                currentTime = player.currentTime
                isPlaying = false
                isPaused = true
                stopProgressTicker()
            }
        case .stop:
            pausedByInterruption = false
            stop()
        }
    }

    private func handleAudioInterruption(type: AVAudioSession.InterruptionType, shouldResume: Bool) {
        switch type {
        case .began:
            let decision = AudioBriefSessionPolicy.actionForInterruptionBegan(
                activeKind: currentPlaybackKind,
                isPlaying: isPlaying
            )
            switch decision.action {
            case .none:
                pausedByInterruption = false
            case .pause:
                if let controls = reportControls {
                    controlReport(.pause, from: controls.sessionID)
                } else if let player = avPlayer {
                    player.pause()
                    currentTime = player.currentTime
                    isPlaying = false
                    isPaused = true
                    stopProgressTicker()
                }
                pausedByInterruption = decision.rememberForAutoResume
            case .stop:
                stop()
            }
        case .ended:
            let wasInterrupted = pausedByInterruption
            pausedByInterruption = false
            guard AudioBriefSessionPolicy.shouldResumeAfterInterruptionEnded(
                activeKind: currentPlaybackKind,
                pausedByInterruption: wasInterrupted,
                systemSuggestsResume: shouldResume
            ) else {
                return
            }
            if let controls = reportControls {
                controlReport(.play, from: controls.sessionID)
            } else if isPaused {
                _ = resumePausedWavPlayer(rate: activeWavRate ?? playbackRate)
            }
        @unknown default:
            break
        }
    }

    private func prepareForSessionActivation() {
        sessionFence.advance()
        audioSessionQueue.sync {}
    }

    private func resumePausedWavPlayer(rate: Float) -> Bool {
        guard isPaused, let player = avPlayer else { return false }
        pausedByInterruption = false
        prepareForSessionActivation()
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true)
            ownsActiveAudioSession = true
            player.enableRate = true
            player.rate = rate
            guard player.play() else {
                lastError = "Unable to resume audio playback."
                stop()
                return false
            }
            isPlaying = true
            isPaused = false
            startProgressTicker()
            return true
        } catch {
            lastError = error.localizedDescription
            stop()
            return false
        }
    }

    private func scheduleOffMainSessionDeactivation() {
        guard ownsActiveAudioSession else { return }
        ownsActiveAudioSession = false
        let token = sessionFence.advance()
        let fence = sessionFence
        let queue = audioSessionQueue
        // Yield one main-queue turn so synchronous cross-engine callers (SpeechCaptureEngine,
        // MeetingCaptureEngine, LiveCompanionEngine) can switch AVAudioSession to .playAndRecord
        // before we inspect category/mode and dispatch setActive(false) off @MainActor.
        DispatchQueue.main.async {
            guard fence.isCurrent(token) else { return }
            let current = AVAudioSession.sharedInstance()
            guard current.category == .playback, current.mode == .spokenAudio else { return }
            queue.async {
                guard fence.isCurrent(token) else { return }
                let audio = AVAudioSession.sharedInstance()
                if audio.category == .playback, audio.mode == .spokenAudio {
                    try? audio.setActive(false, options: .notifyOthersOnDeactivation)
                }
            }
        }
    }

    private func toggleActivePlayback(id: String, rate: Float) -> Bool {
        if activeItemId == id {
            if let reportControls {
                controlReport(.toggle, from: reportControls.sessionID)
                return true
            }
            if isPlaying {
                pausedByInterruption = false
                avPlayer?.pause()
                if let player = avPlayer {
                    currentTime = player.currentTime
                }
                isPlaying = false
                isPaused = true
                stopProgressTicker()
                return true
            } else if isPaused, avPlayer != nil {
                _ = resumePausedWavPlayer(rate: rate)
                return true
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
        stop(deactivateAudioSession: false)
        lastError = nil
        do {
            try playWavData(data, rate: 1)
            activeItemId = id
        } catch {
            stop()
            throw error
        }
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
        guard let player = avPlayer, time.isFinite else { return }
        let clamped = max(0, min(player.duration, time))
        player.currentTime = clamped
        currentTime = clamped
        updateNowPlaying()
    }

    func skip(by delta: TimeInterval) {
        guard let player = avPlayer else { return }
        seek(to: player.currentTime + delta)
    }

    func setPlaybackRate(_ rate: Float) {
        let clamped = AppleNowPlayingPolicy.clampedRate(rate)
        playbackRate = clamped
        if let player = avPlayer {
            player.enableRate = true
            player.rate = clamped
            updateNowPlaying()
        }
    }

    func cyclePlaybackRate() {
        let rates: [Float] = [1.0, 1.25, 1.5, 2.0]
        let nextIndex = ((rates.firstIndex(where: { abs($0 - playbackRate) < 0.05 }) ?? 0) + 1) % rates.count
        playbackRate = rates[nextIndex]
        if let player = avPlayer {
            player.enableRate = true
            player.rate = playbackRate
            updateNowPlaying()
        }
    }

    func isAudioCached(script: String, style: String, voiceName: String) -> Bool {
        let cleaned = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return false }
        let key = cacheKey(script: cleaned, style: style, voiceName: voiceName)
        return memoryCache[key] != nil || cachedDiskKeys.contains(key)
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
        if memoryCache[key] != nil || cachedDiskKeys.contains(key) || inflightFetches[key] != nil {
            return
        }

        let epoch = cacheEpoch
        let url = cacheFileURL(for: key)
        let queue = diskIOQueue
        let task = Task<(data: Data, fromDisk: Bool), Error>(priority: .utility) {
            let diskHit: Data? = await withCheckedContinuation { continuation in
                queue.async {
                    continuation.resume(returning: Self.readDiskCacheFile(at: url))
                }
            }
            if let diskHit {
                return (diskHit, true)
            }
            let fetched = try await fetchCloudAudio(cleaned, voiceName, style)
            return (fetched, false)
        }
        inflightFetches[key] = task

        Task { [weak self] in
            guard let self else { return }
            defer {
                if self.cacheEpoch == epoch {
                    self.inflightFetches.removeValue(forKey: key)
                }
            }
            if let result = try? await task.value,
               result.data.count > 44,
               self.cacheEpoch == epoch {
                self.storeCache(result.data, for: key, writeToDisk: !result.fromDisk)
                self.cacheGeneration += 1
            }
        }
    }

    /// Briefs that include device calendar or reminder details must never enter cloud TTS or its cache.
    func toggleDeviceSpeech(id: String, script: String) {
        let wasActive = isActive(id: id)
        guard !wasActive, !script.isEmpty else {
            stop()
            return
        }
        stop(deactivateAudioSession: false)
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

        let cleaned = script.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            stop()
            return
        }

        let key = cacheKey(script: cleaned, style: style, voiceName: voiceName)

        // 1. Instant 0 ms playback from in-memory cache
        if let cached = memoryCache[key] {
            stop(deactivateAudioSession: false)
            ByteBoundedLRUPolicy.touch(key, in: &memoryCacheOrder)
            activeItemId = id
            lastError = nil
            do {
                try playWavData(cached)
                return
            } catch {
                // Corrupt cache entry — evict and re-synthesize cleanly
                evictCache(for: key)
                scheduleOffMainSessionDeactivation()
            }
        } else {
            stop()
        }

        activeItemId = id
        isLoading = true
        isPlaying = false
        usingOfflineVoice = false
        lastError = nil
        let epoch = cacheEpoch

        activeTask = Task { [weak self] in
            guard let self else { return }
            do {
                // 2. Check persistent disk cache off @MainActor before fetching over network
                if let diskWav = await self.loadDiskCache(for: key) {
                    guard !Task.isCancelled, self.activeItemId == id, self.cacheEpoch == epoch else { return }
                    self.storeCache(diskWav, for: key, writeToDisk: false)
                    do {
                        try self.playWavData(diskWav)
                        return
                    } catch {
                        // Corrupt disk entry — evict and fall through to cloud synthesis
                        self.evictCache(for: key)
                    }
                }

                // 3. Join existing in-flight background prefetch if one is already running!
                let fetched: (data: Data, fromDisk: Bool)
                if let existing = self.inflightFetches[key] {
                    fetched = try await existing.value
                } else {
                    let fetchTask = Task<(data: Data, fromDisk: Bool), Error>(priority: .userInitiated) {
                        let data = try await fetchCloudAudio(cleaned, voiceName, style)
                        return (data, false)
                    }
                    self.inflightFetches[key] = fetchTask
                    defer {
                        if self.cacheEpoch == epoch {
                            self.inflightFetches.removeValue(forKey: key)
                        }
                    }
                    fetched = try await fetchTask.value
                }
                guard self.cacheEpoch == epoch else { return }
                self.storeCache(fetched.data, for: key, writeToDisk: !fetched.fromDisk)
                self.cacheGeneration += 1
                guard !Task.isCancelled, self.activeItemId == id else { return }
                try self.playWavData(fetched.data)
            } catch {
                guard !Task.isCancelled, self.activeItemId == id else { return }
                // Seamless offline fallback so Listen works even on an airplane!
                self.playOfflineFallback(text: cleaned)
            }
        }
    }

    func stop(deactivateAudioSession: Bool = true) {
        activeTask?.cancel()
        activeTask = nil
        stopProgressTicker()
        removeSessionObservers()
        pausedByInterruption = false
        activeWavRate = nil
        avPlayer?.delegate = nil
        avPlayer?.stop()
        avPlayer = nil
        if let controls = reportControls {
            reportControls = nil
            controls.remove()
        }
        if let synth = speechSynthesizer {
            synth.delegate = nil
            if synth.isSpeaking {
                synth.stopSpeaking(at: .immediate)
            }
        }
        speechSynthesizer = nil
        if deactivateAudioSession {
            scheduleOffMainSessionDeactivation()
        } else {
            sessionFence.advance()
        }
        activeItemId = nil
        isLoading = false
        isPlaying = false
        isPaused = false
        currentTime = 0
        duration = 0
        usingOfflineVoice = false
    }

    /// Stops playback, cancels in-flight fetches, and clears all cached audio from RAM and disk.
    func clearAll() {
        stop()
        cacheEpoch += 1
        for task in inflightFetches.values {
            task.cancel()
        }
        inflightFetches.removeAll()
        memoryCache.removeAll()
        memoryCacheOrder.removeAll()
        cachedDiskKeys.removeAll()
        cacheGeneration += 1
        let dir = cacheDirectory
        diskIOQueue.async {
            try? FileManager.default.removeItem(at: dir)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    private func startProgressTicker() {
        progressTask?.cancel()
        progressTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, let self, let player = self.avPlayer else { return }
                let nextTime = player.currentTime
                if abs(self.currentTime - nextTime) >= 0.05 {
                    self.currentTime = nextTime
                }
                let nextDuration = player.duration
                if abs(self.duration - nextDuration) >= 0.05 {
                    self.duration = nextDuration
                }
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

    private func loadDiskCache(for key: String) async -> Data? {
        let url = cacheFileURL(for: key)
        let queue = diskIOQueue
        return await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Self.readDiskCacheFile(at: url))
            }
        }
    }

    private nonisolated static func readDiskCacheFile(at url: URL) -> Data? {
        guard let data = try? Data(contentsOf: url), data.count > 44 else { return nil }
        return data
    }

    private nonisolated static func scanDiskCacheKeys(in directory: URL) -> Set<String> {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return Set(urls.compactMap { url in
            url.pathExtension.lowercased() == "wav" ? url.deletingPathExtension().lastPathComponent : nil
        })
    }

    private func storeCache(_ data: Data, for key: String, writeToDisk: Bool = true) {
        memoryCache[key] = data
        ByteBoundedLRUPolicy.touch(key, in: &memoryCacheOrder)
        ByteBoundedLRUPolicy.enforceBudget(
            storage: &memoryCache,
            order: &memoryCacheOrder,
            protectedKeys: [key],
            maxEntries: Self.maxMemoryCacheEntries,
            maxBytes: Self.maxMemoryCacheBytes,
            byteCount: \.count
        )
        cachedDiskKeys.insert(key)
        guard writeToDisk else { return }
        let url = cacheFileURL(for: key)
        let dir = cacheDirectory
        let epoch = cacheEpoch
        diskIOQueue.async { [weak self] in
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            AppleDataProtection.applyProtection(to: dir, excludeFromBackup: true)
            try? data.write(to: url, options: AppleDataProtection.cacheWriteOptions)
            AppleDataProtection.applyProtection(to: url, excludeFromBackup: true)
            let removedKeys = Self.pruneDiskCacheIfNeeded(in: dir, maxFiles: 24)
            guard !removedKeys.isEmpty else { return }
            Task { @MainActor in
                guard let self, self.cacheEpoch == epoch else { return }
                self.cachedDiskKeys.subtract(removedKeys)
            }
        }
    }

    private func evictCache(for key: String) {
        memoryCache.removeValue(forKey: key)
        memoryCacheOrder.removeAll { $0 == key }
        cachedDiskKeys.remove(key)
        let url = cacheFileURL(for: key)
        diskIOQueue.async {
            try? FileManager.default.removeItem(at: url)
        }
    }

    @discardableResult
    private nonisolated static func pruneDiskCacheIfNeeded(in cacheDirectory: URL, maxFiles: Int) -> Set<String> {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: cacheDirectory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ), urls.count > maxFiles else { return [] }

        let sorted = urls.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
        var removed: Set<String> = []
        for stale in sorted.dropFirst(maxFiles) {
            if (try? FileManager.default.removeItem(at: stale)) != nil {
                removed.insert(stale.deletingPathExtension().lastPathComponent)
            }
        }
        return removed
    }

    private func playWavData(_ wavData: Data, rate: Float? = nil) throws {
        let player = try AVAudioPlayer(data: wavData)
        prepareForSessionActivation()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try session.setActive(true)
        ownsActiveAudioSession = true

        player.delegate = self
        player.enableRate = true
        player.rate = rate ?? playbackRate
        player.prepareToPlay()
        guard player.play() else {
            scheduleOffMainSessionDeactivation()
            throw NSError(domain: "MeekerTTS", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unable to start audio playback."])
        }
        self.avPlayer = player
        self.activeWavRate = rate
        self.pausedByInterruption = false
        self.duration = player.duration
        self.currentTime = 0
        self.isLoading = false
        self.isPlaying = true
        self.isPaused = false
        self.usingOfflineVoice = false
        installSessionObservers()
        startProgressTicker()
    }

    private func playAudioFileURL(_ url: URL) throws {
        let player = try AVAudioPlayer(contentsOf: url)
        prepareForSessionActivation()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio)
        try session.setActive(true)
        ownsActiveAudioSession = true

        let controls = ReportControls()
        player.delegate = controls
        player.enableRate = true
        player.rate = playbackRate
        player.prepareToPlay()
        guard player.play() else {
            scheduleOffMainSessionDeactivation()
            throw NSError(domain: "MeekerTTS", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unable to play audio file."])
        }
        self.avPlayer = player
        self.activeWavRate = nil
        self.pausedByInterruption = false
        self.duration = player.duration
        self.currentTime = 0
        self.isLoading = false
        self.isPlaying = true
        self.isPaused = false
        self.usingOfflineVoice = false
        reportControls = controls
        controls.install()
        installSessionObservers()
        updateNowPlaying()
        startProgressTicker()
    }

    private func playOfflineFallback(text: String) {
        prepareForSessionActivation()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? session.setActive(true)
        ownsActiveAudioSession = true

        let synth = AVSpeechSynthesizer()
        synth.delegate = self
        let utterance = AVSpeechUtterance(string: text)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 1.02
        let detectedLanguage = AppleNaturalLanguageEngine.dominantLanguageCode(for: text)
        utterance.voice = detectedLanguage.flatMap { AVSpeechSynthesisVoice(language: $0) }
            ?? AVSpeechSynthesisVoice(language: Locale.current.identifier)
            ?? AVSpeechSynthesisVoice(language: "en-US")
        self.speechSynthesizer = synth
        self.activeWavRate = nil
        self.pausedByInterruption = false
        self.isLoading = false
        self.isPlaying = true
        self.isPaused = false
        self.usingOfflineVoice = true
        installSessionObservers()
        synth.speak(utterance)
    }

    // MARK: - Spoken Script Builders

    static func briefingScript(from briefing: DailyBriefing) -> String {
        briefing.spokenScript()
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
        let senderID = ObjectIdentifier(player)
        Task { @MainActor [weak self] in
            guard let self, let current = self.avPlayer, ObjectIdentifier(current) == senderID, self.reportControls == nil else { return }
            self.stop()
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let senderID = ObjectIdentifier(player)
        let message = error?.localizedDescription
        Task { @MainActor [weak self] in
            guard let self, let current = self.avPlayer, ObjectIdentifier(current) == senderID, self.reportControls == nil else { return }
            self.lastError = message
            self.stop()
        }
    }
}

extension AudioBriefPlayer: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let senderID = ObjectIdentifier(synthesizer)
        Task { @MainActor [weak self] in
            guard let self, let current = self.speechSynthesizer, ObjectIdentifier(current) == senderID, self.reportControls == nil else { return }
            self.stop()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let senderID = ObjectIdentifier(synthesizer)
        Task { @MainActor [weak self] in
            guard let self, let current = self.speechSynthesizer, ObjectIdentifier(current) == senderID, self.reportControls == nil else { return }
            self.stop()
        }
    }
}

/// Owns the MediaPlayer targets and delegate for one local narration file.
/// Previews, the synthesizer and short briefs never install these controls.
@MainActor
private final class ReportControls: NSObject, AVAudioPlayerDelegate {
    nonisolated let sessionID = UUID()
    private var cleanup: [() -> Void] = []
    private let artwork = MPMediaItemArtwork(
        boundsSize: CGSize(width: 640, height: 640), requestHandler: ReportControls.cover
    )

    func install() {
        let commands = MPRemoteCommandCenter.shared()
        let forward = commands.skipForwardCommand
        let backward = commands.skipBackwardCommand
        let oldForward = forward.preferredIntervals
        let oldBackward = backward.preferredIntervals
        forward.preferredIntervals = [NSNumber(value: ReportPlayback.skipInterval)]
        backward.preferredIntervals = forward.preferredIntervals
        cleanup.append {
            forward.preferredIntervals = oldForward
            backward.preferredIntervals = oldBackward
        }
        register(commands.playCommand) { _ in .play }
        register(commands.pauseCommand) { _ in .pause }
        register(commands.togglePlayPauseCommand) { _ in .toggle }
        register(commands.stopCommand) { _ in .stop }
        register(forward) { _ in .forward }
        register(backward) { _ in .backward }
        register(commands.changePlaybackPositionCommand) { event in
            guard let seconds = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime,
                  seconds.isFinite else { return nil }
            return .seek(seconds)
        }
        let rateCmd = commands.changePlaybackRateCommand
        let oldRates = rateCmd.supportedPlaybackRates
        let oldRateEnabled = rateCmd.isEnabled
        rateCmd.supportedPlaybackRates = AppleNowPlayingPolicy.supportedRates.map(NSNumber.init)
        let rateToken = rateCmd.addTarget { [id = sessionID] event in
            guard let rate = (event as? MPChangePlaybackRateCommandEvent)?.playbackRate else { return .commandFailed }
            Task { @MainActor in
                let owner = AudioBriefPlayer.shared
                guard owner.reportPlayback?.sessionID == id else { return }
                owner.setPlaybackRate(rate)
            }
            return .success
        }
        rateCmd.isEnabled = true
        cleanup.append {
            rateCmd.removeTarget(rateToken)
            rateCmd.supportedPlaybackRates = oldRates
            rateCmd.isEnabled = oldRateEnabled
        }
    }

    private func register(
        _ remote: MPRemoteCommand,
        decode: @escaping @Sendable (MPRemoteCommandEvent) -> ReportPlayback.Command?
    ) {
        let id = sessionID
        let wasEnabled = remote.isEnabled
        let token = remote.addTarget { @Sendable event in
            guard let command = decode(event) else { return .commandFailed }
            Self.send(command, from: id)
            return .success
        }
        remote.isEnabled = true
        cleanup.append {
            remote.removeTarget(token)
            remote.isEnabled = wasEnabled
        }
    }

    private nonisolated static func send(_ command: ReportPlayback.Command, from id: UUID) {
        Task { @MainActor in
            AudioBriefPlayer.shared.controlReport(command, from: id)
        }
    }

    func publish(_ state: ReportPlayback) {
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = [
            MPMediaItemPropertyTitle: ReportPlayback.title,
            MPMediaItemPropertyArtist: "Meeker",
            MPMediaItemPropertyArtwork: artwork,
            MPMediaItemPropertyPlaybackDuration: state.duration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: state.elapsed,
            MPNowPlayingInfoPropertyPlaybackRate: state.rate,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]
        center.playbackState = state.rate > 0 ? .playing : .paused
    }

    func remove() {
        for action in cleanup.reversed() { action() }
        cleanup.removeAll()
        let center = MPNowPlayingInfoCenter.default()
        center.nowPlayingInfo = nil
        center.playbackState = .stopped
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Self.send(.stop, from: sessionID)
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: (any Error)?) {
        let id = sessionID
        let message = error?.localizedDescription
        Task { @MainActor in
            let owner = AudioBriefPlayer.shared
            guard owner.reportPlayback?.sessionID == id else { return }
            owner.lastError = message
            owner.stop()
        }
    }

    /// The same abstract cover for every topic, including a locked device.
    private nonisolated static func cover(_ size: CGSize) -> UIImage {
        let side = min(1024, max(1, max(size.width, size.height)))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { renderer in
            let context = renderer.cgContext
            context.scaleBy(x: side / 640, y: side / 640)
            let ink = CGColor(red: 0.10, green: 0.055, blue: 0.16, alpha: 1)
            let wine = CGColor(red: 0.64, green: 0.11, blue: 0.15, alpha: 1)
            let gold = CGColor(red: 1, green: 0.63, blue: 0.17, alpha: 1)
            context.setFillColor(ink)
            context.fill(CGRect(x: 0, y: 0, width: 640, height: 640))
            if let glow = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                     colors: [gold, wine, ink] as CFArray, locations: [0, 0.54, 1]) {
                context.drawRadialGradient(glow, startCenter: CGPoint(x: 100, y: 645), startRadius: 0,
                                            endCenter: CGPoint(x: 100, y: 645), endRadius: 760, options: [])
            }
            context.setLineWidth(2)
            context.setStrokeColor(CGColor(gray: 1, alpha: 0.18))
            for radius in stride(from: CGFloat(182), through: 380, by: 22) {
                context.strokeEllipse(in: CGRect(x: 320 - radius, y: 320 - radius, width: 2 * radius, height: 2 * radius))
            }
            context.setLineCap(.round)
            context.setLineWidth(30)
            context.setStrokeColor(CGColor(gray: 1, alpha: 1))
            let heights: [CGFloat] = [18, 68, 116, 48, 91, 36, 15]
            for (index, height) in heights.enumerated() {
                let x = 320 + CGFloat(index - 3) * 44
                context.move(to: CGPoint(x: x, y: 320 - height))
                context.addLine(to: CGPoint(x: x, y: 320 + height))
                context.strokePath()
            }
        }
    }
}
