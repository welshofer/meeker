import AVFoundation
import Foundation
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

/// Thread-safe audio tap state shared only on CoreAudio's real-time capture callback.
private final class AudioTapWriter: @unchecked Sendable {
    private let lock = NSLock()
    private var audioFile: AVAudioFile?
    let fileURL: URL
    let maxFrames: Int64
    private(set) var bufferCount = 0
    private var totalFrames: Int64 = 0
    private var lastMeterUptime: TimeInterval = 0
    private var didHitLimit = false

    static let meterIntervalSeconds: TimeInterval = 0.065 // ~15Hz UI meter budget

    init(fileURL: URL, sampleRate: Double, channels: UInt32, maxDurationSeconds: Double = 900) {
        self.fileURL = fileURL
        self.maxFrames = Int64(max(10, maxDurationSeconds) * max(8_000, sampleRate))
        try? FileManager.default.removeItem(at: fileURL)
        let pcm16Settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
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
    }

    /// Appends an audio buffer and returns (bufferCount, shouldEmitMeter, hitDurationCap).
    func append(_ buffer: AVAudioPCMBuffer) -> (count: Int, shouldEmitMeter: Bool, hitDurationCap: Bool) {
        lock.lock()
        defer { lock.unlock() }
        bufferCount += 1
        let frames = Int64(buffer.frameLength)
        if !didHitLimit {
            totalFrames += frames
            try? audioFile?.write(from: buffer)
        }
        let hitNow: Bool
        if !didHitLimit && totalFrames >= maxFrames {
            didHitLimit = true
            hitNow = true
        } else {
            hitNow = false
        }

        let now = ProcessInfo.processInfo.systemUptime
        let shouldEmit = (bufferCount == 1) || (now - lastMeterUptime >= Self.meterIntervalSeconds)
        if shouldEmit {
            lastMeterUptime = now
        }
        return (bufferCount, shouldEmit, hitNow)
    }

    func close() -> URL? {
        lock.lock()
        defer { lock.unlock() }
        audioFile = nil
        let count = bufferCount
        guard count > 0, FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        return fileURL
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

    private var audioEngine: AVAudioEngine?
    private var speechRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var tapWriter: AudioTapWriter?
    private var prefixTranscript = ""
    private var lastCapturedAudioURL: URL?
    private var sessionObservers: [NSObjectProtocol] = []
    private var isStarting = false
    private var captureToken = UUID()
    private var isDrainingFinalResult = false
    private var finalDrainTimeoutTask: Task<Void, Never>?

    init() {
        Self.pruneOrphanedTempCaptures()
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

        lastError = nil
        statusMessage = "Requesting microphone..."
        let perms = await requestPermissions()
        guard perms.mic else { return }

        stopRecordingInternal(deactivateSession: false, allowFinalDrain: false)
        let token = UUID()
        captureToken = token
        isDrainingFinalResult = false
        finalDrainTimeoutTask?.cancel()
        finalDrainTimeoutTask = nil

        prefixTranscript = existing.trimmingCharacters(in: .whitespacesAndNewlines)
        liveTranscript = prefixTranscript
        receivedAudioBuffers = 0
        waveformSamples = Array(repeating: 0.08, count: 16)
        lastCapturedAudioURL = nil

        do {
            AudioBriefPlayer.shared.stop()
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

            // Prepare parallel WAV backup file (16-bit PCM) so Cloud Gemini STT works even if Apple Speech stalls.
            let wavURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("meeker_capture_\(Int(Date().timeIntervalSince1970)).wav")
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
                format: inputFormat,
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
    func stopRecording(allowFinalDrain: Bool = true) -> URL? {
        // Text-only conversations also call stop. Leave the shared audio session
        // available for other playback when this recorder is idle.
        if !allowFinalDrain {
            finishDrainingFinalTranscript()
        }
        let url = isRecording ? stopRecordingInternal(deactivateSession: true, allowFinalDrain: allowFinalDrain) : nil
        lastCapturedAudioURL = url
        return url
    }

    @discardableResult
    private func stopRecordingInternal(deactivateSession: Bool, allowFinalDrain: Bool = true) -> URL? {
        if let engine = audioEngine {
            if engine.isRunning {
                engine.stop()
            }
            engine.inputNode.removeTap(onBus: 0)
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
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        return savedURL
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
            guard reason == .oldDeviceUnavailable else { return }
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                let saved = self.stopRecording()
                let msg = "Microphone disconnected — saved your recording."
                self.statusMessage = msg
                self.onUnexpectedStop?(saved, msg)
            }
        }
        sessionObservers = [interruptObs, routeObs]
    }

    private func removeAudioSessionObservers() {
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
        format: AVAudioFormat,
        request: SFSpeechAudioBufferRecognitionRequest?,
        writer: AudioTapWriter,
        onMeter: @escaping @Sendable (Double, Int) -> Void,
        onDurationLimitReached: @escaping @Sendable () -> Void
    ) {
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            request?.append(buffer)
            let result = writer.append(buffer)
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
