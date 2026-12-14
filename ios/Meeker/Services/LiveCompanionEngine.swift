@preconcurrency import AVFoundation
import Foundation
import MeekerCore
import Observation

struct LiveTranscriptTurn: Identifiable, Hashable, Sendable {
    let id: UUID
    let role: Role
    var text: String
    let timestamp: Date

    enum Role: String, Sendable {
        case user
        case assistant
    }

    init(id: UUID = UUID(), role: Role, text: String, timestamp: Date = Date()) {
        self.id = id
        self.role = role
        self.text = text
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
    private var muted = false
    private var assistantSpeaking = false
    private var echoHoldUntilUptime: TimeInterval = 0
    private var isSpeakerphoneRoute = true
    private var lastMeterUptime: TimeInterval = 0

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

    func setMuted(_ isMuted: Bool) {
        lock.lock()
        muted = isMuted
        if isMuted {
            pendingPCM.removeAll(keepingCapacity: true)
        }
        lock.unlock()
    }

    func setSpeakerphoneRoute(_ isSpeakerphone: Bool) {
        lock.lock()
        isSpeakerphoneRoute = isSpeakerphone
        if !isSpeakerphone {
            echoHoldUntilUptime = 0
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
            }
        } else if immediateRelease {
            echoHoldUntilUptime = 0
            pendingPCM.removeAll(keepingCapacity: true)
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

        lock.lock()
        let isMuted = muted
        let inEchoGuard = isSpeakerphoneRoute && (assistantSpeaking || now < echoHoldUntilUptime)
        if converter == nil
            || converterInputSampleRate != buffer.format.sampleRate
            || converterInputChannels != buffer.format.channelCount {
            converter = AVAudioConverter(from: buffer.format, to: targetFormat)
            converterInputSampleRate = buffer.format.sampleRate
            converterInputChannels = buffer.format.channelCount
        }
        let conv = converter
        lock.unlock()

        if isMuted {
            emitMeterIfDue(0)
            return
        }
        guard let conv else { return }

        let ratio = targetFormat.sampleRate / max(1, buffer.format.sampleRate)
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

        let byteCount = Int(outBuffer.frameLength) * 2
        let chunk = Data(bytes: int16Ptr[0], count: byteCount)
        let level = PCM16AudioCodec.rmsLevel(pcm16: chunk)

        var framesToEmit: [Data] = []

        lock.lock()
        // Re-check echo guard inside lock right before emitting so any concurrent setAssistantSpeaking(true)
        // takes effect immediately without leaking a single speaker frame.
        let hardLocked = isSpeakerphoneRoute && (assistantSpeaking || ProcessInfo.processInfo.systemUptime < echoHoldUntilUptime)
        if hardLocked {
            pendingPCM.removeAll(keepingCapacity: true)
            // Feed clean digital silence upstream on speakerphone while Meeker talks — ZERO chance of self-echo!
            // (User can interrupt immediately by tapping the orb; on AirPods/headphones full-duplex stays wide open.)
            framesToEmit.append(Self.silentChunk)
        } else {
            pendingPCM.append(chunk)
            while pendingPCM.count >= Self.chunkByteSize {
                let frame = Data(pendingPCM.prefix(Self.chunkByteSize))
                pendingPCM.removeFirst(Self.chunkByteSize)
                framesToEmit.append(frame)
            }
        }
        lock.unlock()

        emitMeterIfDue(inEchoGuard || hardLocked ? 0 : level)

        for frame in framesToEmit {
            onPCMChunk(frame)
        }
    }

    private func emitMeterIfDue(_ level: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        let shouldEmit = (now - lastMeterUptime) >= Self.meterInterval
        if shouldEmit { lastMeterUptime = now }
        lock.unlock()
        if shouldEmit {
            onMicLevel(level)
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
    var cameraEnabled = false

    var onActionUpsert: (@MainActor (ActionItem) -> Void)?
    var onSessionSaved: (@MainActor (MeekerSession) -> Void)?
    var onDeviceToolRequest: (@MainActor (String, [String: Any]) async -> [String: Any])?

    private var wsSession: URLSession?
    private var wsTask: URLSessionWebSocketTask?
    private var receiveLoopTask: Task<Void, Never>?
    private var pingLoopTask: Task<Void, Never>?
    private var connectionGeneration = 0
    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var playbackFormat: AVAudioFormat?
    private var tapBridge: LiveMicAudioTapBridge?
    private var routeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var ownsActiveAudioSession = false
    private static var activeAudioEngineCount = 0
    private var scheduledPlaybackBuffers = 0
    private var playbackGeneration = 0
    private var serverTurnInFlight = false
    private var turnDrainWatchdogTask: Task<Void, Never>?
    private var suppressAudioUntilUptime: TimeInterval = 0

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
        preserveTurns: Bool = false
    ) async {
        // Always tear down any prior stale/wedged connection cleanly before starting fresh.
        tearDownInternal(finalState: .connecting)
        connectionGeneration += 1
        let gen = connectionGeneration

        state = .connecting
        isMuted = false
        isAssistantSpeaking = false
        userAudioLevel = 0
        assistantAudioLevel = 0
        if !preserveTurns {
            turns = []
            liveActions = []
        }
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

        await openWebSocket(
            generation: gen,
            attempt: 0,
            requestProvider: requestProvider,
            startPayload: startPayload
        )
    }

    private func openWebSocket(
        generation gen: Int,
        attempt: Int,
        requestProvider: @escaping @MainActor (Bool) async throws -> URLRequest,
        startPayload: [String: Any]
    ) async {
        guard gen == connectionGeneration else { return }

        // Force-refresh Firebase & Google tokens on any retry attempt to immediately recover from 401/expired JWTs.
        let forceRefresh = attempt > 0
        let request: URLRequest
        do {
            request = try await requestProvider(forceRefresh)
        } catch {
            guard gen == connectionGeneration else { return }
            tearDownInternal(finalState: .error("Connection setup failed: \(error.localizedDescription)"))
            return
        }
        guard gen == connectionGeneration else { return }

        // Dedicated ephemeral URLSession prevents CFNetwork shared-pool socket reuse bugs across rapid enter/exit cycles.
        wsTask?.cancel(with: .normalClosure, reason: nil)
        wsTask = nil
        wsSession?.invalidateAndCancel()
        wsSession = nil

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
                attempt: attempt,
                requestProvider: requestProvider,
                startPayload: startPayload
            )
        }

        pingLoopTask?.cancel()
        pingLoopTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                guard !Task.isCancelled, let self, self.connectionGeneration == gen, self.wsTask === task else { return }
                if self.state == .connected {
                    task.sendPing { _ in }
                }
            }
        }
    }

    func stop() {
        connectionGeneration += 1
        if wsTask != nil {
            sendJSON(["type": "stop"])
        }
        tearDownInternal(finalState: .idle)
    }

    func toggleMute() {
        isMuted.toggle()
        tapBridge?.setMuted(isMuted)
        if isMuted {
            userAudioLevel = 0
            sendJSON(["type": "audio_end"])
        }
    }

    func sendTextNudge(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, state == .connected else { return }
        sendJSON(["type": "text", "text": trimmed])
    }

    func sendVideoFrame(_ jpegData: Data) {
        guard state == .connected, cameraEnabled, !jpegData.isEmpty else { return }
        sendJSON([
            "type": "video",
            "mimeType": "image/jpeg",
            "data": jpegData.base64EncodedString(),
        ])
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
        stopAudioPipeline()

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
        self.tapBridge = bridge

        Self.installTapOffMain(on: inputNode, bridge: bridge)

        engine.prepare()
        try engine.start()
        player.play()

        self.audioEngine = engine
        self.playerNode = player
        self.playbackFormat = outFormat
        if !ownsActiveAudioSession {
            ownsActiveAudioSession = true
            Self.activeAudioEngineCount += 1
        }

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

        // Cleanly pause & recover audio engine if a phone call or Siri interrupts Live Companion.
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
                    self.playerNode?.pause()
                    self.audioEngine?.pause()
                    self.activeToolLabel = "Paused for audio interruption"
                case .ended:
                    let shouldResume = rawOpts.map { AVAudioSession.InterruptionOptions(rawValue: $0).contains(.shouldResume) } ?? true
                    guard shouldResume, self.state == .connected else { return }
                    do {
                        try AVAudioSession.sharedInstance().setActive(true, options: .notifyOthersOnDeactivation)
                        try self.audioEngine?.start()
                        self.playerNode?.play()
                        if self.activeToolLabel == "Paused for audio interruption" {
                            self.activeToolLabel = nil
                        }
                    } catch {
                        self.activeToolLabel = "Audio paused — tap Mute/Unmute to resume"
                    }
                @unknown default:
                    break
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

    private func stopAudioPipeline() {
        if let obs = routeObserver {
            NotificationCenter.default.removeObserver(obs)
            routeObserver = nil
        }
        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
            interruptionObserver = nil
        }
        audioEngine?.inputNode.removeTap(onBus: 0)
        playerNode?.stop()
        audioEngine?.stop()
        audioEngine = nil
        playerNode = nil
        playbackFormat = nil
        tapBridge = nil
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
            if Self.activeAudioEngineCount == 0 {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    private func enqueueAssistantAudio(base64PCM24k: String) {
        guard ProcessInfo.processInfo.systemUptime >= suppressAudioUntilUptime else { return }
        guard let pcmData = Data(base64Encoded: base64PCM24k),
              !pcmData.isEmpty,
              let player = playerNode,
              let format = playbackFormat else { return }

        let floats = PCM16AudioCodec.decodePCM16ToFloat32(pcmData)
        guard !floats.isEmpty,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(floats.count)) else {
            return
        }
        buffer.frameLength = AVAudioFrameCount(floats.count)
        if let channel = buffer.floatChannelData?[0] {
            floats.withUnsafeBufferPointer { src in
                guard let base = src.baseAddress else { return }
                channel.update(from: base, count: floats.count)
            }
        }

        assistantAudioLevel = PCM16AudioCodec.rmsLevel(pcm16: pcmData)
        scheduledPlaybackBuffers += 1
        serverTurnInFlight = true
        turnDrainWatchdogTask?.cancel()
        turnDrainWatchdogTask = nil
        isAssistantSpeaking = true
        tapBridge?.setAssistantSpeaking(true)

        if !player.isPlaying {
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
        player.play()
        scheduledPlaybackBuffers = 0
        isAssistantSpeaking = false
        assistantAudioLevel = 0
        tapBridge?.setAssistantSpeaking(false, immediateRelease: immediateMicRelease)
    }

    // MARK: - WebSocket Transport

    private func sendBinaryAudio(_ pcm16: Data) {
        guard state == .connected, !isMuted, let task = wsTask else { return }
        task.send(.data(pcm16)) { _ in }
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
        attempt: Int,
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
                // Auto-retry up to 2 times with fresh auth when the initial handshake drops (e.g., 401 or Cloud Run cold start).
                if state == .connecting && attempt < 2 {
                    let delayMs = attempt == 0 ? 450 : 1_100
                    activeToolLabel = "Refreshing connection..."
                    try? await Task.sleep(for: .milliseconds(delayMs))
                    guard !Task.isCancelled, gen == connectionGeneration else { return }
                    await openWebSocket(
                        generation: gen,
                        attempt: attempt + 1,
                        requestProvider: requestProvider,
                        startPayload: startPayload
                    )
                    return
                }
                if state.isActive {
                    tearDownInternal(finalState: .error("Connection lost: \(error.localizedDescription)"))
                }
                return
            }
        }
    }

    private func handleServerJSON(_ text: String, generation gen: Int) {
        guard gen == connectionGeneration else { return }
        guard let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = obj["type"] as? String else { return }

        switch type {
        case "ready":
            activeModel = (obj["model"] as? String) ?? activeModel
            activeVoiceName = (obj["voiceName"] as? String) ?? activeVoiceName
            if let lvl = obj["thinkingLevel"] as? String, let parsed = LiveThinkingLevel(rawValue: lvl) {
                activeThinkingLevel = parsed
            }
            activeToolLabel = nil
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
            interruptAssistantPlayback()

        case "transcript":
            let roleRaw = (obj["role"] as? String) ?? "assistant"
            let rawChunk = (obj["text"] as? String) ?? ""
            let interim = (obj["interim"] as? Bool) ?? false
            guard !rawChunk.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

            if roleRaw == "user" && interim {
                interimUserText = rawChunk.trimmingCharacters(in: .whitespacesAndNewlines)
                return
            }
            let role: LiveTranscriptTurn.Role = roleRaw == "user" ? .user : .assistant
            if role == .user { interimUserText = "" }
            if let lastIdx = turns.indices.last, turns[lastIdx].role == role {
                let existing = turns[lastIdx].text
                let needsSpace = !existing.isEmpty && !existing.hasSuffix(" ") && !rawChunk.hasPrefix(" ") && !(",.;:!?".contains(rawChunk.first ?? " "))
                turns[lastIdx].text = existing + (needsSpace ? " " : "") + rawChunk
            } else {
                turns.append(LiveTranscriptTurn(role: role, text: rawChunk.trimmingCharacters(in: .whitespaces)))
            }

        case "turn_complete":
            suppressAudioUntilUptime = 0
            serverTurnInFlight = false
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
                    activeToolLabel = nil
                }
                serverTurnInFlight = false
                finishAssistantTurnIfDrained()
            }

        case "go_away":
            activeToolLabel = "Refreshing live session..."

        case "tool_status":
            let name = (obj["name"] as? String) ?? ""
            let status = (obj["status"] as? String) ?? ""
            if status == "running" {
                activeToolLabel = Self.friendlyToolStatus(name)
            } else {
                activeToolLabel = nil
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
                    self.activeToolLabel = nil
                }
            }

        case "session_saved":
            if let sessObj = obj["session"],
               let sessData = try? JSONSerialization.data(withJSONObject: sessObj),
               let decoded = try? JSONDecoder().decode(MeekerSession.self, from: sessData) {
                onSessionSaved?(decoded)
            }

        case "closed":
            tearDownInternal(finalState: .idle)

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
        receiveLoopTask?.cancel()
        receiveLoopTask = nil
        pingLoopTask?.cancel()
        pingLoopTask = nil
        wsTask?.cancel(with: .normalClosure, reason: nil)
        wsTask = nil
        wsSession?.invalidateAndCancel()
        wsSession = nil
        stopAudioPipeline()
        activeToolLabel = nil
        interimUserText = ""
        state = finalState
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
        case "list_apple_reminders": return "Reading Apple Reminders..."
        case "create_apple_reminders": return "Adding to Apple Reminders..."
        case "complete_apple_reminder": return "Checking off Apple Reminder..."
        case "update_apple_reminder": return "Updating Apple Reminder..."
        case "delete_apple_reminder": return "Deleting Apple Reminder..."
        default: return "Working..."
        }
    }
}
