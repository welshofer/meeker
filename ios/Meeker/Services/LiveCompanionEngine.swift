@preconcurrency import AVFoundation
import Foundation
import MeekerCore
import Observation
import UIKit

struct LiveTranscriptTurn: Identifiable, Hashable, Sendable {
    let id: UUID
    let role: Role
    var text: String
    var mathExpression: LiveMathExpression?
    var generatedImage: LiveGeneratedImage?
    let timestamp: Date

    enum Role: String, Sendable {
        case user
        case assistant
    }

    init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        mathExpression: LiveMathExpression? = nil,
        generatedImage: LiveGeneratedImage? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.mathExpression = mathExpression
        self.generatedImage = generatedImage
        self.timestamp = timestamp
    }
}

/// Nonisolated CoreAudio tap resampler that converts live hardware microphone PCM (44.1/48kHz)
/// to 16kHz mono 16-bit little-endian PCM chunks without touching @MainActor on CoreAudio threads.
/// Includes an adaptive speakerphone residual-echo gate so built-in speakers never feed Meeker's
/// own voice back into Gemini Live while preserving full-duplex barge-in on headphones/AirPods.
private final class LiveMicAudioTapBridge: @unchecked Sendable {
    private let lock = NSLock()
    private let targetFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private var converterInputSampleRate: Double = 0
    private var converterInputChannels: AVAudioChannelCount = 0
    private var pendingPCM = Data()
    private var pendingSilenceBytes: Int = 0
    private var muted = false
    private var assistantSpeaking = false
    private var echoHoldUntilUptime: TimeInterval = 0
    private var isSpeakerphoneRoute = true
    private var lastMeterUptime: TimeInterval = 0
    private var stopped = false

    // ~100ms chunks at 16kHz mono 16-bit PCM = 3,200 bytes
    private static let chunkByteSize = 3_200
    private static let silentChunk = Data(count: chunkByteSize)
    private static let meterInterval: TimeInterval = 0.065
    /// Room reverberation + hardware buffer decay window after speaker playback finishes.
    private static let speakerEchoTailSeconds: TimeInterval = 0.55

    let onPCMChunk: @Sendable (Data) -> Void
    let onMicLevel: @Sendable (Double) -> Void

    init(
        inputFormat: AVAudioFormat,
        isSpeakerphoneRoute: Bool,
        onPCMChunk: @escaping @Sendable (Data) -> Void,
        onMicLevel: @escaping @Sendable (Double) -> Void
    ) {
        self.targetFormat = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        )!
        self.isSpeakerphoneRoute = isSpeakerphoneRoute
        self.converter = AVAudioConverter(from: inputFormat, to: self.targetFormat)
        self.converterInputSampleRate = inputFormat.sampleRate
        self.converterInputChannels = inputFormat.channelCount
        self.onPCMChunk = onPCMChunk
        self.onMicLevel = onMicLevel
    }

    func stop() {
        lock.lock()
        stopped = true
        pendingPCM.removeAll(keepingCapacity: false)
        pendingSilenceBytes = 0
        converter = nil
        lock.unlock()
    }

    func setMuted(_ isMuted: Bool) {
        lock.lock()
        muted = isMuted
        if isMuted {
            pendingPCM.removeAll(keepingCapacity: true)
            pendingSilenceBytes = 0
        }
        lock.unlock()
    }

    func setSpeakerphoneRoute(_ isSpeakerphone: Bool) {
        lock.lock()
        isSpeakerphoneRoute = isSpeakerphone
        if !isSpeakerphone {
            echoHoldUntilUptime = 0
            pendingSilenceBytes = 0
        }
        lock.unlock()
    }

    func setAssistantSpeaking(_ speaking: Bool, immediateRelease: Bool = false) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let wasSpeaking = assistantSpeaking
        assistantSpeaking = speaking
        if speaking {
            // Hard-lock speakerphone mic while Meeker is speaking & drop any pre-echo buffered frames.
            if !wasSpeaking && isSpeakerphoneRoute {
                pendingPCM.removeAll(keepingCapacity: true)
                pendingSilenceBytes = 0
            }
        } else if immediateRelease {
            echoHoldUntilUptime = 0
            pendingPCM.removeAll(keepingCapacity: true)
            pendingSilenceBytes = 0
        } else if wasSpeaking {
            // Hold pure silence through the acoustic reverberation tail after the final syllable plays.
            echoHoldUntilUptime = now + Self.speakerEchoTailSeconds
            pendingPCM.removeAll(keepingCapacity: true)
        }
        lock.unlock()
    }

    func process(buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0 else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let inputRate = max(1.0, buffer.format.sampleRate)
        let ratio = targetFormat.sampleRate / inputRate
        let targetBytesForBuffer = max(2, Int((Double(buffer.frameLength) * ratio).rounded()) * 2)

        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        let isMuted = muted
        let inEchoGuard = isSpeakerphoneRoute && (assistantSpeaking || now < echoHoldUntilUptime)
        if isMuted {
            let shouldEmit = (now - lastMeterUptime) >= Self.meterInterval
            if shouldEmit { lastMeterUptime = now }
            lock.unlock()
            if shouldEmit { onMicLevel(0) }
            return
        }
        if inEchoGuard {
            pendingPCM.removeAll(keepingCapacity: true)
            // Pace digital silence at exact 1x real-time (100ms per 3,200 bytes) instead of emitting
            // a full 100ms chunk on every ~21ms CoreAudio callback, and skip resampling/RMS entirely.
            pendingSilenceBytes += targetBytesForBuffer
            var silentCount = 0
            while pendingSilenceBytes >= Self.chunkByteSize {
                pendingSilenceBytes -= Self.chunkByteSize
                silentCount += 1
            }
            let shouldEmit = (now - lastMeterUptime) >= Self.meterInterval
            if shouldEmit { lastMeterUptime = now }
            lock.unlock()
            if shouldEmit { onMicLevel(0) }
            for _ in 0..<silentCount {
                onPCMChunk(Self.silentChunk)
            }
            return
        }
        pendingSilenceBytes = 0
        if converter == nil
            || converterInputSampleRate != buffer.format.sampleRate
            || converterInputChannels != buffer.format.channelCount {
            converter = AVAudioConverter(from: buffer.format, to: targetFormat)
            converterInputSampleRate = buffer.format.sampleRate
            converterInputChannels = buffer.format.channelCount
        }
        let conv = converter
        lock.unlock()

        guard let conv else { return }

        let estimatedFrames = AVAudioFrameCount(max(64, ceil(Double(buffer.frameLength) * ratio) + 32))
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: estimatedFrames) else { return }

        var supplied = false
        var convError: NSError?
        let status = conv.convert(to: outBuffer, error: &convError) { _, outStatus in
            if supplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            supplied = true
            outStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, convError == nil, outBuffer.frameLength > 0,
              let int16Ptr = outBuffer.int16ChannelData else { return }

        let sampleCount = Int(outBuffer.frameLength)
        let byteCount = sampleCount * 2
        let samples = int16Ptr[0]
        let chunk = Data(bytes: samples, count: byteCount)

        var framesToEmit: [Data] = []
        var shouldEmitMeter = false
        var hardLockedNow = false

        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        // Re-check echo guard inside lock right before emitting so any concurrent setAssistantSpeaking(true)
        // takes effect immediately without leaking a single speaker frame.
        let postNow = ProcessInfo.processInfo.systemUptime
        hardLockedNow = isSpeakerphoneRoute && (assistantSpeaking || postNow < echoHoldUntilUptime)
        if hardLockedNow {
            pendingPCM.removeAll(keepingCapacity: true)
            pendingSilenceBytes += byteCount
            while pendingSilenceBytes >= Self.chunkByteSize {
                pendingSilenceBytes -= Self.chunkByteSize
                framesToEmit.append(Self.silentChunk)
            }
        } else {
            pendingPCM.append(chunk)
            while pendingPCM.count >= Self.chunkByteSize {
                let frame = Data(pendingPCM.prefix(Self.chunkByteSize))
                pendingPCM.removeFirst(Self.chunkByteSize)
                framesToEmit.append(frame)
            }
        }
        if (postNow - lastMeterUptime) >= Self.meterInterval {
            lastMeterUptime = postNow
            shouldEmitMeter = true
        }
        lock.unlock()

        if shouldEmitMeter {
            if hardLockedNow {
                onMicLevel(0)
            } else {
                // Compute RMS directly from Int16 buffer without allocating a temporary [Float].
                var sumSquares: Double = 0
                let invMax = 1.0 / 32_768.0
                for i in 0..<sampleCount {
                    let s = Double(samples[i]) * invMax
                    sumSquares += s * s
                }
                let rms = sqrt(sumSquares / Double(max(1, sampleCount)))
                onMicLevel(min(1.0, max(0.0, rms * 3.6)))
            }
        }

        for frame in framesToEmit {
            onPCMChunk(frame)
        }
    }
}

