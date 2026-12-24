import AVFoundation
import Foundation
import MeekerCore
import Observation
import Speech

extension AVAudioSession.CategoryOptions {
    /// Cross-SDK Bluetooth Hands-Free Profile option (`.allowBluetoothHFP` on iOS 26+ SDKs, `.allowBluetooth` on iOS 18 SDKs).
    static var meekerBluetoothHFP: AVAudioSession.CategoryOptions {
        #if compiler(>=6.2)
        return .allowBluetoothHFP
        #else
        return .allowBluetooth
        #endif
    }
}

/// Thread-safe audio tap state shared with CoreAudio's real-time capture callback.
/// Copies incoming PCM buffers in-memory on the audio thread and performs all `AVAudioFile.write`
/// disk I/O asynchronously on a dedicated serial `.userInitiated` queue (zero flash I/O in the audio tap).
private final class AudioTapWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let writeQueue = DispatchQueue(label: "com.meeker.speech.wavwriter", qos: .userInitiated)
    private var audioFile: AVAudioFile?
    private var fileFormatSampleRate: Double
    private var fileFormatChannels: UInt32
    private var converter: AVAudioConverter?
    private var converterSourceRate: Double = 0
    private var converterSourceChannels: UInt32 = 0
    let fileURL: URL
    let maxFrames: Int64
    private(set) var bufferCount = 0
    private var totalFrames: Int64 = 0
    private var lastMeterUptime: TimeInterval = 0
    private var didHitLimit = false
    private var isClosed = false

    static let meterIntervalSeconds: TimeInterval = 0.065 // ~15Hz UI meter budget

    init(fileURL: URL, sampleRate: Double, channels: UInt32, maxDurationSeconds: Double = 900) {
        self.fileURL = fileURL
        self.fileFormatSampleRate = max(8_000, sampleRate)
        self.fileFormatChannels = max(1, channels)
        self.maxFrames = Int64(max(10, maxDurationSeconds) * self.fileFormatSampleRate)
        writeQueue.async { [self] in
            try? FileManager.default.removeItem(at: fileURL)
            let pcm16Settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: fileFormatSampleRate,
                AVNumberOfChannelsKey: fileFormatChannels,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ]
            self.audioFile = try? AVAudioFile(
                forWriting: fileURL,
                settings: pcm16Settings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
            if self.audioFile != nil {
                AppleDataProtection.applyProtection(to: fileURL, excludeFromBackup: true)
            }
        }
    }

    /// Marks the writer closed immediately so in-flight CoreAudio tap callbacks skip both
    /// disk writes and `SFSpeechAudioBufferRecognitionRequest.append` while tearing down.
    func markStopping() {
        lock.withLock {
            isClosed = true
        }
    }

    /// Appends an audio buffer without performing disk I/O on CoreAudio's thread.
    func append(_ buffer: AVAudioPCMBuffer) -> (accepted: Bool, count: Int, shouldEmitMeter: Bool, hitDurationCap: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        let (accepted, count, shouldEmit, hitNow, shouldWrite): (Bool, Int, Bool, Bool, Bool) = lock.withLock {
            guard !isClosed else { return (false, bufferCount, false, false, false) }
            bufferCount += 1
            let ratio = fileFormatSampleRate / max(1.0, buffer.format.sampleRate)
            let frames = Int64((Double(buffer.frameLength) * ratio).rounded())
            let writeAllowed = !didHitLimit
            if writeAllowed {
                totalFrames += frames
            }
            let hit: Bool
            if !didHitLimit && totalFrames >= maxFrames {
                didHitLimit = true
                hit = true
            } else {
                hit = false
            }
            let emit = (bufferCount == 1) || (now - lastMeterUptime >= Self.meterIntervalSeconds)
            if emit { lastMeterUptime = now }
            return (true, bufferCount, emit, hit, writeAllowed)
        }

        if shouldWrite, let copy = Self.copyPCMBuffer(buffer) {
            nonisolated(unsafe) let transferredCopy = copy
            writeQueue.async { [self] in
                guard let file = self.audioFile else { return }
                let targetFormat = file.processingFormat
                if transferredCopy.format.sampleRate == targetFormat.sampleRate
                    && transferredCopy.format.channelCount == targetFormat.channelCount
                    && transferredCopy.format.commonFormat == targetFormat.commonFormat
                    && transferredCopy.format.isInterleaved == targetFormat.isInterleaved {
                    try? file.write(from: transferredCopy)
                    return
                }
                if self.converter == nil
                    || self.converterSourceRate != transferredCopy.format.sampleRate
                    || self.converterSourceChannels != transferredCopy.format.channelCount {
                    self.converter = AVAudioConverter(from: transferredCopy.format, to: targetFormat)
                    self.converterSourceRate = transferredCopy.format.sampleRate
                    self.converterSourceChannels = transferredCopy.format.channelCount
                }
                guard let conv = self.converter else { return }
                let ratio = targetFormat.sampleRate / max(1.0, transferredCopy.format.sampleRate)
                let cap = AVAudioFrameCount(max(64, ceil(Double(transferredCopy.frameLength) * ratio) + 32))
                guard let converted = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: cap) else { return }
                var supplied = false
                var err: NSError?
                let status = conv.convert(to: converted, error: &err) { _, outStatus in
                    if supplied {
                        outStatus.pointee = .noDataNow
                        return nil
                    }
                    supplied = true
                    outStatus.pointee = .haveData
                    return transferredCopy
                }
                if status != .error, err == nil, converted.frameLength > 0 {
                    try? file.write(from: converted)
                }
            }
        }
        return (accepted, count, shouldEmit, hitNow)
    }

    func close() -> URL? {
        let count = lock.withLock { () -> Int in
            isClosed = true
            return bufferCount
        }
        return writeQueue.sync {
            audioFile = nil
            converter = nil
            guard count > 0, FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
            return fileURL
        }
    }

    private static func copyPCMBuffer(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard source.frameLength > 0,
              let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else {
            return nil
        }
        copy.frameLength = source.frameLength
        let frames = Int(source.frameLength)
        let channelCount = Int(source.format.channelCount)
        if let srcFloat = source.floatChannelData, let dstFloat = copy.floatChannelData {
            if source.format.isInterleaved {
                dstFloat[0].update(from: srcFloat[0], count: frames * channelCount)
            } else {
                for ch in 0..<channelCount {
                    dstFloat[ch].update(from: srcFloat[ch], count: frames)
                }
            }
            return copy
        }
        if let srcInt16 = source.int16ChannelData, let dstInt16 = copy.int16ChannelData {
            if source.format.isInterleaved {
                dstInt16[0].update(from: srcInt16[0], count: frames * channelCount)
            } else {
                for ch in 0..<channelCount {
                    dstInt16[ch].update(from: srcInt16[ch], count: frames)
                }
            }
            return copy
        }
        return nil
    }
}

