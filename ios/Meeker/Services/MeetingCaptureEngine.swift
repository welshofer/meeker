import AVFoundation
import Foundation
import MeekerCore
import Observation

/// Thread-safe rolling 16 kHz / native-rate PCM16 WAV segment writer.
/// CoreAudio's real-time tap callback only copies PCM frames in-memory and dispatches
/// all `AVAudioFile.write` and file-rotation disk I/O onto a dedicated serial `.userInitiated` queue.
private final class MeetingRollingTapWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let writeQueue = DispatchQueue(label: "com.meeker.meeting.wavwriter", qos: .userInitiated)
    private var sampleRate: Double
    private var channels: UInt32
    private var commonFormat: AVAudioCommonFormat = .pcmFormatFloat32
    private var interleaved: Bool = false
    private var chunkMaxFrames: Int64
    private let chunkDurationSeconds: Double
    private var currentFile: AVAudioFile?
    private var currentURL: URL?
    private var currentFrames: Int64 = 0
    private var chunkCounter = 0
    private var chunkStartSeconds = 0
    private var totalSeconds: Double = 0
    private var isPaused = false
    private var lastMeterUptime: TimeInterval = 0

    static let meterIntervalSeconds: TimeInterval = 0.08

    init(
        sampleRate: Double,
        channels: UInt32,
        chunkDurationSeconds: Double = 25,
        startingChunkIndex: Int = 0,
        startingOffsetSeconds: Double = 0
    ) {
        self.sampleRate = max(8_000, sampleRate)
        self.channels = max(1, channels)
        self.chunkDurationSeconds = max(8, chunkDurationSeconds)
        self.chunkMaxFrames = Int64(self.chunkDurationSeconds * self.sampleRate)
        self.chunkCounter = max(0, startingChunkIndex)
        self.totalSeconds = max(0, startingOffsetSeconds)
    }

    func snapshotProgress() -> (nextChunkIndex: Int, totalSeconds: Double) {
        lock.lock()
        defer { lock.unlock() }
        return (chunkCounter, totalSeconds)
    }

    func setPaused(_ paused: Bool) {
        lock.lock()
        isPaused = paused
        lock.unlock()
    }

    private func openNextChunkOnWriteQueue(
        rate: Double,
        ch: UInt32,
        commonFormat fmt: AVAudioCommonFormat,
        interleaved isInterleaved: Bool
    ) {
        let idx = lock.withLock { chunkCounter }
        let startSec = lock.withLock { Int(totalSeconds.rounded(.down)) }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker_mtg_chunk_\(Int(Date().timeIntervalSince1970))_\(idx)_\(UUID().uuidString.prefix(8)).wav")
        try? FileManager.default.removeItem(at: url)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: rate,
            AVNumberOfChannelsKey: ch,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        sampleRate = rate
        channels = ch
        commonFormat = fmt
        interleaved = isInterleaved
        chunkMaxFrames = Int64(chunkDurationSeconds * rate)
        currentURL = url
        currentFrames = 0
        chunkStartSeconds = startSec
        currentFile = try? AVAudioFile(forWriting: url, settings: settings, commonFormat: fmt, interleaved: isInterleaved)
        if currentFile != nil {
            AppleDataProtection.applyProtection(to: url, excludeFromBackup: true)
        }
    }

    struct CompletedChunk: Sendable {
        let chunkIndex: Int
        let startSeconds: Int
        let durationSeconds: Int
        let fileURL: URL
    }

    /// Real-time audio tap entry point: never performs disk I/O on CoreAudio's thread.
    func enqueue(
        _ buffer: AVAudioPCMBuffer,
        onChunkReady: @escaping @Sendable (CompletedChunk) -> Void
    ) -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        let (paused, shouldEmit): (Bool, Bool) = lock.withLock {
            if isPaused { return (true, false) }
            let emit = (now - lastMeterUptime) >= Self.meterIntervalSeconds
            if emit { lastMeterUptime = now }
            return (false, emit)
        }
        guard !paused, buffer.frameLength > 0 else { return false }

        // Deep-copy PCM frames out of CoreAudio's reusable tap buffer before returning.
        guard let copy = Self.copyPCMBuffer(buffer) else { return shouldEmit }
        nonisolated(unsafe) let transferredCopy = copy

        writeQueue.async { [self] in
            if lock.withLock({ isPaused }) { return }
            let bufRate = max(8_000, transferredCopy.format.sampleRate)
            let bufChannels = max(1, transferredCopy.format.channelCount)
            let bufCommonFormat = transferredCopy.format.commonFormat
            let bufInterleaved = transferredCopy.format.isInterleaved

            // If hardware format changed mid-flight (e.g. Bluetooth HFP switch or Int16/interleaved route),
            // cleanly seal the current chunk before opening a matching AVAudioFile processingFormat.
            if currentFile != nil
                && (bufRate != sampleRate || bufChannels != channels || bufCommonFormat != commonFormat || bufInterleaved != interleaved) {
                if let sealed = sealCurrentChunkOnWriteQueue() {
                    onChunkReady(sealed)
                }
            }
            if currentFile == nil {
                openNextChunkOnWriteQueue(rate: bufRate, ch: bufChannels, commonFormat: bufCommonFormat, interleaved: bufInterleaved)
            }
            try? currentFile?.write(from: transferredCopy)
            let frames = Int64(transferredCopy.frameLength)
            currentFrames += frames
            lock.withLock {
                totalSeconds += Double(frames) / sampleRate
            }

            if currentFrames >= chunkMaxFrames, let completed = sealCurrentChunkOnWriteQueue() {
                openNextChunkOnWriteQueue(rate: bufRate, ch: bufChannels, commonFormat: bufCommonFormat, interleaved: bufInterleaved)
                onChunkReady(completed)
            }
        }
        return shouldEmit
    }

    private func sealCurrentChunkOnWriteQueue() -> CompletedChunk? {
        currentFile = nil
        guard let url = currentURL, currentFrames > Int64(sampleRate * 0.6),
              FileManager.default.fileExists(atPath: url.path) else {
            if let url = currentURL { try? FileManager.default.removeItem(at: url) }
            currentURL = nil
            currentFrames = 0
            return nil
        }
        AppleDataProtection.applyProtection(to: url, excludeFromBackup: true)
        let dur = max(1, Int((Double(currentFrames) / sampleRate).rounded()))
        let idx = lock.withLock { () -> Int in
            let current = chunkCounter
            chunkCounter += 1
            return current
        }
        let done = CompletedChunk(
            chunkIndex: idx,
            startSeconds: chunkStartSeconds,
            durationSeconds: dur,
            fileURL: url
        )
        currentURL = nil
        currentFrames = 0
        return done
    }

    func flushFinal() -> CompletedChunk? {
        writeQueue.sync {
            sealCurrentChunkOnWriteQueue()
        }
    }

    private static func copyPCMBuffer(_ source: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: source.format, frameCapacity: source.frameLength) else {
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

/// Real-time long-form Live Meeting Mode engine: captures rolling 25-second bounded WAV chunks,
/// uploads each segment for Cloud STT / Gemini speaker diarization & incremental action extraction,
/// immediately deletes local temp audio after upload, and synthesizes executive Minutes on stop.
@MainActor
@Observable
final class MeetingCaptureEngine {
    var meeting: MeetingSession?
    var extractedActions: [ActionItem] = []
    var finalizedReport: WhitePaperReport?
    var isRecording = false
    var isPaused = false
    var isStarting = false
    var isFinalizing = false
    var uploadingChunksCount = 0
    var failedChunksCount = 0
    var isRetryingFailedChunks = false
    var isAudioInterrupted = false
    var elapsedSeconds = 0
    var waveformSamples: [Double] = Array(repeating: 0.08, count: 16)
    var statusMessage = "Ready to capture a multi-speaker meeting."
    var lastError: String?
    private(set) var microphoneError: String?

    @ObservationIgnored private var audioEngine: AVAudioEngine?
    @ObservationIgnored private var tapWriter: MeetingRollingTapWriter?
    @ObservationIgnored private var elapsedTimer: Timer?
    @ObservationIgnored private var pendingUploadQueue: [(chunk: MeetingRollingTapWriter.CompletedChunk, meetingId: String, model: MeekerAppModel)] = []
    @ObservationIgnored private var uploadWorkerTask: Task<Void, Never>?
    @ObservationIgnored private var uploadSessionGeneration: UInt64 = 0
    @ObservationIgnored private var failedChunks: [MeetingRollingTapWriter.CompletedChunk] = []
    @ObservationIgnored private var activeModel: MeekerAppModel?
    @ObservationIgnored private var activeMeetingId: String?
    @ObservationIgnored private var nextChunkIndexSeed = 0
    @ObservationIgnored private var totalCapturedSecondsSeed: Double = 0
    @ObservationIgnored nonisolated(unsafe) private var interruptionObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var routeChangeObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var configChangeObserver: NSObjectProtocol?
    @ObservationIgnored nonisolated(unsafe) private var mediaResetObserver: NSObjectProtocol?
    @ObservationIgnored private var routeRebuildTask: Task<Void, Never>?
    @ObservationIgnored private var userRequestedPause = false
    @ObservationIgnored private let audioSessionFence = AudioSessionGenerationFence.sharedSpokenCapture
    private let audioSessionQueue = AudioSessionGenerationFence.spokenCaptureDeactivationQueue

    deinit {
        let nc = NotificationCenter.default
        if let obs = interruptionObserver { nc.removeObserver(obs) }
        if let obs = routeChangeObserver { nc.removeObserver(obs) }
        if let obs = configChangeObserver { nc.removeObserver(obs) }
        if let obs = mediaResetObserver { nc.removeObserver(obs) }
    }

    private static let maxRetainedFailedChunks = 12

    var formattedElapsed: String {
        let mins = elapsedSeconds / 60
        let secs = elapsedSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    func startMeeting(title: String, model: MeekerAppModel) async {
        guard !isRecording, !isStarting else { return }
        let startGuard = MeetingStartGuard(
            sessionGeneration: uploadSessionGeneration,
            accountBoundaryToken: model.accountBoundaryToken
        )
        func canProceed() -> Bool {
            startGuard.canProceed(
                currentGeneration: uploadSessionGeneration,
                currentAccountBoundaryToken: model.accountBoundaryToken,
                isTaskCancelled: Task.isCancelled
            )
        }
        guard canProceed() else { return }

        DispatchQueue.global(qos: .utility).async {
            _ = AccountBoundaryCleanup.purgeTransientAudioFiles(olderThanSeconds: 86_400)
        }
        isStarting = true
        lastError = nil
        microphoneError = nil
        finalizedReport = nil
        extractedActions = []
        elapsedSeconds = 0
        statusMessage = "Requesting microphone & opening meeting room..."

        defer {
            if uploadSessionGeneration == startGuard.sessionGeneration {
                isStarting = false
            }
        }

        let micGranted = await AVAudioApplication.requestRecordPermission()
        guard canProceed() else { return }
        guard micGranted else {
            lastError = "Microphone access is required for Live Meeting Mode. Enable it in \(MeekerPlatform.settingsAppName) → Meeker."
            statusMessage = "Microphone permission needed."
            return
        }

        var attemptedAudioCapture = false
        do {
            let started = try await model.startCloudMeetingSession(title: title.trimmingCharacters(in: .whitespacesAndNewlines))
            guard canProceed() else { return }
            await prepareForSessionActivation()
            guard canProceed() else { return }

            self.meeting = started
            self.activeModel = model
            self.activeMeetingId = started.id
            self.nextChunkIndexSeed = 0
            self.totalCapturedSecondsSeed = 0
            self.userRequestedPause = false
            self.isPaused = false
            self.clearFailedChunks()

            attemptedAudioCapture = true
            try startAudioCapture(meetingId: started.id, model: model)
            guard canProceed() else {
                if uploadSessionGeneration == startGuard.sessionGeneration {
                    self.meeting = nil
                    self.activeModel = nil
                    self.activeMeetingId = nil
                    stopAudioInternal()
                    LiveActivityManager.shared.end()
                }
                return
            }

            installAudioSessionObservers()
            isRecording = true
            isPaused = false
            isAudioInterrupted = false
            statusMessage = "Recording & diarizing live in 25s rolling segments (background audio active)..."
            startTimer()
            LiveActivityManager.shared.start(sessionId: started.id, meeting: true)
            updateMeetingLiveActivity(audioLevel: 0.14)
            MeekerHaptics.recordingStarted()
        } catch {
            if uploadSessionGeneration == startGuard.sessionGeneration {
                self.meeting = nil
                self.activeModel = nil
                self.activeMeetingId = nil
                if attemptedAudioCapture {
                    stopAudioInternal()
                    LiveActivityManager.shared.end()
                }
            }
            guard canProceed() else { return }
            lastError = error.localizedDescription
            statusMessage = "Could not start meeting."
            if !attemptedAudioCapture {
                stopAudioInternal()
                LiveActivityManager.shared.end()
            }
        }
    }

    func togglePause() {
        guard isRecording, !isAudioInterrupted else { return }
        routeRebuildTask?.cancel()
        routeRebuildTask = nil
        if isPaused {
            userRequestedPause = false
            if audioEngine?.isRunning != true {
                guard restartMeetingAudio() else { return }
            }
            isPaused = false
        } else {
            userRequestedPause = true
            isPaused = true
        }
        tapWriter?.setPaused(isPaused)
        if isPaused, let progress = tapWriter?.snapshotProgress() { elapsedSeconds = Int(progress.totalSeconds) }
        statusMessage = isPaused
            ? "Paused — tap Resume when discussion continues."
            : "Recording & diarizing live in 25s rolling segments (background audio active)..."
        updateMeetingLiveActivity(audioLevel: isPaused ? 0.05 : 0.2)
        MeekerHaptics.lightTap()
    }

    private func restartMeetingAudio() -> Bool {
        guard let id = activeMeetingId, let model = activeModel else { return false }
        do {
            try startAudioCapture(meetingId: id, model: model)
            microphoneError = nil
            return true
        } catch {
            isPaused = true
            stopAudioInternal()
            microphoneError = "Could not resume the microphone. Tap Resume to try again. \(error.localizedDescription)"
            updateMeetingLiveActivity(audioLevel: 0)
            return false
        }
    }

    func renameSpeaker(speakerId: String, newName: String, model: MeekerAppModel) async {
        guard let mtgId = meeting?.id else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        do {
            let updated = try await model.renameCloudMeetingSpeakers(meetingId: mtgId, speakerNames: [speakerId: trimmed])
            self.meeting = updated
            for idx in extractedActions.indices {
                if extractedActions[idx].assignee == speakerId {
                    extractedActions[idx].assignee = trimmed
                }
                if extractedActions[idx].speaker == speakerId {
                    extractedActions[idx].speaker = trimmed
                }
            }
            MeekerHaptics.lightTap()
        } catch {
            lastError = error.localizedDescription
        }
    }

    func finishAndSynthesize(titleOverride: String?, model: MeekerAppModel) async {
        guard let mtgId = meeting?.id, !isFinalizing else { return }
        let finalizeGuard = MeetingStartGuard(
            sessionGeneration: uploadSessionGeneration,
            accountBoundaryToken: model.accountBoundaryToken
        )
        let finalizationPolicy = MeetingFinalizationPolicy(guard: finalizeGuard)
        func evaluatePolicy() -> MeetingFinalizationPolicy.Evaluation {
            finalizationPolicy.evaluate(
                currentGeneration: uploadSessionGeneration,
                currentAccountBoundaryToken: model.accountBoundaryToken,
                isTaskCancelled: Task.isCancelled
            )
        }
        guard evaluatePolicy().canProceed else { return }

        isFinalizing = true
        defer {
            if evaluatePolicy().shouldClearFinalizing {
                isFinalizing = false
            }
        }
        microphoneError = nil
        lastError = nil
        statusMessage = "Flushing final audio segment..."
        stopTimer()

        let wasRecording = isRecording
        let finalChunk = tapWriter?.flushFinal()
        removeAudioSessionObservers()
        stopAudioInternal()
        isRecording = false
        isPaused = false
        userRequestedPause = false
        isAudioInterrupted = false
        LiveActivityManager.shared.end()
        if wasRecording {
            MeekerHaptics.recordingStopped()
        }

        if let finalChunk {
            enqueueChunkUpload(finalChunk, meetingId: mtgId, model: model)
        }

        // Wait for the serialized upload worker to drain all pending rolling chunks before finalizing
        if let worker = uploadWorkerTask {
            await worker.value
        }
        let postDrain = evaluatePolicy()
        if postDrain.shouldClearUploadWorkerTask {
            uploadWorkerTask = nil
        }
        guard postDrain.shouldRetryQueuedSegments else { return }

        // Retry any network-queued segments before final synthesis so nothing spoken during a Wi-Fi blip is lost
        if !failedChunks.isEmpty {
            statusMessage = "Uploading \(failedChunks.count) queued segment\(failedChunks.count == 1 ? "" : "s") before finalizing..."
            await retryFailedChunks(model: model)
        }
        guard evaluatePolicy().shouldFinalize else { return }

        statusMessage = "Synthesizing executive Meeting Minutes & Memory..."
        do {
            let result = try await model.finalizeCloudMeetingSession(
                meetingId: mtgId,
                title: titleOverride,
                expectedAccountBoundaryToken: finalizeGuard.accountBoundaryToken
            )
            guard evaluatePolicy().shouldApplyResult else { return }
            self.meeting = result.meeting
            self.extractedActions = result.actionItems
            self.finalizedReport = result.report
            clearFailedChunks()
            statusMessage = "Minutes saved! Export to Google Docs or Slides below."
            MeekerHaptics.actionApproved()
        } catch {
            let isCancellationError = (error is CancellationError)
                || ((error as? URLError)?.code == .cancelled)
            guard evaluatePolicy().shouldSurfaceError(isCancellationError: isCancellationError) else {
                return
            }
            lastError = error.localizedDescription
            statusMessage = "Could not finalize minutes."
        }
    }

    func retryFailedChunks(model: MeekerAppModel) async {
        guard let mtgId = meeting?.id ?? activeMeetingId, !failedChunks.isEmpty, !isRetryingFailedChunks else { return }
        let retryGuard = MeetingStartGuard(
            sessionGeneration: uploadSessionGeneration,
            accountBoundaryToken: model.accountBoundaryToken
        )
        let generation = retryGuard.sessionGeneration
        isRetryingFailedChunks = true
        defer {
            if uploadSessionGeneration == generation {
                isRetryingFailedChunks = false
            }
        }

        let queued = failedChunks
        failedChunks.removeAll()
        failedChunksCount = 0

        for chunk in queued {
            if !retryGuard.canProceed(
                currentGeneration: uploadSessionGeneration,
                currentAccountBoundaryToken: model.accountBoundaryToken,
                isTaskCancelled: Task.isCancelled
            ) {
                try? FileManager.default.removeItem(at: chunk.fileURL)
                continue
            }
            let outcome = await uploadChunkWithRetries(
                chunk,
                meetingId: mtgId,
                model: model,
                maxAttempts: 2,
                sessionGeneration: generation
            )
            let isSessionActive = uploadSessionGeneration == generation
                && model.accountBoundaryToken == retryGuard.accountBoundaryToken
            let disposition = MeetingChunkRetryPolicy.disposition(
                for: outcome,
                isTaskCancelled: Task.isCancelled,
                isSessionActive: isSessionActive
            )
            switch disposition {
            case .deleteTempFile:
                try? FileManager.default.removeItem(at: chunk.fileURL)
            case .retainForRetry:
                retainFailedChunk(chunk)
            }
        }
        if retryGuard.canProceed(
            currentGeneration: uploadSessionGeneration,
            currentAccountBoundaryToken: model.accountBoundaryToken,
            isTaskCancelled: Task.isCancelled
        ) && failedChunks.isEmpty {
            lastError = nil
        }
    }

    func cancelAndCleanup() {
        uploadSessionGeneration &+= 1
        stopTimer()
        removeAudioSessionObservers()
        _ = tapWriter?.flushFinal().map { try? FileManager.default.removeItem(at: $0.fileURL) }
        stopAudioInternal()
        clearFailedChunks()
        LiveActivityManager.shared.end()
        isStarting = false
        isFinalizing = false
        isRetryingFailedChunks = false
        isRecording = false
        isPaused = false
        userRequestedPause = false
        isAudioInterrupted = false
        activeModel = nil
        activeMeetingId = nil
        uploadWorkerTask?.cancel()
        uploadWorkerTask = nil
        for queued in pendingUploadQueue {
            try? FileManager.default.removeItem(at: queued.chunk.fileURL)
        }
        pendingUploadQueue.removeAll()
        uploadingChunksCount = 0
    }

    private func startTimer() {
        stopTimer()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, !self.isPaused, !self.isAudioInterrupted else { return }
                guard self.audioEngine?.isRunning == true, let progress = self.tapWriter?.snapshotProgress() else { return }
                self.elapsedSeconds = Int(progress.totalSeconds)
            }
        }
    }

    private func stopTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
    }

    private func startAudioCapture(meetingId: String, model: MeekerAppModel) throws {
        // Keep AVAudioSession active across internal route/config restarts to avoid spurious deactivation notifications.
        stopAudioInternal(deactivateSession: false)
        AudioBriefPlayer.shared.stop()
        audioSessionFence.advance()
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: .spokenAudio,
            options: [.duckOthers, .defaultToSpeaker, .meekerBluetoothHFP]
        )
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        let engine = AVAudioEngine()
        self.audioEngine = engine
        let inputNode = engine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(domain: "MeekerMeeting", code: 1, userInfo: [NSLocalizedDescriptionKey: "No active microphone input format."])
        }

        let writer = MeetingRollingTapWriter(
            sampleRate: inputFormat.sampleRate,
            channels: inputFormat.channelCount,
            chunkDurationSeconds: 25,
            startingChunkIndex: nextChunkIndexSeed,
            startingOffsetSeconds: totalCapturedSecondsSeed
        )
        // A route rebuild or manual recovery must respect a user pause
        // before the first audio buffer can arrive.
        writer.setPaused(isPaused)
        self.tapWriter = writer

        Self.installRollingTap(
            on: inputNode,
            writer: writer,
            onMeter: { [weak self] rms in
                Task { @MainActor [weak self] in
                    guard let self, self.isRecording, !self.isPaused, !self.isAudioInterrupted else { return }
                    self.waveformSamples.removeFirst()
                    self.waveformSamples.append(rms)
                    self.updateMeetingLiveActivity(audioLevel: rms)
                }
            },
            onChunkReady: { [weak self] chunk in
                Task { @MainActor [weak self] in
                    guard let self, self.activeMeetingId == meetingId else {
                        try? FileManager.default.removeItem(at: chunk.fileURL)
                        return
                    }
                    self.enqueueChunkUpload(chunk, meetingId: meetingId, model: model)
                }
            }
        )

        engine.prepare()
        try engine.start()

        if let prevObs = configChangeObserver {
            NotificationCenter.default.removeObserver(prevObs)
        }
        configChangeObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.scheduleDebouncedRouteRebuild()
            }
        }
    }

    private func enqueueChunkUpload(
        _ chunk: MeetingRollingTapWriter.CompletedChunk,
        meetingId: String,
        model: MeekerAppModel
    ) {
        let generation = uploadSessionGeneration
        pendingUploadQueue.append((chunk, meetingId, model))
        uploadingChunksCount = pendingUploadQueue.count + (uploadWorkerTask != nil ? 1 : 0)
        guard uploadWorkerTask == nil else { return }
        // Serialize chunk uploads strictly FIFO so overlapping 25s chunks never race and overwrite Firestore.
        uploadWorkerTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.uploadSessionGeneration == generation {
                    self.uploadWorkerTask = nil
                    self.uploadingChunksCount = self.pendingUploadQueue.count
                }
            }
            while !Task.isCancelled && self.uploadSessionGeneration == generation && !self.pendingUploadQueue.isEmpty {
                let next = self.pendingUploadQueue.removeFirst()
                self.uploadingChunksCount = self.pendingUploadQueue.count + 1
                let outcome = await self.uploadChunkWithRetries(
                    next.chunk,
                    meetingId: next.meetingId,
                    model: next.model,
                    maxAttempts: 3,
                    sessionGeneration: generation
                )
                let disposition = MeetingChunkRetryPolicy.disposition(
                    for: outcome,
                    isTaskCancelled: Task.isCancelled,
                    isSessionActive: self.uploadSessionGeneration == generation
                )
                switch disposition {
                case .deleteTempFile:
                    try? FileManager.default.removeItem(at: next.chunk.fileURL)
                    if outcome == .succeeded && self.uploadSessionGeneration == generation {
                        self.updateMeetingLiveActivity(audioLevel: self.waveformSamples.last ?? 0.2)
                    }
                case .retainForRetry:
                    // Keep WAV safely on disk (bounded queue) so temporary Wi-Fi drops never lose spoken content
                    self.retainFailedChunk(next.chunk)
                }
            }
        }
    }

    private func uploadChunkWithRetries(
        _ chunk: MeetingRollingTapWriter.CompletedChunk,
        meetingId: String,
        model: MeekerAppModel,
        maxAttempts: Int,
        sessionGeneration: UInt64
    ) async -> MeetingChunkUploadOutcome {
        guard !Task.isCancelled, uploadSessionGeneration == sessionGeneration else {
            return .cancelled
        }
        let fileURL = chunk.fileURL
        let rawData: Data? = await Task.detached(priority: .utility) {
            try? Data(contentsOf: fileURL)
        }.value
        guard !Task.isCancelled, uploadSessionGeneration == sessionGeneration else {
            return .cancelled
        }
        guard let rawData, rawData.count > 1200 else {
            return .succeeded
        }
        let maxSpeakers = max(2, model.preferences.maxSpeakers)
        let outcome = await MeetingChunkRetryPolicy.runWithRetries(
            maxAttempts: maxAttempts,
            isCancelled: { Task.isCancelled || self.uploadSessionGeneration != sessionGeneration }
        ) {
            let resp = try await model.uploadCloudMeetingChunk(
                meetingId: meetingId,
                chunkIndex: chunk.chunkIndex,
                startSeconds: chunk.startSeconds,
                durationSeconds: chunk.durationSeconds,
                audioData: rawData,
                maxSpeakers: maxSpeakers
            )
            guard !Task.isCancelled, self.uploadSessionGeneration == sessionGeneration else {
                throw CancellationError()
            }
            self.meeting = resp.meeting
            if !resp.newActionItems.isEmpty {
                for item in resp.newActionItems where !self.extractedActions.contains(where: { $0.id == item.id }) {
                    self.extractedActions.append(item)
                }
            }
            self.lastError = nil
        }
        if case .failedRetriable(let reason) = outcome,
           !Task.isCancelled,
           uploadSessionGeneration == sessionGeneration {
            self.lastError = "Segment #\(chunk.chunkIndex + 1) queued for retry: \(reason)"
        }
        return outcome
    }

    private func retainFailedChunk(_ chunk: MeetingRollingTapWriter.CompletedChunk) {
        failedChunks.append(chunk)
        while failedChunks.count > Self.maxRetainedFailedChunks {
            let dropped = failedChunks.removeFirst()
            try? FileManager.default.removeItem(at: dropped.fileURL)
        }
        failedChunksCount = failedChunks.count
    }

    private func clearFailedChunks() {
        for c in failedChunks {
            try? FileManager.default.removeItem(at: c.fileURL)
        }
        failedChunks.removeAll()
        failedChunksCount = 0
    }

    private func updateMeetingLiveActivity(audioLevel: Double) {
        guard isRecording else { return }
        let latestLine = meeting?.segments.last.map { "\($0.speakerLabel): \($0.text)" }
            ?? ""
        LiveActivityManager.shared.update(
            transcript: latestLine,
            detectedActions: extractedActions.count,
            isAnalyzing: uploadingChunksCount > 0,
            audioLevel: audioLevel,
            meetingSeconds: elapsedSeconds,
            paused: isPaused,
            interrupted: isAudioInterrupted || (!isPaused && audioEngine?.isRunning != true)
        )
    }

    private func installAudioSessionObservers() {
        removeAudioSessionObservers()
        let nc = NotificationCenter.default
        let session = AVAudioSession.sharedInstance()

        interruptionObserver = nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            let rawOpts = notification.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                guard let rawType, let type = AVAudioSession.InterruptionType(rawValue: rawType) else { return }
                switch type {
                case .began:
                    self.isAudioInterrupted = true
                    self.tapWriter?.setPaused(true)
                    if let flushed = self.tapWriter?.flushFinal(), let mtgId = self.activeMeetingId, let model = self.activeModel {
                        self.enqueueChunkUpload(flushed, meetingId: mtgId, model: model)
                    }
                    if let progress = self.tapWriter?.snapshotProgress() {
                        self.nextChunkIndexSeed = progress.nextChunkIndex
                        self.totalCapturedSecondsSeed = progress.totalSeconds
                        self.elapsedSeconds = Int(progress.totalSeconds)
                    }
                    self.audioEngine?.pause()
                    self.updateMeetingLiveActivity(audioLevel: 0)
                    self.statusMessage = "Audio interrupted. Waiting for the microphone."
                case .ended:
                    guard self.isAudioInterrupted else { return }
                    self.isAudioInterrupted = false
                    defer { self.updateMeetingLiveActivity(audioLevel: 0) }
                    let allowed = AVAudioSession.InterruptionOptions(rawValue: rawOpts ?? 0).contains(.shouldResume)
                    guard MeetingActivityClock.shouldResume(wasPaused: self.isPaused, systemAllows: allowed) else {
                        self.isPaused = true
                        self.userRequestedPause = true
                        self.statusMessage = "Paused. Tap Resume when you’re ready."
                        return
                    }
                    if self.restartMeetingAudio() {
                        self.statusMessage = "Audio recovered. Recording meeting."
                    }
                @unknown default:
                    break
                }
            }
        }

        routeChangeObserver = nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] notification in
            let rawReason = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, !self.isAudioInterrupted else { return }
                guard let rawReason, let reason = AVAudioSession.RouteChangeReason(rawValue: rawReason) else { return }
                guard reason == .newDeviceAvailable
                    || reason == .oldDeviceUnavailable
                    || reason == .categoryChange
                    || reason == .routeConfigurationChange
                    || reason == .override else { return }
                self.scheduleDebouncedRouteRebuild()
            }
        }

        mediaResetObserver = nc.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording else { return }
                self.routeRebuildTask?.cancel()
                self.routeRebuildTask = nil
                self.tapWriter?.setPaused(true)
                if let flushed = self.tapWriter?.flushFinal(), let mtgId = self.activeMeetingId, let model = self.activeModel {
                    self.enqueueChunkUpload(flushed, meetingId: mtgId, model: model)
                }
                if let progress = self.tapWriter?.snapshotProgress() {
                    self.nextChunkIndexSeed = progress.nextChunkIndex
                    self.totalCapturedSecondsSeed = progress.totalSeconds
                }
                self.stopAudioInternal(deactivateSession: false)
                guard MeetingAudioPausePolicy.shouldResumeOnRouteRebuildRetry(
                    isRecording: self.isRecording,
                    isAudioInterrupted: self.isAudioInterrupted,
                    userRequestedPause: self.userRequestedPause
                ) else {
                    self.updateMeetingLiveActivity(audioLevel: 0)
                    return
                }
                self.routeRebuildTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    await self.prepareForSessionActivation()
                    guard !Task.isCancelled,
                          MeetingAudioPausePolicy.shouldResumeOnRouteRebuildRetry(
                              isRecording: self.isRecording,
                              isAudioInterrupted: self.isAudioInterrupted,
                              userRequestedPause: self.userRequestedPause
                          ) else { return }
                    self.isPaused = false
                    if self.restartMeetingAudio() {
                        self.statusMessage = "Audio system restarted — recording resumed."
                    } else {
                        // Hardware audio services may still be re-initializing; retry once after 250ms.
                        try? await Task.sleep(for: .milliseconds(250))
                        guard !Task.isCancelled else { return }
                        await self.prepareForSessionActivation()
                        guard !Task.isCancelled,
                              MeetingAudioPausePolicy.shouldResumeOnRouteRebuildRetry(
                                  isRecording: self.isRecording,
                                  isAudioInterrupted: self.isAudioInterrupted,
                                  userRequestedPause: self.userRequestedPause
                              ) else { return }
                        self.isPaused = false
                        if self.restartMeetingAudio() {
                            self.statusMessage = "Audio system restarted — recording resumed."
                        }
                    }
                    self.updateMeetingLiveActivity(audioLevel: 0)
                }
            }
        }
    }

    private func scheduleDebouncedRouteRebuild() {
        guard isRecording, !isAudioInterrupted else { return }
        routeRebuildTask?.cancel()
        routeRebuildTask = Task { @MainActor [weak self] in
            // Wait 150ms for Bluetooth HFP codec negotiation to settle before rebuilding AVAudioEngine.
            try? await Task.sleep(for: .milliseconds(150))
            guard let self, !Task.isCancelled, self.isRecording, !self.isAudioInterrupted else { return }
            self.routeRebuildTask = nil
            // Stop appending before sealing the previous route's final segment.
            self.tapWriter?.setPaused(true)
            if let flushed = self.tapWriter?.flushFinal(), let mtgId = self.activeMeetingId, let model = self.activeModel {
                self.enqueueChunkUpload(flushed, meetingId: mtgId, model: model)
            }
            if let progress = self.tapWriter?.snapshotProgress() {
                self.nextChunkIndexSeed = progress.nextChunkIndex
                self.totalCapturedSecondsSeed = progress.totalSeconds
            }
            if self.userRequestedPause || self.isPaused {
                self.stopAudioInternal(deactivateSession: false)
            } else if !self.restartMeetingAudio() {
                // Bluetooth HFP profile negotiation can occasionally take >150ms; retry once after 250ms,
                // never un-pausing if the user explicitly paused during the retry window.
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                await self.prepareForSessionActivation()
                guard !Task.isCancelled,
                      MeetingAudioPausePolicy.shouldResumeOnRouteRebuildRetry(
                          isRecording: self.isRecording,
                          isAudioInterrupted: self.isAudioInterrupted,
                          userRequestedPause: self.userRequestedPause
                      ) else { return }
                self.isPaused = false
                _ = self.restartMeetingAudio()
            }
            self.updateMeetingLiveActivity(audioLevel: 0)
        }
    }

    private func removeAudioSessionObservers() {
        routeRebuildTask?.cancel()
        routeRebuildTask = nil
        let nc = NotificationCenter.default
        if let obs = interruptionObserver { nc.removeObserver(obs) }
        if let obs = routeChangeObserver { nc.removeObserver(obs) }
        if let obs = configChangeObserver { nc.removeObserver(obs) }
        if let obs = mediaResetObserver { nc.removeObserver(obs) }
        interruptionObserver = nil
        routeChangeObserver = nil
        configChangeObserver = nil
        mediaResetObserver = nil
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

    private func stopAudioInternal(deactivateSession: Bool = true) {
        if let obs = configChangeObserver {
            NotificationCenter.default.removeObserver(obs)
            configChangeObserver = nil
        }
        tapWriter?.setPaused(true)
        if let engine = audioEngine {
            if engine.isRunning {
                engine.stop()
            }
            engine.inputNode.removeTap(onBus: 0)
            engine.reset()
        }
        audioEngine = nil
        tapWriter = nil
        if deactivateSession {
            scheduleOffMainSessionDeactivation()
        } else {
            audioSessionFence.advance()
        }
    }

    private nonisolated static func installRollingTap(
        on inputNode: AVAudioInputNode,
        writer: MeetingRollingTapWriter,
        onMeter: @escaping @Sendable (Double) -> Void,
        onChunkReady: @escaping @Sendable (MeetingRollingTapWriter.CompletedChunk) -> Void
    ) {
        inputNode.removeTap(onBus: 0)
        // Pass format: nil so CoreAudio delivers the negotiated hardware bus format without NSException mismatches.
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, _ in
            let emitMeter = writer.enqueue(buffer, onChunkReady: onChunkReady)
            guard emitMeter else { return }
            let n = Int(buffer.frameLength)
            let step = max(1, buffer.stride)
            if let data = buffer.floatChannelData?[0] {
                let samples = UnsafeBufferPointer(start: data, count: n * step)
                onMeter(AudioPCMLevelMeter.normalizedRMS(floatSamples: samples, stride: step))
            } else if let data = buffer.int16ChannelData?[0] {
                let samples = UnsafeBufferPointer(start: data, count: n * step)
                onMeter(AudioPCMLevelMeter.normalizedRMS(int16Samples: samples, stride: step))
            }
        }
    }
}