/// Serializes off-main `AVAudioSession` deactivation with a generation counter so tearing down
/// VoiceProcessingIO never stalls `@MainActor` AND a queued deactivation cannot clobber a
/// newly started Live session or a synchronous cross-engine `.playAndRecord` handoff.
private final class LiveAudioSessionCoordinator: @unchecked Sendable {
    static let shared = LiveAudioSessionCoordinator()
    private let queue = DispatchQueue(label: "com.meeker.live.audiosession", qos: .userInitiated)
    private let lock = NSLock()
    private var generation: Int = 0

    func willActivate() {
        lock.withLock { generation += 1 }
    }

    /// Non-blocking `@MainActor`-friendly barrier that invalidates queued deactivations
    /// and suspends until any already-in-flight off-main `setActive(false)` completes.
    func awaitIdleAndActivate() async {
        lock.withLock { generation += 1 }
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume()
            }
        }
    }

    func deactivateOffMainIfCurrent() {
        let targetGen = lock.withLock { () -> Int in
            generation += 1
            return generation
        }
        DispatchQueue.main.async { [self] in
            guard self.lock.withLock({ self.generation == targetGen }) else { return }
            let current = AVAudioSession.sharedInstance()
            guard current.category == .playAndRecord, current.mode == .voiceChat else { return }
            self.queue.async { [self] in
                guard self.lock.withLock({ self.generation == targetGen }) else { return }
                let session = AVAudioSession.sharedInstance()
                if session.category == .playAndRecord, session.mode == .voiceChat {
                    try? session.setActive(false, options: .notifyOthersOnDeactivation)
                }
            }
        }
    }
}

private final class LiveSaveBackgroundTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var taskId: UIBackgroundTaskIdentifier = .invalid
    private var expiredBeforeSet = false

    func store(_ id: UIBackgroundTaskIdentifier) -> Bool {
        lock.withLock {
            if expiredBeforeSet {
                taskId = .invalid
                return false
            }
            taskId = id
            return true
        }
    }

    func takeForExpiration() -> UIBackgroundTaskIdentifier {
        lock.withLock {
            let id = taskId
            taskId = .invalid
            if id == .invalid { expiredBeforeSet = true }
            return id
        }
    }

    func take() -> UIBackgroundTaskIdentifier {
        lock.withLock {
            let id = taskId
            taskId = .invalid
            return id
        }
    }
}

/// Full-duplex Gemini 4 Live Companion engine over Meeker Cloud Run's /ws/live WebSocket bridge.
/// Uses Apple's hardware Voice Processing I/O (VP-IO) Acoustic Echo Cancellation + adaptive
/// speakerphone echo-tail gating so Meeker never hears or interrupts herself on speakerphone,
/// while preserving instant hands-free barge-in on headphones/AirPods.
@MainActor
@Observable
final class LiveCompanionEngine {
    enum ConnectionState: Equatable {
        case idle
        case connecting
        case connected
        case error(String)

        var isActive: Bool {
            self == .connecting || self == .connected
        }
    }

    var state: ConnectionState = .idle
    var isMuted = false
    var isAssistantSpeaking = false
    var isSpeakerphoneRoute = true
    var isVoiceProcessingActive = false
    var userAudioLevel: Double = 0
    var assistantAudioLevel: Double = 0
    var activeModel: String = "gemini-live"
    var activeVoiceName: String = "Aoede"
    var activeThinkingLevel: LiveThinkingLevel = .low
    var turns: [LiveTranscriptTurn] = []
    var interimUserText: String = ""
    var activeToolLabel: String?
    var liveActions: [ActionItem] = []
    var tutorialFocus: LiveTutorialFocusUpdate?
    var cameraEnabled = false

    var onActionUpsert: (@MainActor (ActionItem) -> Void)?
    var onSessionSaved: (@MainActor (MeekerSession) -> Void)?
    var onSessionSaveFailed: (@MainActor () -> Void)?
    var onDeviceToolRequest: (@MainActor (String, [String: Any]) async -> [String: Any])?
    var onCheckoffProgress: (@MainActor (LiveCheckoffSession) -> Void)?

    private static let reconnectBackoffMs: [Int] = [600, 1_400, 3_000, 5_500]
    private static let maxInFlightAudioSends = 8
    private static let maxInFlightVideoSends = 2
    private static let maxScheduledPlaybackBuffers = 64
    private static let assistantMeterInterval: TimeInterval = 0.065

    @ObservationIgnored private var wsSession: URLSession?
    @ObservationIgnored private var wsTask: URLSessionWebSocketTask?
    @ObservationIgnored private var receiveLoopTask: Task<Void, Never>?
    @ObservationIgnored private var pingLoopTask: Task<Void, Never>?
    @ObservationIgnored private var waitingForSave = false
    /// Retains self while waiting for the server's final `session_saved` archive response
    /// after `LiveCompanionSheet` dismisses, then clears in `tearDownInternal`.
    @ObservationIgnored private var pendingSaveRetainer: LiveCompanionEngine?
    @ObservationIgnored private var connectionGeneration = 0
    @ObservationIgnored private var consecutiveReconnectAttempts = 0
    @ObservationIgnored private var consecutivePingFailures = 0
    @ObservationIgnored private var unansweredPingCount = 0
    @ObservationIgnored private var inFlightAudioSends = 0
    @ObservationIgnored private var inFlightVideoSends = 0
    @ObservationIgnored private var expectingGoAwayReconnect = false
    @ObservationIgnored private var lastAssistantMeterUptime: TimeInterval = 0
    @ObservationIgnored private var audioEngine: AVAudioEngine?
    @ObservationIgnored private var playerNode: AVAudioPlayerNode?
    @ObservationIgnored private var playbackFormat: AVAudioFormat?
    @ObservationIgnored private var tapBridge: LiveMicAudioTapBridge?
    @ObservationIgnored nonisolated(unsafe) private var routeObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var configChangeObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var mediaResetObserver: NSObjectProtocol?
    @ObservationIgnored private var saveBackgroundTaskBox: LiveSaveBackgroundTaskBox?
    @ObservationIgnored private var configChangeDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var isAudioInterrupted = false
    @ObservationIgnored private var ownsActiveAudioSession = false
    private static var activeAudioEngineCount = 0
    @ObservationIgnored private var scheduledPlaybackBuffers = 0
    @ObservationIgnored private var playbackGeneration = 0
    @ObservationIgnored private var serverTurnInFlight = false
    @ObservationIgnored private var turnDrainWatchdogTask: Task<Void, Never>?
    @ObservationIgnored private var suppressAudioUntilUptime: TimeInterval = 0
    @ObservationIgnored private var activeAssistantTextTurnId: UUID?

    deinit {
        let nc = NotificationCenter.default
        if let obs = configChangeObserver { nc.removeObserver(obs) }
        if let obs = routeObserver { nc.removeObserver(obs) }
        if let obs = interruptionObserver { nc.removeObserver(obs) }
        if let obs = mediaResetObserver { nc.removeObserver(obs) }
    }

