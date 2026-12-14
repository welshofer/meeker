import AVFoundation
import Foundation
import MeekerCore
import Observation

/// Thread-safe rolling 16 kHz / native-rate PCM16 WAV segment writer used on CoreAudio's real-time thread.
/// Automatically rotates bounded 25-second WAV files so even a 90-minute meeting stays under ~1 MB RAM.
private final class MeetingRollingTapWriter: @unchecked Sendable {
    private let lock = NSLock()
    private let sampleRate: Double
    private let channels: UInt32
    private let chunkMaxFrames: Int64
    private var currentFile: AVAudioFile?
    private var currentURL: URL?
    private var currentFrames: Int64 = 0
    private var chunkCounter = 0
    private var chunkStartSeconds = 0
    private var totalSeconds: Double = 0
    private var isPaused = false
    private var lastMeterUptime: TimeInterval = 0

    static let meterIntervalSeconds: TimeInterval = 0.08

    init(sampleRate: Double, channels: UInt32, chunkDurationSeconds: Double = 25) {
        self.sampleRate = max(8_000, sampleRate)
        self.channels = max(1, channels)
        self.chunkMaxFrames = Int64(max(8, chunkDurationSeconds) * self.sampleRate)
        self.openNextChunkLocked()
    }

    func setPaused(_ paused: Bool) {
        lock.lock()
        isPaused = paused
        lock.unlock()
    }