/// Real-time iOS speech recognition + WAV audio backup recorder.
/// Creates a fresh AVAudioEngine AFTER AVAudioSession activation, uses nonisolated bridges so
/// Swift 6 never injects MainActor queue assertions on audio/GCD threads, and saves a parallel
/// WAV recording so Meeker Cloud (Gemini 4 Hydrogen) can transcribe even if Apple Speech fails.
@MainActor
@Observable
final class SpeechCaptureEngine {
    var isRecording = false
    var liveTranscript = ""
    var audioLevel: Double = 0
    var waveformSamples: [Double] = Array(repeating: 0.08, count: 16)
    var statusMessage: String?
    var authorizationDenied = false
    var receivedAudioBuffers = 0
    var sampleRateHz: Int = 0
    var recordingStartDate: Date?
    var lastError: String?

    var onTranscriptUpdate: (@MainActor (String) -> Void)?
    var onUnexpectedStop: (@MainActor (URL?, String) -> Void)?

    static let maxRecordingDurationSeconds: Double = 900 // 15-minute single-take safety guard
    static let preferOnDeviceSpeechKey = "meeker.apple.preferOnDeviceSpeech"

    @ObservationIgnored private var audioEngine: AVAudioEngine?
    @ObservationIgnored private var speechRecognizer: SFSpeechRecognizer?
    @ObservationIgnored private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    @ObservationIgnored private var recognitionTask: SFSpeechRecognitionTask?
    @ObservationIgnored private var tapWriter: AudioTapWriter?
    @ObservationIgnored private var prefixTranscript = ""
    @ObservationIgnored private var lastCapturedAudioURL: URL?
    @ObservationIgnored nonisolated(unsafe) private var sessionObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var captureToken = UUID()
    @ObservationIgnored private var isDrainingFinalResult = false
    @ObservationIgnored private var finalDrainTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var configRebuildTask: Task<Void, Never>?
    @ObservationIgnored private let audioSessionFence = AudioSessionGenerationFence.sharedSpokenCapture
    private let audioSessionQueue = AudioSessionGenerationFence.spokenCaptureDeactivationQueue