    func start(
        requestProvider: @escaping @MainActor (Bool) async throws -> URLRequest,
        voiceName: String,
        thinkingLevel: LiveThinkingLevel,
        timeZone: String,
        cameraEnabled: Bool = false,
        deviceCalendarEvents: [[String: Any]] = [],
        deviceCalendarNames: [String] = [],
        deviceReminders: [[String: Any]] = [],
        deviceReminderLists: [[String: Any]] = [],
        defaultReminderListName: String? = nil,
        tutorialContext: LiveTutorialContext? = nil,
        tutorialDrillMode: TutorialDrillMode? = nil,
        tutorialProtocolStandard: String? = nil,
        audioContext: LiveAudioContext? = nil,
        slidesContext: LiveSlidesContext? = nil,
        preserveTurns: Bool = false
    ) async {
        // Always tear down any prior stale/wedged connection cleanly before starting fresh.
        tearDownInternal(finalState: .connecting)
        connectionGeneration += 1
        let gen = connectionGeneration

        state = .connecting
        if !preserveTurns { isMuted = false }
        isAssistantSpeaking = false
        userAudioLevel = 0
        assistantAudioLevel = 0
        if !preserveTurns {
            turns = []
            liveActions = []
        }
        activeAssistantTextTurnId = nil
        interimUserText = ""
        activeToolLabel = nil
        activeVoiceName = voiceName
        activeThinkingLevel = thinkingLevel
        self.cameraEnabled = cameraEnabled

        let micGranted = await AVAudioApplication.requestRecordPermission()
        guard gen == connectionGeneration else { return }
        guard micGranted else {
            state = .error("Microphone permission is required for Live Companion. Enable it in iOS Settings → Meeker.")
            return
        }

        await LiveAudioSessionCoordinator.shared.awaitIdleAndActivate()
        guard gen == connectionGeneration else { return }
        do {
            try startAudioPipeline()
        } catch {
            state = .error("Audio setup failed: \(error.localizedDescription)")
            return
        }

        var startPayload: [String: Any] = [
            "type": "start",
            "voiceName": voiceName,
            "thinkingLevel": thinkingLevel.rawValue,
            "timeZone": timeZone,
            "cameraEnabled": cameraEnabled,
        ]
        if !deviceCalendarEvents.isEmpty {
            startPayload["deviceCalendarEvents"] = deviceCalendarEvents
        }
        if !deviceCalendarNames.isEmpty {
            startPayload["deviceCalendarNames"] = deviceCalendarNames
        }
        if !deviceReminders.isEmpty {
            startPayload["deviceReminders"] = deviceReminders
        }
        if !deviceReminderLists.isEmpty {
            startPayload["deviceReminderLists"] = deviceReminderLists
        }
        if let defaultReminderListName, !defaultReminderListName.isEmpty {
            startPayload["defaultReminderListName"] = defaultReminderListName
        }
        if let tutorialContext {
            var tutObj: [String: Any] = ["reportId": tutorialContext.reportId]
            if let vid = tutorialContext.variantId, !vid.isEmpty {
                tutObj["variantId"] = vid
            }
            if let pid = tutorialContext.problemId, !pid.isEmpty {
                tutObj["problemId"] = pid
            }
            if let tutorialDrillMode {
                tutObj["drillMode"] = tutorialDrillMode.rawValue
            }
            if let std = tutorialProtocolStandard?.trimmingCharacters(in: .whitespacesAndNewlines), !std.isEmpty {
                tutObj["protocolStandard"] = std
            }
            startPayload["tutorialContext"] = tutObj
        } else if tutorialDrillMode == .scenarioCheckoff || (tutorialProtocolStandard?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) {
            var tutObj: [String: Any] = [:]
            if let tutorialDrillMode {
                tutObj["drillMode"] = tutorialDrillMode.rawValue
            }
            if let std = tutorialProtocolStandard?.trimmingCharacters(in: .whitespacesAndNewlines), !std.isEmpty {
                tutObj["protocolStandard"] = std
            }
            startPayload["tutorialContext"] = tutObj
        }

        if let audioContext {
            var audObj: [String: Any] = [
                "reportId": audioContext.reportId,
                "title": audioContext.title,
                "format": audioContext.format.rawValue,
                "pausedAtSeconds": audioContext.pausedAtSeconds,
                "transcriptExcerpt": audioContext.transcriptExcerpt,
            ]
            if let vid = audioContext.variantId, !vid.isEmpty {
                audObj["variantId"] = vid
            }
            if let ch = audioContext.currentChapter, !ch.isEmpty {
                audObj["currentChapter"] = ch
            }
            if let sp = audioContext.currentSpeaker, !sp.isEmpty {
                audObj["currentSpeaker"] = sp
            }
            if let hv = audioContext.hostVoices, !hv.isEmpty {
                audObj["hostVoices"] = hv
            }
            startPayload["audioContext"] = audObj
        }
        if let slidesContext {
            var slObj: [String: Any] = [
                "reportId": slidesContext.reportId,
                "deckTitle": slidesContext.deckTitle,
                "activeSlideIndex": slidesContext.activeSlideIndex,
                "totalSlides": slidesContext.totalSlides,
                "slideTitle": slidesContext.slideTitle,
                "slideBullets": slidesContext.slideBullets,
                "speakerNotes": slidesContext.speakerNotes,
            ]
            if let vid = slidesContext.variantId, !vid.isEmpty {
                slObj["variantId"] = vid
            }
            if let arc = slidesContext.narrativeArcName, !arc.isEmpty {
                slObj["narrativeArcName"] = arc
            }
            startPayload["slidesContext"] = slObj
        }

        await openWebSocket(
            generation: gen,
            forceRefresh: false,
            requestProvider: requestProvider,
            startPayload: startPayload
        )
    }

    private func openWebSocket(
        generation gen: Int,
        forceRefresh: Bool,
        requestProvider: @escaping @MainActor (Bool) async throws -> URLRequest,
        startPayload: [String: Any]
    ) async {
        guard gen == connectionGeneration else { return }

        let request: URLRequest
        do {
            request = try await requestProvider(forceRefresh)
        } catch {
            guard gen == connectionGeneration else { return }
            await scheduleReconnectOrTearDown(
                generation: gen,
                error: error,
                errorPrefix: "Connection setup failed",
                requestProvider: requestProvider,
                startPayload: startPayload
            )
            return
        }
        guard gen == connectionGeneration else { return }

        // Dedicated ephemeral URLSession prevents CFNetwork shared-pool socket reuse bugs across rapid enter/exit cycles.
        wsTask?.cancel(with: .normalClosure, reason: nil)
        wsTask = nil
        wsSession?.invalidateAndCancel()
        wsSession = nil
        consecutivePingFailures = 0
        unansweredPingCount = 0
        inFlightAudioSends = 0
        inFlightVideoSends = 0
        expectingGoAwayReconnect = false

        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpShouldUsePipelining = false
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 30
        cfg.waitsForConnectivity = true
        let session = URLSession(configuration: cfg)
        let task = session.webSocketTask(with: request)
        self.wsSession = session
        self.wsTask = task
        task.resume()

        sendJSON(startPayload)

        receiveLoopTask?.cancel()
        receiveLoopTask = Task { [weak self] in
            await self?.runReceiveLoop(
                task: task,
                generation: gen,
                requestProvider: requestProvider,
                startPayload: startPayload
            )
        }

        pingLoopTask?.cancel()
        pingLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(12))
                guard !Task.isCancelled, let self, self.connectionGeneration == gen, self.wsTask === task else { return }
                guard self.state == .connected else { continue }

                // If two consecutive keepalive pings went completely unanswered (~24s half-open cellular blackhole),
                // cancel the stale socket so runReceiveLoop triggers an immediate clean reconnect.
                if self.unansweredPingCount >= 2 {
                    self.unansweredPingCount = 0
                    self.consecutivePingFailures = 0
                    task.cancel(with: .goingAway, reason: nil)
                    return
                }
                self.unansweredPingCount += 1