    private func openNextChunkLocked() {
        let idx = chunkCounter
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker_mtg_chunk_\(Int(Date().timeIntervalSince1970))_\(idx)_\(UUID().uuidString.prefix(6)).wav")
        try? FileManager.default.removeItem(at: url)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: channels,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]
        currentURL = url
        currentFrames = 0
        chunkStartSeconds = Int(totalSeconds.rounded(.down))
        currentFile = try? AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
    }

    struct CompletedChunk: Sendable {
        let chunkIndex: Int
        let startSeconds: Int
        let durationSeconds: Int
        let fileURL: URL
    }

    func append(_ buffer: AVAudioPCMBuffer) -> (shouldEmitMeter: Bool, completed: CompletedChunk?) {
        lock.lock()
        defer { lock.unlock() }

        guard !isPaused else { return (false, nil) }
        if currentFile == nil { openNextChunkLocked() }
        try? currentFile?.write(from: buffer)
        let frames = Int64(buffer.frameLength)
        currentFrames += frames
        totalSeconds += Double(frames) / sampleRate

        var completed: CompletedChunk?
        if currentFrames >= chunkMaxFrames, let url = currentURL {
            let dur = max(1, Int((Double(currentFrames) / sampleRate).rounded()))
            completed = CompletedChunk(
                chunkIndex: chunkCounter,
                startSeconds: chunkStartSeconds,
                durationSeconds: dur,
                fileURL: url
            )
            currentFile = nil
            currentURL = nil
            chunkCounter += 1
            openNextChunkLocked()
        }

        let now = ProcessInfo.processInfo.systemUptime
        let shouldEmit = (now - lastMeterUptime) >= Self.meterIntervalSeconds
        if shouldEmit { lastMeterUptime = now }
        return (shouldEmit, completed)
    }

    func flushFinal() -> CompletedChunk? {
        lock.lock()
        defer { lock.unlock() }
        currentFile = nil
        guard let url = currentURL, currentFrames > Int64(sampleRate * 0.6),
              FileManager.default.fileExists(atPath: url.path) else {
            if let url = currentURL { try? FileManager.default.removeItem(at: url) }
            currentURL = nil
            return nil
        }
        let dur = max(1, Int((Double(currentFrames) / sampleRate).rounded()))
        let done = CompletedChunk(
            chunkIndex: chunkCounter,
            startSeconds: chunkStartSeconds,
            durationSeconds: dur,
            fileURL: url
        )
        currentURL = nil
        currentFrames = 0
        chunkCounter += 1
        return done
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
    var elapsedSeconds = 0
    var waveformSamples: [Double] = Array(repeating: 0.08, count: 16)
    var statusMessage = "Ready to capture a multi-speaker meeting."
    var lastError: String?

    private var audioEngine: AVAudioEngine?
    private var tapWriter: MeetingRollingTapWriter?
    private var elapsedTimer: Timer?
    private var inFlightUploads: [Task<Void, Never>] = []

    var formattedElapsed: String {
        let mins = elapsedSeconds / 60
        let secs = elapsedSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    func startMeeting(title: String, model: MeekerAppModel) async {
        guard !isRecording, !isStarting else { return }
        isStarting = true
        lastError = nil
        finalizedReport = nil
        extractedActions = []
        elapsedSeconds = 0
        statusMessage = "Requesting microphone & opening meeting room..."

        defer { isStarting = false }

        let micGranted = await AVAudioApplication.requestRecordPermission()
        guard micGranted else {
            lastError = "Microphone access is required for Live Meeting Mode. Enable it in iOS Settings → Meeker."
            statusMessage = "Microphone permission needed."
            return
        }

        do {
            let started = try await model.startCloudMeetingSession(title: title.trimmingCharacters(in: .whitespacesAndNewlines))
            self.meeting = started
            try startAudioCapture(meetingId: started.id, model: model)
            isRecording = true
            isPaused = false
            statusMessage = "Recording & diarizing live in 25s rolling segments..."
            startTimer()
            MeekerHaptics.lightTap()
        } catch {
            lastError = error.localizedDescription
            statusMessage = "Could not start meeting."
            stopAudioInternal()
        }
    }

    func togglePause() {
        guard isRecording else { return }
        isPaused.toggle()
        tapWriter?.setPaused(isPaused)
        statusMessage = isPaused
            ? "Paused — tap Resume when discussion continues."
            : "Recording & diarizing live in 25s rolling segments..."
        MeekerHaptics.lightTap()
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
        isFinalizing = true
        lastError = nil
        statusMessage = "Flushing final audio segment..."
        stopTimer()

        let finalChunk = tapWriter?.flushFinal()
        stopAudioInternal()
        isRecording = false
        isPaused = false

        if let finalChunk {
            enqueueChunkUpload(finalChunk, meetingId: mtgId, model: model)
        }

        // Wait for any in-flight rolling uploads to finish before synthesizing minutes
        let pending = inFlightUploads
        for task in pending {
            await task.value
        }
        inFlightUploads.removeAll()

        statusMessage = "Synthesizing executive Meeting Minutes & Memory..."
        do {
            let result = try await model.finalizeCloudMeetingSession(meetingId: mtgId, title: titleOverride)
            self.meeting = result.meeting
            self.extractedActions = result.actionItems
            self.finalizedReport = result.report
            statusMessage = "Minutes saved! Export to Google Docs or Slides below."
            MeekerHaptics.actionApproved()
        } catch {
            lastError = error.localizedDescription
            statusMessage = "Could not finalize minutes."
        }
        isFinalizing = false
    }

    func cancelAndCleanup() {
        stopTimer()
        _ = tapWriter?.flushFinal().map { try? FileManager.default.removeItem(at: $0.fileURL) }
        stopAudioInternal()
        isRecording = false
        isPaused = false
        for t in inFlightUploads { t.cancel() }
        inFlightUploads.removeAll()
    }

    private func startTimer() {
        stopTimer()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isRecording, !self.isPaused else { return }
                self.elapsedSeconds += 1
            }
        }
    }

    private func stopTimer() {
        elapsedTimer?.invalidate()
        elapsedTimer = nil
    }

    private func startAudioCapture(meetingId: String, model: MeekerAppModel) throws {
        stopAudioInternal()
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
            chunkDurationSeconds: 25
        )
        self.tapWriter = writer

        Self.installRollingTap(
            on: inputNode,
            format: inputFormat,
            writer: writer,
            onMeter: { [weak self] rms in
                Task { @MainActor [weak self] in
                    guard let self, self.isRecording, !self.isPaused else { return }
                    self.waveformSamples.removeFirst()
                    self.waveformSamples.append(rms)
                }
            },
            onChunkReady: { [weak self] chunk in
                Task { @MainActor [weak self] in
                    guard let self else {
                        try? FileManager.default.removeItem(at: chunk.fileURL)
                        return
                    }
                    self.enqueueChunkUpload(chunk, meetingId: meetingId, model: model)
                }
            }
        )

        engine.prepare()
        try engine.start()
    }

    private func enqueueChunkUpload(
        _ chunk: MeetingRollingTapWriter.CompletedChunk,
        meetingId: String,
        model: MeekerAppModel
    ) {
        let task = Task { @MainActor [weak self] in
            guard let self else {
                try? FileManager.default.removeItem(at: chunk.fileURL)
                return
            }
            self.uploadingChunksCount += 1
            defer {
                self.uploadingChunksCount = max(0, self.uploadingChunksCount - 1)
                try? FileManager.default.removeItem(at: chunk.fileURL)
            }
            guard let rawData = try? Data(contentsOf: chunk.fileURL), rawData.count > 1200 else { return }
            let maxSpeakers = max(2, model.preferences.maxSpeakers)
            // Retry once if cellular/Wi-Fi blips mid-meeting
            for attempt in 0..<2 {
                do {
                    let resp = try await model.uploadCloudMeetingChunk(
                        meetingId: meetingId,
                        chunkIndex: chunk.chunkIndex,
                        startSeconds: chunk.startSeconds,
                        durationSeconds: chunk.durationSeconds,
                        audioData: rawData,
                        maxSpeakers: maxSpeakers
                    )
                    self.meeting = resp.meeting
                    if !resp.newActionItems.isEmpty {
                        for item in resp.newActionItems where !self.extractedActions.contains(where: { $0.id == item.id }) {
                            self.extractedActions.append(item)
                        }
                    }
                    self.lastError = nil
                    return
                } catch {
                    if attempt == 0 {
                        try? await Task.sleep(nanoseconds: 1_200_000_000)
                        continue
                    }
                    self.lastError = "Segment #\(chunk.chunkIndex + 1) sync issue: \(error.localizedDescription)"
                }
            }
        }
        inFlightUploads.append(task)
    }

    private func stopAudioInternal() {
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        tapWriter = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private nonisolated static func installRollingTap(
        on inputNode: AVAudioInputNode,
        format: AVAudioFormat,
        writer: MeetingRollingTapWriter,
        onMeter: @escaping @Sendable (Double) -> Void,
        onChunkReady: @escaping @Sendable (MeetingRollingTapWriter.CompletedChunk) -> Void
    ) {
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            let (emitMeter, completed) = writer.append(buffer)
            if emitMeter, let data = buffer.floatChannelData?[0] {
                let n = Int(buffer.frameLength)
                var sum: Float = 0
                for i in 0..<n { sum += data[i] * data[i] }
                let rms = min(1.0, max(0.06, Double(sqrt(sum / Float(max(1, n))) * 9.0)))
                onMeter(rms)
            }
            if let completed {
                onChunkReady(completed)
            }
        }
    }
}