    init() {
        Task.detached(priority: .utility) {
            Self.pruneOrphanedTempCaptures()
        }
    }

    deinit {
        for obs in sessionObservers {
            NotificationCenter.default.removeObserver(obs)
        }
    }

    func requestPermissions() async -> (mic: Bool, speech: Bool) {
        let micGranted = await AVAudioApplication.requestRecordPermission()
        let speechStatus = await Self.requestSpeechAuthorizationOffMain()
        let speechGranted = (speechStatus == .authorized)
        authorizationDenied = !micGranted
        if !micGranted {
            statusMessage = "Microphone access denied — enable Microphone in iOS Settings → Meeker."
        } else if !speechGranted {
            statusMessage = "On-device Speech permission off — recording audio for Cloud Gemini transcription."
        }
        return (micGranted, speechGranted)
    }

    func startRecording(appendingTo existing: String) async {
        guard !isRecording && !isStarting else { return }
        isStarting = true
        defer { isStarting = false }

        let token = UUID()
        captureToken = token
        lastError = nil
        statusMessage = "Requesting microphone..."
        let perms = await requestPermissions()
        guard captureToken == token else { return }
        guard perms.mic else { return }

        stopRecordingInternal(deactivateSession: false, allowFinalDrain: false)
        isDrainingFinalResult = false
        finalDrainTimeoutTask?.cancel()
        finalDrainTimeoutTask = nil

        prefixTranscript = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        liveTranscript = prefixTranscript
        receivedAudioBuffers = 0
        waveformSamples = Array(repeating: 0.08, count: 16)
        lastCapturedAudioURL = nil

        do {
            // Load contextual speech vocabulary off @MainActor so SharedStore's flock + JSON decode
            // never stalls recording startup on the main thread.
            let contextualVocabulary: [String]
            if perms.speech {
                contextualVocabulary = await Task.detached(priority: .userInitiated) {
                    let cachedState = SharedStore.shared.load()
                    let projectTitles = cachedState.actionItems
                        .filter { $0.kind == .searchQuery && $0.status != .dismissed }
                        .map(\.title)
                        + cachedState.sessions.prefix(12).map(\.title)
                    let tags = cachedState.actionItems.compactMap(\.tags).flatMap { $0 }
                    return AppleSpeechVocabularyBuilder.build(
                        projectTitles: projectTitles,
                        tags: tags
                    )
                }.value
                guard captureToken == token else { return }
            } else {
                contextualVocabulary = []
            }

            AudioBriefPlayer.shared.stop()
            await prepareForSessionActivation()
            guard captureToken == token else { return }
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(
                .playAndRecord,
                mode: .spokenAudio,
                options: [.duckOthers, .defaultToSpeaker, .meekerBluetoothHFP]
            )
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)

            // IMPORTANT: Always create a fresh AVAudioEngine AFTER activating AVAudioSession
            // so inputNode negotiates the live hardware sample rate and channel count.
            let engine = AVAudioEngine()
            self.audioEngine = engine

            let inputNode = engine.inputNode
            let inputFormat = inputNode.outputFormat(forBus: 0)
            guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
                throw NSError(
                    domain: "MeekerAudio",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: "No active microphone input format (0 Hz). Check audio route or Settings."]
                )
            }

            // Prepare parallel WAV backup file (16-bit PCM) with UUID suffix so rapid restarts never collide.
            let wavURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("meeker_capture_\(Int(Date().timeIntervalSince1970))_\(UUID().uuidString.prefix(8)).wav")
            let writer = AudioTapWriter(
                fileURL: wavURL,
                sampleRate: inputFormat.sampleRate,
                channels: inputFormat.channelCount,
                maxDurationSeconds: Self.maxRecordingDurationSeconds
            )
            self.tapWriter = writer

            // Prepare on-device Apple SFSpeechRecognizer if authorized and available.
            var request: SFSpeechAudioBufferRecognitionRequest?
            let recognizer = SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
            self.speechRecognizer = recognizer

            if perms.speech, let recognizer, recognizer.isAvailable {
                let req = SFSpeechAudioBufferRecognitionRequest()
                req.shouldReportPartialResults = true
                req.addsPunctuation = true
                req.taskHint = .dictation
                req.contextualStrings = contextualVocabulary
                let preferOnDevice = UserDefaults.standard.bool(forKey: Self.preferOnDeviceSpeechKey)
                req.requiresOnDeviceRecognition = AppleSpeechVocabularyBuilder.shouldRequireOnDeviceRecognition(
                    userPrefersOnDevice: preferOnDevice,
                    hardwareSupported: recognizer.supportsOnDeviceRecognition
                )
                self.recognitionRequest = req
                request = req

                self.recognitionTask = Self.startRecognitionTask(recognizer: recognizer, request: req) { [weak self] spoken, errMsg in
                    Task { @MainActor [weak self] in
                        guard let self, self.captureToken == token else { return }
                        if let spoken, !spoken.isEmpty, self.isRecording || self.isDrainingFinalResult {
                            let combined = self.prefixTranscript.isEmpty
                                ? spoken
                                : "\(self.prefixTranscript)\n\n\(spoken)"
                            self.liveTranscript = combined
                            self.onTranscriptUpdate?(combined)
                        }
                        if let errMsg, self.isRecording {
                            // Keep recording WAV audio for Cloud Gemini fallback instead of silently aborting!
                            self.lastError = errMsg
                            self.statusMessage = "Recording audio (Cloud Gemini will transcribe on stop)..."
                        }
                    }
                }
            } else {
                statusMessage = "Recording audio — Cloud Gemini will transcribe when you tap Stop."
            }

            // Install audio tap in a nonisolated bridge (zero MainActor assertion on CoreAudio thread).
            Self.installAudioTap(
                on: inputNode,
                request: request,
                writer: writer,
                onMeter: { [weak self] rms, count in
                    Task { @MainActor [weak self] in
                        guard let self, self.captureToken == token, self.isRecording else { return }
                        self.audioLevel = rms
                        self.receivedAudioBuffers = count
                        self.waveformSamples.removeFirst()
                        self.waveformSamples.append(rms)
                    }
                },
                onDurationLimitReached: { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.captureToken == token, self.isRecording else { return }
                        let saved = self.stopRecording()
                        let reason = "Reached 15-minute single-take limit — saved your recording for transcription."
                        self.statusMessage = reason
                        self.onUnexpectedStop?(saved, reason)
                    }
                }
            )

            engine.prepare()
            try engine.start()
            isRecording = true
            AppleHapticsEngine.shared.play(.voiceStart)
            sampleRateHz = Int(inputFormat.sampleRate)
            recordingStartDate = Date()
            installAudioSessionObservers()
            if statusMessage == nil || statusMessage == "Requesting microphone..." {
                statusMessage = "Listening (\(Int(inputFormat.sampleRate / 1000))kHz) — speak naturally..."
            }
        } catch {
            lastError = error.localizedDescription
            statusMessage = "Mic error: \(error.localizedDescription)"
            stopRecordingInternal(deactivateSession: true, allowFinalDrain: false)
        }
    }

    /// Ends the post-stop final recognition drain window so late Apple Speech callbacks
    /// cannot mutate `liveTranscript` after finalization starts.
    func finishDrainingFinalTranscript() {
        isDrainingFinalResult = false
        finalDrainTimeoutTask?.cancel()
        finalDrainTimeoutTask = nil
    }

    /// Stops recording and returns the captured WAV file URL (if audio buffers were captured).
    @discardableResult
    func stopRecording(allowFinalDrain: Bool = true, playHaptic: Bool = true) -> URL? {
        // Text-only conversations also call stop. Leave the shared audio session
        // available for other playback when this recorder is idle.
        if isStarting {
            // Cancel any suspended async startup (permissions, off-main vocab load, or session barrier).
            captureToken = UUID()
        }
        if !allowFinalDrain {
            finishDrainingFinalTranscript()
        }
        let wasRecording = isRecording
        let url = wasRecording ? stopRecordingInternal(deactivateSession: true, allowFinalDrain: allowFinalDrain) : nil
        if wasRecording && playHaptic {
            AppleHapticsEngine.shared.play(.voiceStop)
        }
        lastCapturedAudioURL = url
        return url
    }

    @discardableResult
    private func stopRecordingInternal(deactivateSession: Bool, allowFinalDrain: Bool = true) -> URL? {
        tapWriter?.markStopping()
        if let engine = audioEngine {
            if engine.isRunning {
                engine.stop()
            }
            engine.inputNode.removeTap(onBus: 0)
            engine.reset()
        }
        audioEngine = nil

        let hadRecognitionTask = (recognitionTask != nil)
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        if allowFinalDrain && hadRecognitionTask {
            recognitionTask?.finish()
        } else {
            recognitionTask?.cancel()
        }
        recognitionTask = nil

        let savedURL = tapWriter?.close()
        tapWriter = nil

        removeAudioSessionObservers()
        isRecording = false
        recordingStartDate = nil
        sampleRateHz = 0
        audioLevel = 0
        waveformSamples = Array(repeating: 0.08, count: 16)

        finalDrainTimeoutTask?.cancel()
        finalDrainTimeoutTask = nil
        if allowFinalDrain && hadRecognitionTask {
            isDrainingFinalResult = true
            let drainToken = captureToken
            finalDrainTimeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self, self.captureToken == drainToken else { return }
                self.isDrainingFinalResult = false
                self.finalDrainTimeoutTask = nil
            }
        } else {
            isDrainingFinalResult = false
        }

        if deactivateSession {
            scheduleOffMainSessionDeactivation()
        } else {
            audioSessionFence.advance()
        }
        return savedURL
    }

    private func prepareForSessionActivation() async {
        audioSessionFence.advance()
        let queue = audioSessionQueue
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume()
            }
        }
    }

    private func scheduleOffMainSessionDeactivation() {
        let token = audioSessionFence.advance()
        let fence = audioSessionFence
        let queue = audioSessionQueue
        DispatchQueue.main.async {
            guard fence.isCurrent(token) else { return }
            let current = AVAudioSession.sharedInstance()
            guard current.category == .playAndRecord, current.mode == .spokenAudio else { return }
            queue.async {
                guard fence.isCurrent(token) else { return }
                let session = AVAudioSession.sharedInstance()
                if session.category == .playAndRecord, session.mode == .spokenAudio {
                    try? session.setActive(false, options: .notifyOthersOnDeactivation)
                }
            }
        }
    }

    private func installAudioSessionObservers() {
        removeAudioSessionObservers()
        let nc = NotificationCenter.default
        let interruptObs = nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let type = rawType.flatMap(AVAudioSession.InterruptionType.init(rawValue:))
            guard type == .began else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                let saved = self.stopRecording()
                let reason = "Recording paused due to an audio interruption (call or Siri)."
                self.statusMessage = reason
                self.onUnexpectedStop?(saved, reason)
            }
        }
        let routeObs = nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            let reason = rawReason.flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                if reason == .oldDeviceUnavailable {
                    let saved = self.stopRecording()
                    let msg = "Microphone disconnected — saved your recording."
                    self.statusMessage = msg
                    self.onUnexpectedStop?(saved, msg)
                } else if reason == .newDeviceAvailable || reason == .categoryChange || reason == .routeConfigurationChange {
                    self.scheduleEngineRecoveryOnRouteChange()
                }
            }
        }
        let resetObs = nc.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                let saved = self.stopRecordingInternal(deactivateSession: false, allowFinalDrain: false)
                self.lastCapturedAudioURL = saved
                let msg = "Audio system restarted — saved your recording for transcription."
                self.statusMessage = msg
                self.onUnexpectedStop?(saved, msg)
            }
        }
        var observers: [NSObjectProtocol] = [interruptObs, routeObs, resetObs]
        if let engine = audioEngine {
            let configObs = nc.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: engine,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.scheduleEngineRecoveryOnRouteChange()
                }
            }
            observers.append(configObs)
        }
        sessionObservers = observers
    }

    private func scheduleEngineRecoveryOnRouteChange() {
        guard isRecording else { return }
        let token = captureToken
        configRebuildTask?.cancel()
        configRebuildTask = Task { @MainActor [weak self] in
            // Allow Bluetooth HFP hardware route negotiation to settle before checking/restarting engine.
            try? await Task.sleep(for: .milliseconds(180))
            guard let self, !Task.isCancelled, self.captureToken == token, self.isRecording else { return }
            self.configRebuildTask = nil
            guard let engine = self.audioEngine, !engine.isRunning else { return }
            do {
                let inputNode = engine.inputNode
                inputNode.removeTap(onBus: 0)
                if let writer = self.tapWriter {
                    Self.installAudioTap(
                        on: inputNode,
                        request: self.recognitionRequest,
                        writer: writer,
                        onMeter: { [weak self] rms, count in
                            Task { @MainActor [weak self] in
                                guard let self, self.captureToken == token, self.isRecording else { return }
                                self.audioLevel = rms
                                self.receivedAudioBuffers = count
                                self.waveformSamples.removeFirst()
                                self.waveformSamples.append(rms)
                            }
                        },
                        onDurationLimitReached: { [weak self] in
                            Task { @MainActor [weak self] in
                                guard let self, self.captureToken == token, self.isRecording else { return }
                                let saved = self.stopRecording()
                                let reason = "Reached 15-minute single-take limit — saved your recording for transcription."
                                self.statusMessage = reason
                                self.onUnexpectedStop?(saved, reason)
                            }
                        }
                    )
                }
                engine.prepare()
                try engine.start()
                let rate = Int(engine.inputNode.outputFormat(forBus: 0).sampleRate)
                if rate > 0 { self.sampleRateHz = rate }
            } catch {
                let saved = self.stopRecording()
                let msg = "Audio route changed — saved your recording."
                self.statusMessage = msg
                self.onUnexpectedStop?(saved, msg)
            }
        }
    }

    private func removeAudioSessionObservers() {
        configRebuildTask?.cancel()
        configRebuildTask = nil
        for obs in sessionObservers {
            NotificationCenter.default.removeObserver(obs)
        }
        sessionObservers.removeAll()
    }

    // MARK: - Nonisolated Callback Bridges

    private nonisolated static func pruneOrphanedTempCaptures(olderThanSeconds: TimeInterval = 86_400) {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory
        guard let urls = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-olderThanSeconds)
        for url in urls where url.lastPathComponent.hasPrefix("meeker_capture_") && url.pathExtension == "wav" {
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            if modified < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }

    private nonisolated static func requestSpeechAuthorizationOffMain() async -> SFSpeechRecognizerAuthorizationStatus {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status)
            }
        }
    }

    private nonisolated static func installAudioTap(
        on inputNode: AVAudioInputNode,
        request: SFSpeechAudioBufferRecognitionRequest?,
        writer: AudioTapWriter,
        onMeter: @escaping @Sendable (Double, Int) -> Void,
        onDurationLimitReached: @escaping @Sendable () -> Void
    ) {
        inputNode.removeTap(onBus: 0)
        // Pass format: nil so CoreAudio uses the negotiated bus format without format-mismatch NSExceptions.
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, _ in
            let result = writer.append(buffer)
            guard result.accepted else { return }
            request?.append(buffer)
            if result.hitDurationCap {
                onDurationLimitReached()
            }
            if result.shouldEmitMeter {
                let rms = computeNormalizedRMS(buffer: buffer)
                onMeter(rms, result.count)
            }
        }
    }

    private nonisolated static func startRecognitionTask(
        recognizer: SFSpeechRecognizer,
        request: SFSpeechAudioBufferRecognitionRequest,
        onUpdate: @escaping @Sendable (String?, String?) -> Void
    ) -> SFSpeechRecognitionTask {
        recognizer.recognitionTask(with: request) { result, error in
            let spoken = result?.bestTranscription.formattedString
            let errMsg = error?.localizedDescription
            onUpdate(spoken, errMsg)
        }
    }

    private nonisolated static func computeNormalizedRMS(buffer: AVAudioPCMBuffer) -> Double {
        let frameLength = Int(buffer.frameLength)
        guard frameLength > 0 else { return 0.05 }

        var sum: Double = 0
        if let floatData = buffer.floatChannelData?[0] {
            for i in 0..<frameLength {
                let s = Double(floatData[i])
                sum += s * s
            }
        } else if let int16Data = buffer.int16ChannelData?[0] {
            let scale = 1.0 / Double(Int16.max)
            for i in 0..<frameLength {
                let s = Double(int16Data[i]) * scale
                sum += s * s
            }
        } else {
            return 0.05
        }

        let rms = sqrt(sum / Double(frameLength))
        let db = 20.0 * log10(max(rms, 0.000_01))
        let normalized = (db + 52.0) / 48.0
        return min(1.0, max(0.06, normalized))
    }
}