                task.sendPing { [weak self] pingError in
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.connectionGeneration == gen,
                              self.wsTask === task,
                              self.state == .connected else { return }
                        if let pingError {
                            self.consecutivePingFailures += 1
                            if self.consecutivePingFailures >= 2 || Self.isFatalPingError(pingError) {
                                self.consecutivePingFailures = 0
                                self.unansweredPingCount = 0
                                task.cancel(with: .goingAway, reason: nil)
                            }
                        } else {
                            self.consecutivePingFailures = 0
                            self.unansweredPingCount = 0
                        }
                    }
                }
            }
        }
    }

    func stop() {
        // End and onDisappear both call stop. Release the microphone immediately,
        // but keep the receive loop alive for the server's final archive response.
        guard !waitingForSave else { return }
        guard state == .connected, wsTask != nil else {
            connectionGeneration += 1
            tearDownInternal(finalState: .idle)
            return
        }
        waitingForSave = true
        pendingSaveRetainer = self
        state = .idle
        pingLoopTask?.cancel()
        beginSaveBackgroundTask()
        stopAudioPipeline()
        sendJSON(["type": "stop"])
        let gen = connectionGeneration
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard let self, self.connectionGeneration == gen, self.waitingForSave else { return }
            self.tearDownInternal(finalState: .idle)
        }
    }

    private func beginSaveBackgroundTask() {
        endSaveBackgroundTask()
        let box = LiveSaveBackgroundTaskBox()
        let id = UIApplication.shared.beginBackgroundTask(withName: "meeker.live.save") { [weak self] in
            let expiredId = box.takeForExpiration()
            if expiredId != .invalid {
                UIApplication.shared.endBackgroundTask(expiredId)
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.saveBackgroundTaskBox === box {
                    self.saveBackgroundTaskBox = nil
                }
                if self.waitingForSave {
                    self.tearDownInternal(finalState: .idle)
                }
            }
        }
        guard id != .invalid else { return }
        if box.store(id) {
            saveBackgroundTaskBox = box
        } else {
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    private func endSaveBackgroundTask() {
        guard let box = saveBackgroundTaskBox else { return }
        saveBackgroundTaskBox = nil
        let id = box.take()
        if id != .invalid {
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    func toggleMute() {
        let currentState = LiveAudioInterruptionPolicy.State(
            isInterrupted: isAudioInterrupted,
            isMuted: isMuted,
            activeToolLabel: activeToolLabel
        )
        let decision = LiveAudioInterruptionPolicy.decisionForMuteTap(
            state: currentState,
            sessionActive: state.isActive,
            isAssistantSpeaking: isAssistantSpeaking,
            hasPendingUserSpeech: !interimUserText.isEmpty || userAudioLevel > 0.02
        )
        switch decision {
        case .attemptInterruptionResume:
            resumeAudioAfterInterruption(unmuteOnSuccess: true)
        case .toggleMute(let nextMuted, let flushUserSpeech):
            isMuted = nextMuted
            tapBridge?.setMuted(nextMuted)
            if nextMuted {
                userAudioLevel = 0
                // Only flush audioStreamEnd when muting right after active user speech;
                // muting while Meeker is working or silent must not commit room noise as a new turn.
                if flushUserSpeech {
                    sendJSON(["type": "audio_end"])
                }
            }
        }
    }

    private func resumeAudioAfterInterruption(unmuteOnSuccess: Bool) {
        guard state.isActive else { return }
        var engineRunning = false
        let session = AVAudioSession.sharedInstance()

        // Reactivate AVAudioSession before touching the paused engine or observers so tapping Mute
        // during an active phone call never tears down `interruptionObserver` before `.ended(.shouldResume)`.
        let sessionActivated: Bool
        do {
            LiveAudioSessionCoordinator.shared.willActivate()
            try session.setActive(true, options: .notifyOthersOnDeactivation)
            sessionActivated = true
        } catch {
            sessionActivated = false
        }

        if sessionActivated {
            do {
                if let engine = audioEngine {
                    try engine.start()
                    if engine.isRunning {
                        let nowSpeaker = Self.detectSpeakerphoneRoute(session)
                        isSpeakerphoneRoute = nowSpeaker
                        tapBridge?.setSpeakerphoneRoute(nowSpeaker)
                        playerNode?.play()
                        engineRunning = true
                    } else {
                        try startAudioPipeline()
                        engineRunning = audioEngine?.isRunning == true
                    }
                } else {
                    try startAudioPipeline()
                    engineRunning = audioEngine?.isRunning == true
                }
            } catch {
                do {
                    try startAudioPipeline()
                    engineRunning = audioEngine?.isRunning == true
                } catch {
                    engineRunning = false
                }
            }
            if !engineRunning, state.isActive {
                installInterruptionObserver(on: session)
            }
        }

        let currentState = LiveAudioInterruptionPolicy.State(
            isInterrupted: isAudioInterrupted,
            isMuted: isMuted,
            activeToolLabel: activeToolLabel
        )
        let nextState = LiveAudioInterruptionPolicy.applyingResumeOutcome(
            to: currentState,
            engineRunning: engineRunning,
            unmuteOnSuccess: unmuteOnSuccess
        )
        isAudioInterrupted = nextState.isInterrupted
        isMuted = nextState.isMuted
        activeToolLabel = nextState.activeToolLabel
        tapBridge?.setMuted(nextState.isMuted)
    }

    private func clearActiveToolLabel() {
        activeToolLabel = isAudioInterrupted ? LiveAudioInterruptionPolicy.manualResumeBanner : nil
    }

    func sendTextNudge(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, state == .connected else { return }
        sendJSON(["type": "text", "text": trimmed])
    }

    func sendVideoFrame(_ jpegData: Data) {
        guard state == .connected, cameraEnabled, !jpegData.isEmpty, let task = wsTask else { return }
        guard inFlightVideoSends < Self.maxInFlightVideoSends else { return }
        inFlightVideoSends += 1
        let gen = connectionGeneration
        Task.detached(priority: .utility) { [weak self] in
            let payload: [String: Any] = [
                "type": "video",
                "mimeType": "image/jpeg",
                "data": jpegData.base64EncodedString(),
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: payload),
                  let text = String(data: data, encoding: .utf8) else {
                await MainActor.run {
                    if let self, self.connectionGeneration == gen {
                        self.inFlightVideoSends = max(0, self.inFlightVideoSends - 1)
                    }
                }
                return
            }
            task.send(.string(text)) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.connectionGeneration == gen else { return }
                    self.inFlightVideoSends = max(0, self.inFlightVideoSends - 1)
                }
            }
        }
    }

    func setCameraEnabled(_ enabled: Bool) {
        cameraEnabled = enabled
        guard state == .connected else { return }
        sendJSON(["type": "camera_state", "enabled": enabled])
    }

    /// Lets the user immediately cut Meeker off mid-sentence (e.g., tapping the glowing orb)
    /// and open the mic cleanly with zero echo-tail delay.
    func manualInterrupt() {
        guard isAssistantSpeaking else { return }
        MeekerHaptics.lightTap()
        suppressAudioUntilUptime = ProcessInfo.processInfo.systemUptime + 0.85
        interruptAssistantPlayback(immediateMicRelease: true)
    }

    // MARK: - Full-Duplex CoreAudio Pipeline (Hardware VP-IO AEC: 16kHz Mic In / 24kHz Speaker Out)

    private static func detectSpeakerphoneRoute(_ session: AVAudioSession) -> Bool {
        let outputs = session.currentRoute.outputs
        guard !outputs.isEmpty else { return true }
        let isolatedPorts: Set<AVAudioSession.Port> = [
            .headphones,
            .bluetoothHFP,
            .bluetoothA2DP,
            .bluetoothLE,
            .usbAudio,
            .carAudio,
            .airPlay,
        ]
        if outputs.contains(where: { isolatedPorts.contains($0.portType) }) {
            return false
        }
        return true
    }

    private func startAudioPipeline() throws {
        stopAudioPipeline(deactivateSession: false)

        AudioBriefPlayer.shared.stop()
        LiveAudioSessionCoordinator.shared.willActivate()
        let session = AVAudioSession.sharedInstance()
        // CRITICAL: Do NOT include .allowBluetoothA2DP with .voiceChat — A2DP is output-only and
        // forces split input/output audio clocks, disabling hardware Acoustic Echo Cancellation (AEC).
        try session.setCategory(
            .playAndRecord,
            mode: .voiceChat,
            options: [.defaultToSpeaker, .meekerBluetoothHFP]
        )
        // Prefer 48kHz — Apple VoiceProcessingIO hardware AEC's native DSP rate (resampling to/from
        // 16kHz & 24kHz happens cleanly in CoreAudio/AVAudioConverter).
        try? session.setPreferredSampleRate(48_000)
        try? session.setPreferredIOBufferDuration(0.02)
        try session.setActive(true, options: .notifyOthersOnDeactivation)
        if !ownsActiveAudioSession {
            ownsActiveAudioSession = true
            Self.activeAudioEngineCount += 1
        }

        let speakerRoute = Self.detectSpeakerphoneRoute(session)
        self.isSpeakerphoneRoute = speakerRoute

        let engine = AVAudioEngine()
        let inputNode = engine.inputNode

        // CRITICAL: AVAudioSession.mode = .voiceChat alone does NOT enable AEC on AVAudioEngine!
        // We MUST explicitly switch inputNode to Apple's hardware VoiceProcessingIO (VP-IO) audio unit
        // BEFORE attaching/connecting nodes or querying bus formats.
        do {
            try inputNode.setVoiceProcessingEnabled(true)
            inputNode.isVoiceProcessingBypassed = false
            inputNode.isVoiceProcessingAGCEnabled = true
            inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(
                enableAdvancedDucking: false,
                duckingLevel: .min
            )
            self.isVoiceProcessingActive = true
        } catch {
            self.isVoiceProcessingActive = false
        }

        let player = AVAudioPlayerNode()
        let outFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 24_000,
            channels: 1,
            interleaved: false
        )!

        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: outFormat)
        // Ensure mainMixerNode is explicitly connected to outputNode inside the VP-IO graph so the
        // hardware echo canceller receives the exact playback reference signal.
        _ = engine.outputNode

        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            stopAudioPipeline()
            throw NSError(
                domain: "MeekerLiveAudio",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "No active microphone input format (0 Hz)."]
            )
        }

        let bridge = LiveMicAudioTapBridge(
            inputFormat: inputFormat,
            isSpeakerphoneRoute: speakerRoute,
            onPCMChunk: { [weak self] pcm16 in
                Task { @MainActor [weak self] in
                    self?.sendBinaryAudio(pcm16)
                }
            },
            onMicLevel: { [weak self] level in
                Task { @MainActor [weak self] in
                    self?.userAudioLevel = level
                }
            }
        )
        bridge.setMuted(isMuted)
        self.tapBridge = bridge

        Self.installTapOffMain(on: inputNode, bridge: bridge)

        do {
            engine.prepare()
            try engine.start()
            player.play()
        } catch {
            bridge.stop()
            player.stop()
            engine.stop()
            inputNode.removeTap(onBus: 0)
            engine.reset()
            self.tapBridge = nil
            stopAudioPipeline()
            throw error
        }

        self.audioEngine = engine
        self.playerNode = player
        self.playbackFormat = outFormat

        // Track AirPods / headphone / speakerphone route changes dynamically during the live call.
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let nowSpeaker = Self.detectSpeakerphoneRoute(AVAudioSession.sharedInstance())
                self.isSpeakerphoneRoute = nowSpeaker
                self.tapBridge?.setSpeakerphoneRoute(nowSpeaker)
            }
        }

        // Recover cleanly when hardware route or Bluetooth HFP sample-rate switches stop AVAudioEngine
        // (e.g., AirPods connected/disconnected mid-call) so Live Voice never silently loses audio.
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAudioEngineConfigurationChange()
            }
        }

        // Cleanly pause & recover audio engine if a phone call or Siri interrupts Live Companion.
        installInterruptionObserver(on: session)

        // Rebuild VoiceProcessingIO cleanly if mediaserverd resets mid-session.
        mediaResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMediaServicesReset()
            }
        }
    }

    private func installInterruptionObserver(on session: AVAudioSession) {
        if let existing = interruptionObserver {
            NotificationCenter.default.removeObserver(existing)
            interruptionObserver = nil
        }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOpts = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, let rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
                switch type {
                case .began:
                    self.isAudioInterrupted = true
                    // Flush stale pre-call playback buffers and release speakerphone echo lock before pausing
                    // (isAudioInterrupted == true ensures interruptAssistantPlayback never calls player.play()).
                    self.interruptAssistantPlayback(immediateMicRelease: true)
                    self.audioEngine?.pause()
                    self.activeToolLabel = LiveAudioInterruptionPolicy.interruptedBanner
                case .ended:
                    let shouldResume = rawOpts.map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? true
                    guard shouldResume, self.state.isActive else {
                        // Keep `isAudioInterrupted = true` while engine remains paused so incoming WS audio
                        // never calls `player.play()` on a stopped AVAudioEngine (`SIGABRT`).
                        if self.state.isActive {
                            self.activeToolLabel = LiveAudioInterruptionPolicy.manualResumeBanner
                        }
                        return
                    }
                    self.resumeAudioAfterInterruption(unmuteOnSuccess: false)
                @unknown default:
                    break
                }
            }
        }
    }

    private func handleAudioEngineConfigurationChange() {
        guard state.isActive, !isAudioInterrupted else { return }
        let nowSpeaker = Self.detectSpeakerphoneRoute(AVAudioSession.sharedInstance())
        isSpeakerphoneRoute = nowSpeaker
        tapBridge?.setSpeakerphoneRoute(nowSpeaker)

        let gen = connectionGeneration
        configChangeDebounceTask?.cancel()
        configChangeDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self,
                  !Task.isCancelled,
                  self.connectionGeneration == gen,
                  self.state.isActive,
                  !self.isAudioInterrupted else { return }
            self.configChangeDebounceTask = nil

            let updatedSpeaker = Self.detectSpeakerphoneRoute(AVAudioSession.sharedInstance())
            self.isSpeakerphoneRoute = updatedSpeaker
            self.tapBridge?.setSpeakerphoneRoute(updatedSpeaker)

            if !(self.audioEngine?.isRunning ?? false) {
                await LiveAudioSessionCoordinator.shared.awaitIdleAndActivate()
                guard !Task.isCancelled,
                      self.connectionGeneration == gen,
                      self.state.isActive,
                      !self.isAudioInterrupted else { return }
                do {
                    try self.startAudioPipeline()
                } catch {
                    // Hardware routes (e.g., Bluetooth HFP profile negotiation) may still be settling; retry once.
                    try? await Task.sleep(for: .milliseconds(250))
                    guard !Task.isCancelled,
                          self.connectionGeneration == gen,
                          self.state.isActive,
                          !self.isAudioInterrupted else { return }
                    await LiveAudioSessionCoordinator.shared.awaitIdleAndActivate()
                    guard !Task.isCancelled,
                          self.connectionGeneration == gen,
                          self.state.isActive,
                          !self.isAudioInterrupted else { return }
                    if !(self.audioEngine?.isRunning ?? false) {
                        try? self.startAudioPipeline()
                    }
                }
            } else if let player = self.playerNode, !player.isPlaying {
                player.play()
            }
        }
    }

    private func handleMediaServicesReset() {
        guard state.isActive else { return }
        let gen = connectionGeneration
        let wasInterrupted = isAudioInterrupted
        stopAudioPipeline(deactivateSession: false)
        if wasInterrupted {
            isAudioInterrupted = true
            activeToolLabel = LiveAudioInterruptionPolicy.manualResumeBanner
            installInterruptionObserver(on: AVAudioSession.sharedInstance())
            return
        }
        configChangeDebounceTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await LiveAudioSessionCoordinator.shared.awaitIdleAndActivate()
            guard !Task.isCancelled, self.connectionGeneration == gen, self.state.isActive else { return }
            do {
                try self.startAudioPipeline()
            } catch {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled, self.connectionGeneration == gen, self.state.isActive else { return }
                await LiveAudioSessionCoordinator.shared.awaitIdleAndActivate()
                guard !Task.isCancelled, self.connectionGeneration == gen, self.state.isActive else { return }
                do {
                    try self.startAudioPipeline()
                } catch {
                    self.isAudioInterrupted = true
                    self.activeToolLabel = LiveAudioInterruptionPolicy.manualResumeBanner
                    self.installInterruptionObserver(on: AVAudioSession.sharedInstance())
                }
            }
        }
    }

    private nonisolated static func installTapOffMain(
        on inputNode: AVAudioInputNode,
        bridge: LiveMicAudioTapBridge
    ) {
        // Pass format: nil so CoreAudio uses the exact negotiated VP-IO bus format without format-mismatch crashes.
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { buffer, _ in
            bridge.process(buffer: buffer)
        }
    }

    private func stopAudioPipeline(deactivateSession: Bool = true) {
        configChangeDebounceTask?.cancel()
        configChangeDebounceTask = nil
        if let obs = configChangeObserver {
            NotificationCenter.default.removeObserver(obs)
            configChangeObserver = nil
        }
        if let obs = routeObserver {
            NotificationCenter.default.removeObserver(obs)
            routeObserver = nil
        }
        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
            interruptionObserver = nil
        }
        if let obs = mediaResetObserver {
            NotificationCenter.default.removeObserver(obs)
            mediaResetObserver = nil
        }
        tapBridge?.stop()
        tapBridge = nil
        playerNode?.stop()
        if let engine = audioEngine {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            engine.reset()
        }
        audioEngine = nil
        playerNode = nil
        playbackFormat = nil
        playbackGeneration += 1
        serverTurnInFlight = false
        turnDrainWatchdogTask?.cancel()
        turnDrainWatchdogTask = nil
        suppressAudioUntilUptime = 0
        scheduledPlaybackBuffers = 0
        isAssistantSpeaking = false
        isVoiceProcessingActive = false
        userAudioLevel = 0
        assistantAudioLevel = 0
        if ownsActiveAudioSession {
            ownsActiveAudioSession = false
            Self.activeAudioEngineCount = max(0, Self.activeAudioEngineCount - 1)
            if deactivateSession && Self.activeAudioEngineCount == 0 {
                LiveAudioSessionCoordinator.shared.deactivateOffMainIfCurrent()
            }
        }
    }

    private func enqueueAssistantAudio(base64PCM24k: String) {
        guard ProcessInfo.processInfo.systemUptime >= suppressAudioUntilUptime else { return }
        // Guard against AVAudioPlayerNode.play() NSException (SIGABRT) whenever AVAudioEngine is paused/stopped
        // during phone calls, Siri interruptions, or Bluetooth route-change rebuilds.
        guard !isAudioInterrupted,
              let engine = audioEngine, engine.isRunning,
              let player = playerNode,
              let format = playbackFormat else { return }
        guard scheduledPlaybackBuffers < Self.maxScheduledPlaybackBuffers else { return }
        guard let pcmData = Data(base64Encoded: base64PCM24k),
              !pcmData.isEmpty else { return }

        let floats = PCM16AudioCodec.decodePCM16ToFloat32(pcmData)
        guard !floats.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(floats.count)) else {
            return
        }
        buffer.frameLength = AVAudioFrameCount(floats.count)
        var sumSquares: Double = 0
        if let channel = buffer.floatChannelData?[0] {
            floats.withUnsafeBufferPointer { src in
                guard let base = src.baseAddress else { return }
                channel.update(from: base, count: floats.count)
                for i in 0..<floats.count {
                    let s = Double(base[i])
                    sumSquares += s * s
                }
            }
        }

        let now = ProcessInfo.processInfo.systemUptime
        if (now - lastAssistantMeterUptime) >= Self.assistantMeterInterval {
            lastAssistantMeterUptime = now
            let rms = sqrt(sumSquares / Double(max(1, floats.count)))
            assistantAudioLevel = min(1.0, max(0.0, rms * 3.6))
        }
        scheduledPlaybackBuffers += 1
        serverTurnInFlight = true
        turnDrainWatchdogTask?.cancel()
        turnDrainWatchdogTask = nil
        isAssistantSpeaking = true
        tapBridge?.setAssistantSpeaking(true)

        if !player.isPlaying, engine.isRunning {
            player.play()
        }

        let gen = playbackGeneration
        // CRITICAL: Use .dataPlayedBack (NOT default .dataConsumed) AND require serverTurnInFlight == false
        // before releasing the speakerphone echo lock, so neither tail syllables nor network jitter
        // between audio chunks can EVER open the mic while Meeker is still mid-reply!
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.playbackGeneration == gen else { return }
                self.scheduledPlaybackBuffers = max(0, self.scheduledPlaybackBuffers - 1)
                if self.scheduledPlaybackBuffers == 0 {
                    self.finishAssistantTurnIfDrained()
                    if self.serverTurnInFlight {
                        // Safety watchdog: if server pauses >2.2s with no more audio chunks and no turn_complete
                        // (e.g., mid-tool silence), release the mic cleanly so the user is never stuck waiting.
                        self.turnDrainWatchdogTask?.cancel()
                        self.turnDrainWatchdogTask = Task { [weak self] in
                            try? await Task.sleep(for: .milliseconds(2_200))
                            guard let self, !Task.isCancelled, self.playbackGeneration == gen,
                                  self.scheduledPlaybackBuffers == 0 else { return }
                            self.serverTurnInFlight = false
                            self.finishAssistantTurnIfDrained()
                        }
                    }
                }
            }
        }
    }

    private func finishAssistantTurnIfDrained() {
        guard scheduledPlaybackBuffers == 0, !serverTurnInFlight else { return }
        turnDrainWatchdogTask?.cancel()
        turnDrainWatchdogTask = nil
        isAssistantSpeaking = false
        assistantAudioLevel = 0
        tapBridge?.setAssistantSpeaking(false)
    }

    private func interruptAssistantPlayback(immediateMicRelease: Bool = false) {
        guard let player = playerNode else { return }
        playbackGeneration += 1
        serverTurnInFlight = false
        turnDrainWatchdogTask?.cancel()
        turnDrainWatchdogTask = nil
        player.stop()
        if !isAudioInterrupted, audioEngine?.isRunning == true {
            player.play()
        }
        scheduledPlaybackBuffers = 0
        isAssistantSpeaking = false
        assistantAudioLevel = 0
        tapBridge?.setAssistantSpeaking(false, immediateRelease: immediateMicRelease)
    }

    // MARK: - WebSocket Transport

    private func sendBinaryAudio(_ pcm16: Data) {
        guard state == .connected, !isMuted, let task = wsTask else { return }
        guard inFlightAudioSends < Self.maxInFlightAudioSends else { return }
        inFlightAudioSends += 1
        let gen = connectionGeneration
        task.send(.data(pcm16)) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.connectionGeneration == gen else { return }
                self.inFlightAudioSends = max(0, self.inFlightAudioSends - 1)
            }
        }
    }

    private func sendJSON(_ obj: [String: Any]) {
        guard let task = wsTask,
              let data = try? JSONSerialization.data(withJSONObject: obj),
              let text = String(data: data, encoding: .utf8) else { return }
        task.send(.string(text)) { _ in }
    }

    private func runReceiveLoop(
        task: URLSessionWebSocketTask,
        generation gen: Int,
        requestProvider: @escaping @MainActor (Bool) async throws -> URLRequest,
        startPayload: [String: Any]
    ) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()
                guard gen == connectionGeneration, self.wsTask === task else { return }
                switch message {
                case .string(let text):
                    handleServerJSON(text, generation: gen)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        handleServerJSON(text, generation: gen)
                    }
                @unknown default:
                    break
                }
            } catch {
                guard !Task.isCancelled, gen == connectionGeneration, self.wsTask === task else { return }
                if waitingForSave {
                    tearDownInternal(finalState: .idle)
                    return
                }
                await scheduleReconnectOrTearDown(
                    generation: gen,
                    error: error,
                    errorPrefix: "Connection lost",
                    requestProvider: requestProvider,
                    startPayload: startPayload
                )
                return
            }
        }
    }

    private func scheduleReconnectOrTearDown(
        generation gen: Int,
        error: Error,
        errorPrefix: String,
        requestProvider: @escaping @MainActor (Bool) async throws -> URLRequest,
        startPayload: [String: Any]
    ) async {
        guard !Task.isCancelled, gen == connectionGeneration else { return }

        let canRetry = state.isActive
            && !Self.isNonRetryableFatalError(error)
            && consecutiveReconnectAttempts < Self.reconnectBackoffMs.count

        guard canRetry else {
            if state.isActive {
                tearDownInternal(finalState: .error("\(errorPrefix): \(error.localizedDescription)"))
            }
            return
        }

        let delayMs = Self.reconnectBackoffMs[consecutiveReconnectAttempts]
        consecutiveReconnectAttempts += 1

        // Keep transcript (`turns`), `liveActions`, `cameraEnabled`, and the CoreAudio VP-IO pipeline intact;
        // cleanly pause any partial assistant playback and release the speakerphone echo lock.
        interruptAssistantPlayback(immediateMicRelease: true)
        interimUserText = ""
        state = .connecting
        activeToolLabel = "Reconnecting Live Companion..."

        // Clean up only the dead socket & ping loop during backoff sleep.
        pingLoopTask?.cancel()
        pingLoopTask = nil
        consecutivePingFailures = 0
        unansweredPingCount = 0
        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil
        wsSession?.invalidateAndCancel()
        wsSession = nil

        try? await Task.sleep(for: .milliseconds(delayMs))
        guard !Task.isCancelled, gen == connectionGeneration, state.isActive else { return }

        var reconnectPayload = startPayload
        reconnectPayload["cameraEnabled"] = cameraEnabled

        await openWebSocket(
            generation: gen,
            forceRefresh: true,
            requestProvider: requestProvider,
            startPayload: reconnectPayload
        )
    }

    private static func isNonRetryableFatalError(_ error: Error) -> Bool {
        if let apiError = error as? MeekerAPIError {
            switch apiError {
            case .invalidURL:
                return true
            case .httpError(let code, _):
                // 401 may recover with forceRefresh, 408/429/5xx are transient;
                // other 4xx errors indicate non-retryable configuration or authorization issues.
                return (400...499).contains(code) && code != 401 && code != 408 && code != 429
            case .offline, .rateLimited, .decodingError:
                return false
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .badURL,
                 .unsupportedURL,
                 .appTransportSecurityRequiresSecureConnection,
                 .serverCertificateHasBadDate,
                 .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot,
                 .serverCertificateNotYetValid,
                 .clientCertificateRejected,
                 .clientCertificateRequired:
                return true
            default:
                return false
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            switch nsError.code {
            case NSURLErrorBadURL,
                 NSURLErrorUnsupportedURL,
                 NSURLErrorAppTransportSecurityRequiresSecureConnection,
                 NSURLErrorServerCertificateHasBadDate,
                 NSURLErrorServerCertificateUntrusted,
                 NSURLErrorServerCertificateHasUnknownRoot,
                 NSURLErrorServerCertificateNotYetValid,
                 NSURLErrorClientCertificateRejected,
                 NSURLErrorClientCertificateRequired:
                return true
            default:
                return false
            }
        }
        return false
    }

    private static func isFatalPingError(_ error: Error) -> Bool {
        if let posixError = error as? POSIXError {
            switch posixError.code {
            case .EBADF, .EPIPE, .ENETDOWN, .ENETUNREACH, .ENETRESET,
                 .ECONNABORTED, .ECONNRESET, .ENOTCONN, .ESHUTDOWN,
                 .ETIMEDOUT, .EHOSTDOWN, .EHOSTUNREACH:
                return true
            default:
                return false
            }
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut,
                 .cannotFindHost,
                 .cannotConnectToHost,
                 .networkConnectionLost,
                 .dnsLookupFailed,
                 .notConnectedToInternet,
                 .internationalRoamingOff,
                 .callIsActive,
                 .dataNotAllowed,
                 .secureConnectionFailed,
                 .badServerResponse,
                 .zeroByteResource:
                return true
            default:
                return false
            }
        }
        let nsError = error as NSError
        if nsError.domain == NSPOSIXErrorDomain {
            let fatalPOSIXCodes: Set<Int> = [
                Int(EBADF), Int(EPIPE), Int(ENETDOWN), Int(ENETUNREACH), Int(ENETRESET),
                Int(ECONNABORTED), Int(ECONNRESET), Int(ENOTCONN), Int(ESHUTDOWN),
                Int(ETIMEDOUT), Int(EHOSTDOWN), Int(EHOSTUNREACH),
            ]
            if fatalPOSIXCodes.contains(nsError.code) {
                return true
            }
        } else if nsError.domain == NSURLErrorDomain {
            let fatalURLCodes: Set<Int> = [
                NSURLErrorTimedOut,
                NSURLErrorCannotFindHost,
                NSURLErrorCannotConnectToHost,
                NSURLErrorNetworkConnectionLost,
                NSURLErrorDNSLookupFailed,
                NSURLErrorNotConnectedToInternet,
                NSURLErrorInternationalRoamingOff,
                NSURLErrorCallIsActive,
                NSURLErrorDataNotAllowed,
                NSURLErrorSecureConnectionFailed,
                NSURLErrorBadServerResponse,
                NSURLErrorZeroByteResource,
            ]
            if fatalURLCodes.contains(nsError.code) {
                return true
            }
        }
        if let underlying = nsError.userInfo[NSUnderlyingErrorKey] as? Error {
            return isFatalPingError(underlying)
        }
        return false
    }

    private func handleServerJSON(_ text: String, generation gen: Int) {
        guard gen == connectionGeneration else { return }
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return }
        if waitingForSave && type != "session_saved" && type != "session_save_failed" && type != "closed" { return }

        switch type {
        case "ready":
            consecutiveReconnectAttempts = 0
            consecutivePingFailures = 0
            unansweredPingCount = 0
            activeModel = (obj["model"] as? String) ?? activeModel
            activeVoiceName = (obj["voiceName"] as? String) ?? activeVoiceName
            if let lvl = obj["thinkingLevel"] as? String, let parsed = LiveThinkingLevel(rawValue: lvl) {
                activeThinkingLevel = parsed
            }
            clearActiveToolLabel()
            state = .connected
            // Re-assert camera state in case the user toggled camera while reconnecting.
            if cameraEnabled {
                sendJSON(["type": "camera_state", "enabled": true])
            }
            MeekerHaptics.actionApproved()

        case "audio":
            if let b64 = obj["data"] as? String {
                enqueueAssistantAudio(base64PCM24k: b64)
            }

        case "interrupted":
            suppressAudioUntilUptime = 0
            activeAssistantTextTurnId = nil
            interruptAssistantPlayback()

        case "transcript":
            let roleRaw = (obj["role"] as? String) ?? "assistant"
            let rawChunk = (obj["text"] as? String) ?? ""
            let interim = (obj["interim"] as? Bool) ?? false
            guard !rawChunk.isEmpty else { return }

            if roleRaw == "user" && interim {
                interimUserText = rawChunk.trimmingCharacters(in: .whitespacesAndNewlines)
                return
            }
            let role: LiveTranscriptTurn.Role = roleRaw == "user" ? .user : .assistant
            if role == .user {
                interimUserText = ""
                activeAssistantTextTurnId = nil
            }
            let newTurn = (obj["newTurn"] as? Bool) ?? false
            if role == .assistant, !newTurn,
               let activeId = activeAssistantTextTurnId,
               let activeIdx = turns.lastIndex(where: { $0.id == activeId }) {
                // Keep a spoken sentence intact even if a math or graph card arrived mid-utterance.
                turns[activeIdx].text += rawChunk
            } else if !newTurn, let lastIdx = turns.indices.last,
                      turns[lastIdx].role == role,
                      turns[lastIdx].mathExpression == nil,
                      turns[lastIdx].generatedImage == nil {
                turns[lastIdx].text += rawChunk
                if role == .assistant {
                    activeAssistantTextTurnId = turns[lastIdx].id
                }
            } else if !rawChunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let turn = LiveTranscriptTurn(role: role, text: rawChunk)
                turns.append(turn)
                if role == .assistant {
                    activeAssistantTextTurnId = turn.id
                }
            }

        case "math_expression":
            if let exprObj = obj["expression"],
               let exprData = try? JSONSerialization.data(withJSONObject: exprObj),
               let decoded = try? JSONDecoder().decode(LiveMathExpression.self, from: exprData) {
                let hasLatex = !decoded.resultLatex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                let hasMathML = !(decoded.resultMathML?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                guard hasLatex || hasMathML else { return }
                let now = Date()
                let incomingSig = Self.canonicalMathSignature(decoded)
                if let dupIdx = turns.lastIndex(where: { turn in
                    guard let existing = turn.mathExpression,
                          now.timeIntervalSince(turn.timestamp) < 45 else { return false }
                    return existing.id == decoded.id || Self.canonicalMathSignature(existing) == incomingSig
                }) {
                    if let existing = turns[dupIdx].mathExpression, decoded.steps.count > existing.steps.count {
                        turns[dupIdx].mathExpression = decoded
                    }
                } else {
                    turns.append(LiveTranscriptTurn(role: .assistant, text: "", mathExpression: decoded))
                    MeekerHaptics.actionApproved()
                }
                if activeToolLabel == "Writing equation..." {
                    activeToolLabel = nil
                }
            }

        case "live_image":
            if let imgObj = obj["image"],
               let imgData = try? JSONSerialization.data(withJSONObject: imgObj),
               let decoded = try? JSONDecoder().decode(LiveGeneratedImage.self, from: imgData),
               !decoded.imageBase64.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let now = Date()
                let incomingKey = Self.canonicalImageDedupKey(decoded)
                let dupIdx = turns.lastIndex(where: { turn in
                    guard let existing = turn.generatedImage,
                          now.timeIntervalSince(turn.timestamp) < 45 else { return false }
                    return existing.id == decoded.id || Self.canonicalImageDedupKey(existing) == incomingKey
                })
                let hasUserSinceDup = dupIdx.map { idx in
                    turns.dropFirst(idx + 1).contains(where: { $0.role == .user })
                } ?? true
                if dupIdx == nil || hasUserSinceDup {
                    turns.append(LiveTranscriptTurn(role: .assistant, text: "", generatedImage: decoded))
                    MeekerHaptics.actionApproved()
                }
                if activeToolLabel == "Creating image..." {
                    activeToolLabel = nil
                }
            }

        case "turn_complete":
            suppressAudioUntilUptime = 0
            serverTurnInFlight = false
            activeAssistantTextTurnId = nil
            interimUserText = ""
            finishAssistantTurnIfDrained()

        case "interaction_status":
            let status = ((obj["interactionStatus"] as? String) ?? "").uppercased()
            if status == "IN_PROGRESS" {
                if activeToolLabel == nil {
                    activeToolLabel = "Thinking in background..."
                }
            } else if status == "IDLE" {
                if activeToolLabel == "Thinking in background..." {
                    clearActiveToolLabel()
                }
                serverTurnInFlight = false
                activeAssistantTextTurnId = nil
                finishAssistantTurnIfDrained()
            }

        case "go_away":
            expectingGoAwayReconnect = true
            activeToolLabel = "Refreshing live session..."

        case "tool_status":
            let name = (obj["name"] as? String) ?? ""
            let status = (obj["status"] as? String) ?? ""
            if status == "running" {
                activeToolLabel = Self.friendlyToolStatus(name)
            } else {
                clearActiveToolLabel()
            }

        case "tutorial_focus":
            let rId = (obj["reportId"] as? String) ?? ""
            let vId = (obj["variantId"] as? String) ?? ""
            let pId = (obj["problemId"] as? String) ?? ""
            let numLabel = (obj["numberLabel"] as? String) ?? "Problem"
            let shortTitle = (obj["shortTitle"] as? String) ?? ""
            let topicTag = (obj["topicTag"] as? String) ?? ""
            let rawStatus = (obj["status"] as? String) ?? "unreviewed"
            let parsedStatus = TutorialProblemMasteryStatus(rawValue: rawStatus) ?? .unreviewed
            let noteStr = (obj["note"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if !pId.isEmpty {
                tutorialFocus = LiveTutorialFocusUpdate(
                    reportId: rId,
                    variantId: vId,
                    problemId: pId,
                    numberLabel: numLabel,
                    shortTitle: shortTitle,
                    topicTag: topicTag,
                    status: parsedStatus,
                    note: (noteStr?.isEmpty == false) ? noteStr : nil
                )
            }

        case "checkoff_progress":
            if let sessionObj = obj["session"],
               let sessionData = try? JSONSerialization.data(withJSONObject: sessionObj),
               let decoded = try? JSONDecoder().decode(LiveCheckoffSession.self, from: sessionData) {
                onCheckoffProgress?(decoded)
            }

        case "action_upsert":
            if let itemObj = obj["item"],
               let itemData = try? JSONSerialization.data(withJSONObject: itemObj),
               let decoded = try? JSONDecoder().decode(ActionItem.self, from: itemData) {
                if let idx = liveActions.firstIndex(where: { $0.id == decoded.id }) {
                    liveActions[idx] = decoded
                } else {
                    liveActions.insert(decoded, at: 0)
                }
                MeekerHaptics.actionApproved()
                onActionUpsert?(decoded)
            }

        case "device_tool_request":
            let requestId = (obj["requestId"] as? String) ?? ""
            let tool = (obj["tool"] as? String) ?? ""
            let args = (obj["args"] as? [String: Any]) ?? [:]
            guard !requestId.isEmpty, !tool.isEmpty else { return }
            activeToolLabel = Self.friendlyToolStatus(tool)
            Task { [weak self] in
                guard let self, self.connectionGeneration == gen else { return }
                let result: [String: Any]
                if let handler = self.onDeviceToolRequest {
                    result = await handler(tool, args)
                } else {
                    result = ["status": "error", "error": "Device tool handler unavailable."]
                }
                guard self.connectionGeneration == gen else { return }
                self.sendJSON([
                    "type": "device_tool_response",
                    "requestId": requestId,
                    "result": result,
                ])
                if self.activeToolLabel == Self.friendlyToolStatus(tool) {
                    self.clearActiveToolLabel()
                }
            }

        case "session_saved":
            if let sessObj = obj["session"],
               let sessData = try? JSONSerialization.data(withJSONObject: sessObj),
               let decoded = try? JSONDecoder().decode(MeekerSession.self, from: sessData) {
                onSessionSaved?(decoded)
            }
            if waitingForSave { tearDownInternal(finalState: .idle) }

        case "session_save_failed":
            onSessionSaveFailed?()
            if waitingForSave { tearDownInternal(finalState: .idle) }

        case "closed":
            if expectingGoAwayReconnect && !waitingForSave && state.isActive {
                // Server closed after Gemini goAway without resuming upstream — trigger clean reconnect
                // by cancelling the socket so runReceiveLoop enters scheduleReconnectOrTearDown.
                expectingGoAwayReconnect = false
                wsTask?.cancel(with: .goingAway, reason: nil)
            } else {
                tearDownInternal(finalState: .idle)
            }

        case "error":
            let msg = (obj["message"] as? String) ?? "Live Companion error"
            MeekerHaptics.warning()
            if state == .connecting {
                tearDownInternal(finalState: .error(msg))
            } else {
                activeToolLabel = msg
            }

        default:
            break
        }
    }

    private func tearDownInternal(finalState: ConnectionState) {
        waitingForSave = false
        pendingSaveRetainer = nil
        endSaveBackgroundTask()
        receiveLoopTask?.cancel()
        receiveLoopTask = nil
        pingLoopTask?.cancel()
        pingLoopTask = nil
        consecutiveReconnectAttempts = 0
        consecutivePingFailures = 0
        unansweredPingCount = 0
        isAudioInterrupted = false
        wsTask?.cancel(with: .normalClosure, reason: nil)
        wsTask = nil
        wsSession?.invalidateAndCancel()
        wsSession = nil
        stopAudioPipeline()
        activeToolLabel = nil
        activeAssistantTextTurnId = nil
        interimUserText = ""
        state = finalState
    }

    private static let mathCommandRegex = try? NSRegularExpression(pattern: #"\\(?:text|mathrm|mathbf)\{([^}]*)\}"#)

    private static func normalizeMathToken(_ raw: String?) -> String {
        guard let raw else { return "" }
        var s = raw
            .replacingOccurrences(of: "$$", with: "")
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: "\\quad", with: "")
            .replacingOccurrences(of: "\\qquad", with: "")
            .replacingOccurrences(of: "\\,", with: "")
            .replacingOccurrences(of: "²", with: "^2")
            .replacingOccurrences(of: "³", with: "^3")
            .replacingOccurrences(of: "−", with: "-")
            .replacingOccurrences(of: "–", with: "-")
            .replacingOccurrences(of: "—", with: "-")
        if let regex = mathCommandRegex {
            s = regex.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "$1")
        }
        return s.components(separatedBy: .whitespacesAndNewlines).joined().lowercased()
    }

    private static func canonicalMathSignature(_ expr: LiveMathExpression) -> String {
        "\(normalizeMathToken(expr.problemLatex))|\(normalizeMathToken(expr.resultLatex))"
    }

    private static func canonicalImageDedupKey(_ img: LiveGeneratedImage) -> String {
        "\(img.mode.lowercased())|\(normalizeMathToken(img.title))"
    }

    private static func friendlyToolStatus(_ name: String) -> String {
        switch name {
        case "get_calendar_schedule": return "Checking your calendar..."
        case "schedule_event": return "Checking calendar & scheduling..."
        case "create_task": return "Adding task to Today..."
        case "complete_task": return "Checking off task..."
        case "resolve_conflict": return "Moving to next free slot..."
        case "query_memory": return "Searching Memory Bank..."
        case "run_research": return "Queuing research assignment..."
        case "create_google_slides_deck": return "Queuing Google Slides deck..."
        case "create_google_sheet": return "Queuing Google Sheet..."
        case "refine_google_slides": return "Refining Google Slides in place..."
        case "refine_google_sheet": return "Updating Google Sheet in place..."
        case "refine_white_paper": return "Refining White Paper..."
        case "create_tutorial": return "Building Tutorial Guide..."
        case "create_study_deck": return "Building Study Deck..."
        case "start_scenario_drill": return "Starting practical checkoff..."
        case "score_checkoff_step": return "Scoring checkoff step..."
        case "update_tutorial_mastery": return "Saving problem mastery..."
        case "focus_tutorial_problem": return "Switching active problem..."
        case "list_apple_reminders": return "Reading Apple Reminders..."
        case "create_apple_reminders": return "Adding to Apple Reminders..."
        case "complete_apple_reminder": return "Checking off Apple Reminder..."
        case "update_apple_reminder": return "Updating Apple Reminder..."
        case "delete_apple_reminder": return "Deleting Apple Reminder..."
        case "display_math": return "Writing equation..."
        case "generate_image": return "Creating image..."
        default: return "Working..."
        }
    }
}
