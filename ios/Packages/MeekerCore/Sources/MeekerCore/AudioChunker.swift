import Foundation

/// Safe RIFF/WAVE PCM chunker so long voice recordings stay well below Cloud Run's 15 MB JSON body ceiling
/// (accounting for ~33% base64 expansion) without truncating or corrupting WAV headers.
public enum AudioChunker {
    /// Default 6 MB raw WAV limit (~8 MB base64 JSON payload, comfortably under Express's 15 MB limit).
    public static let defaultMaxChunkBytes = 6 * 1024 * 1024
    /// Safe duration cap (50s) so 16 kHz HFP and 48 kHz recordings always stay under Cloud STT v1's 60s sync limit.
    public static let defaultMaxChunkDurationSeconds: Double = 50.0

    public struct WAVMetadata: Equatable, Sendable {
        public let formatChunkData: Data
        public let blockAlign: Int
        public let byteRate: Int
        public let dataOffset: Int
        public let dataSize: Int
    }

    public struct WAVFileChunkPlan: Equatable, Sendable {
        public let fileSize: UInt64
        public let metadata: WAVMetadata?
        public let alignedMaxPayload: Int
        public let chunkCount: Int
        public let usesStreamingChunks: Bool
    }

    private static let maxSupportedFormatChunkBytes = 64 * 1024
    private static let maxHeaderChunkIterations = 256

    /// Parses standard RIFF/WAVE chunks (`fmt ` and `data`) while skipping optional metadata chunks (`LIST`, `FLLR`, `JUNK`).
    public static func parseWAVMetadata(_ wav: Data) -> WAVMetadata? {
        guard wav.count >= 44 else { return nil }
        guard String(data: wav.subdata(in: 0..<4), encoding: .ascii) == "RIFF",
              String(data: wav.subdata(in: 8..<12), encoding: .ascii) == "WAVE" else {
            return nil
        }

        var offset = 12
        var fmtData: Data?
        var blockAlign = 2
        var byteRate = 0
        var dataOffset: Int?
        var dataSize: Int?

        while offset + 8 <= wav.count {
            let chunkID = String(data: wav.subdata(in: offset..<(offset + 4)), encoding: .ascii) ?? ""
            let rawSize = Int(readUInt32LE(wav, at: offset + 4))
            let payloadStart = offset + 8
            let payloadEnd = min(wav.count, payloadStart + rawSize)

            if chunkID == "fmt ", payloadEnd >= payloadStart + 16 {
                fmtData = wav.subdata(in: payloadStart..<payloadEnd)
                byteRate = Int(readUInt32LE(wav, at: payloadStart + 8))
                let align = Int(readUInt16LE(wav, at: payloadStart + 12))
                blockAlign = max(1, align)
            } else if chunkID == "data" {
                dataOffset = payloadStart
                dataSize = max(0, payloadEnd - payloadStart)
                break
            }

            // RIFF chunks are word-aligned (padded to even byte boundary).
            let paddedSize = rawSize + (rawSize % 2)
            let next = payloadStart + paddedSize
            if next <= offset { break }
            offset = next
        }

        guard let fmt = fmtData, let dOff = dataOffset, let dSize = dataSize, dSize > 0 else {
            return nil
        }
        return WAVMetadata(formatChunkData: fmt, blockAlign: blockAlign, byteRate: byteRate, dataOffset: dOff, dataSize: dSize)
    }

    /// Inspects RIFF/WAVE headers directly from disk via `FileHandle` without loading PCM audio into RAM.
    public static func parseWAVMetadata(at fileURL: URL) -> WAVMetadata? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        defer { try? handle.close() }

        guard let fileSize = try? handle.seekToEnd(),
              fileSize >= 44,
              fileSize <= UInt64(Int.max) else {
            return nil
        }

        do {
            try handle.seek(toOffset: 0)
        } catch {
            return nil
        }

        guard let riffHeader = readExact(from: handle, count: 12),
              String(data: riffHeader.subdata(in: 0..<4), encoding: .ascii) == "RIFF",
              String(data: riffHeader.subdata(in: 8..<12), encoding: .ascii) == "WAVE" else {
            return nil
        }

        var offset: UInt64 = 12
        var iterations = 0
        var fmtData: Data?
        var blockAlign = 2
        var byteRate = 0
        var dataOffset: Int?
        var dataSize: Int?

        while offset + 8 <= fileSize, iterations < maxHeaderChunkIterations {
            iterations += 1
            do {
                try handle.seek(toOffset: offset)
            } catch {
                return nil
            }
            guard let chunkHeader = readExact(from: handle, count: 8) else { break }
            let chunkID = String(data: chunkHeader.subdata(in: 0..<4), encoding: .ascii) ?? ""
            let rawSize = UInt64(readUInt32LE(chunkHeader, at: 4))
            let payloadStart = offset + 8
            let availableAfterStart = fileSize - payloadStart
            let boundedSize = min(rawSize, availableAfterStart)

            if chunkID == "fmt " {
                guard boundedSize >= 16, boundedSize <= UInt64(maxSupportedFormatChunkBytes) else {
                    return nil
                }
                guard let fmt = readExact(from: handle, count: Int(boundedSize)) else {
                    return nil
                }
                fmtData = fmt
                byteRate = Int(readUInt32LE(fmt, at: 8))
                let align = Int(readUInt16LE(fmt, at: 12))
                blockAlign = max(1, align)
            } else if chunkID == "data" {
                dataOffset = Int(payloadStart)
                dataSize = Int(boundedSize)
                break
            }

            // RIFF chunks are word-aligned (padded to even byte boundary) with overflow protection.
            let (paddedSize, padOverflow) = rawSize.addingReportingOverflow(rawSize & 1)
            if padOverflow { break }
            let (next, nextOverflow) = payloadStart.addingReportingOverflow(paddedSize)
            if nextOverflow || next <= offset || next > fileSize { break }
            offset = next
        }

        guard let fmt = fmtData, let dOff = dataOffset, let dSize = dataSize, dSize > 0 else {
            return nil
        }
        return WAVMetadata(formatChunkData: fmt, blockAlign: blockAlign, byteRate: byteRate, dataOffset: dOff, dataSize: dSize)
    }

    /// Plans sequential on-disk WAV chunk reads so long recordings stream ~6 MB at a time instead of
    /// double-buffering the whole WAV file in RAM.
    public static func planWAVFileChunks(
        at fileURL: URL,
        maxChunkBytes: Int = defaultMaxChunkBytes,
        maxDurationSeconds: Double? = defaultMaxChunkDurationSeconds
    ) -> WAVFileChunkPlan? {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else { return nil }
        let fileSize: UInt64
        do {
            fileSize = try handle.seekToEnd()
            try? handle.close()
        } catch {
            try? handle.close()
            return nil
        }
        guard fileSize > 0 else { return nil }

        if maxChunkBytes > 128,
           let meta = parseWAVMetadata(at: fileURL),
           let alignedMaxPayload = computeAlignedMaxPayload(
               meta: meta,
               maxChunkBytes: maxChunkBytes,
               maxDurationSeconds: maxDurationSeconds
           ),
           fileSize > UInt64(maxChunkBytes) || meta.dataSize > alignedMaxPayload {
            let chunkCount = (meta.dataSize + alignedMaxPayload - 1) / alignedMaxPayload
            return WAVFileChunkPlan(
                fileSize: fileSize,
                metadata: meta,
                alignedMaxPayload: alignedMaxPayload,
                chunkCount: chunkCount,
                usesStreamingChunks: true
            )
        }

        let passthroughLimit = maxChunkBytes > 128 ? maxChunkBytes : Int(clamping: fileSize)
        return WAVFileChunkPlan(
            fileSize: fileSize,
            metadata: nil,
            alignedMaxPayload: passthroughLimit,
            chunkCount: 1,
            usesStreamingChunks: false
        )
    }

    /// Reads and wraps a single standalone RIFF/WAVE chunk for `index` directly from disk.
    /// Returns `nil` only when `index` is out of bounds; throws `CocoaError` on I/O errors,
    /// unexpected truncation/short reads, or oversized non-streamable passthrough files.
    public static func readWAVChunk(
        at fileURL: URL,
        plan: WAVFileChunkPlan,
        index: Int
    ) throws -> Data? {
        guard index >= 0 && index < plan.chunkCount else { return nil }
        guard plan.usesStreamingChunks else {
            if plan.alignedMaxPayload > 0 && plan.fileSize > UInt64(plan.alignedMaxPayload) {
                throw CocoaError(.fileReadTooLarge)
            }
            return try Data(contentsOf: fileURL)
        }
        guard let meta = plan.metadata else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let cursor = index * plan.alignedMaxPayload
        guard cursor < meta.dataSize else { return nil }
        let take = min(plan.alignedMaxPayload, meta.dataSize - cursor)
        guard take > 0 else { return nil }

        let handle = try FileHandle(forReadingFrom: fileURL)
        defer { try? handle.close() }
        try handle.seek(toOffset: UInt64(meta.dataOffset + cursor))
        let slice = try readExactThrowing(from: handle, count: take)
        return buildWAV(fmtChunkData: meta.formatChunkData, pcmPayload: slice)
    }

    private static func computeAlignedMaxPayload(
        meta: WAVMetadata,
        maxChunkBytes: Int,
        maxDurationSeconds: Double?
    ) -> Int? {
        // Header size for each synthesized WAV chunk: "RIFF" (4) + size (4) + "WAVE" (4)
        // + "fmt " (4) + fmtSize (4) + fmtData (+pad) + "data" (4) + dataSize (4)
        let fmtPad = meta.formatChunkData.count % 2
        let headerSize = 12 + 8 + meta.formatChunkData.count + fmtPad + 8
        var rawMaxPayload = maxChunkBytes - headerSize
        if let maxDurationSeconds, maxDurationSeconds > 0, meta.byteRate > 0 {
            let rawLimit = Double(meta.byteRate) * maxDurationSeconds
            if rawLimit.isFinite && rawLimit < Double(rawMaxPayload) {
                let durationByteLimit = Int(rawLimit)
                if durationByteLimit >= meta.blockAlign {
                    rawMaxPayload = min(rawMaxPayload, durationByteLimit)
                }
            }
        }
        let alignedMaxPayload = (rawMaxPayload / meta.blockAlign) * meta.blockAlign
        guard alignedMaxPayload >= meta.blockAlign else { return nil }
        return alignedMaxPayload
    }

    private static func readExact(from handle: FileHandle, count: Int) -> Data? {
        try? readExactThrowing(from: handle, count: count)
    }

    private static func readExactThrowing(from handle: FileHandle, count: Int) throws -> Data {
        guard count > 0 else { return Data() }
        var buffer = Data()
        buffer.reserveCapacity(count)
        while buffer.count < count {
            guard let part = try handle.read(upToCount: count - buffer.count), !part.isEmpty else {
                throw CocoaError(.fileReadCorruptFile)
            }
            buffer.append(part)
        }
        return buffer
    }

    /// Splits an oversized PCM WAV buffer into valid standalone RIFF/WAVE chunks each <= `maxChunkBytes`
    /// and (when `byteRate > 0`) <= `maxDurationSeconds`.
    /// Returns `[wav]` untouched when already within limits or when format is non-WAV.
    public static func splitWAV(
        _ wav: Data,
        maxChunkBytes: Int = defaultMaxChunkBytes,
        maxDurationSeconds: Double? = defaultMaxChunkDurationSeconds
    ) -> [Data] {
        guard maxChunkBytes > 128 else { return [wav] }
        guard let meta = parseWAVMetadata(wav) else { return [wav] }
        guard let alignedMaxPayload = computeAlignedMaxPayload(
            meta: meta,
            maxChunkBytes: maxChunkBytes,
            maxDurationSeconds: maxDurationSeconds
        ) else {
            return [wav]
        }
        guard wav.count > maxChunkBytes || meta.dataSize > alignedMaxPayload else { return [wav] }

        var chunks: [Data] = []
        var cursor = 0
        while cursor < meta.dataSize {
            let take = min(alignedMaxPayload, meta.dataSize - cursor)
            let start = meta.dataOffset + cursor
            let slice = wav.subdata(in: start..<(start + take))
            chunks.append(buildWAV(fmtChunkData: meta.formatChunkData, pcmPayload: slice))
            cursor += take
        }
        return chunks
    }

    /// Builds a valid standalone RIFF/WAVE file from raw `fmt ` payload bytes and PCM sample bytes.
    public static func buildWAV(fmtChunkData: Data, pcmPayload: Data) -> Data {
        let fmtPad = fmtChunkData.count % 2
        let dataPad = pcmPayload.count % 2
        let riffBodySize = 4 + (8 + fmtChunkData.count + fmtPad) + (8 + pcmPayload.count + dataPad)

        var out = Data(capacity: 8 + riffBodySize)
        out.append(contentsOf: "RIFF".utf8)
        appendUInt32LE(&out, UInt32(riffBodySize))
        out.append(contentsOf: "WAVE".utf8)

        out.append(contentsOf: "fmt ".utf8)
        appendUInt32LE(&out, UInt32(fmtChunkData.count))
        out.append(fmtChunkData)
        if fmtPad == 1 { out.append(0) }

        out.append(contentsOf: "data".utf8)
        appendUInt32LE(&out, UInt32(pcmPayload.count))
        out.append(pcmPayload)
        if dataPad == 1 { out.append(0) }
        return out
    }

    /// Helper to synthesize a minimal valid 16-bit mono PCM WAV for tests & diagnostics.
    public static func makeSyntheticPCM16WAV(sampleRate: UInt32 = 16_000, pcmPayload: Data) -> Data {
        var fmt = Data(capacity: 16)
        appendUInt16LE(&fmt, 1) // PCM
        appendUInt16LE(&fmt, 1) // Mono
        appendUInt32LE(&fmt, sampleRate)
        appendUInt32LE(&fmt, sampleRate * 2) // byteRate
        appendUInt16LE(&fmt, 2) // blockAlign
        appendUInt16LE(&fmt, 16) // bitsPerSample
        return buildWAV(fmtChunkData: fmt, pcmPayload: pcmPayload)
    }

    private static func readUInt16LE(_ data: Data, at offset: Int) -> UInt16 {
        UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func appendUInt16LE(_ data: inout Data, _ value: UInt16) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
    }

    private static func appendUInt32LE(_ data: inout Data, _ value: UInt32) {
        data.append(UInt8(value & 0xFF))
        data.append(UInt8((value >> 8) & 0xFF))
        data.append(UInt8((value >> 16) & 0xFF))
        data.append(UInt8((value >> 24) & 0xFF))
    }
}

/// Result of attempting to upload a live meeting audio chunk with bounded backoff retries.
public enum MeetingChunkUploadOutcome: Equatable, Sendable {
    case succeeded
    case cancelled
    case failedRetriable(String)
}

/// File disposition for a completed meeting audio chunk WAV after an upload attempt finishes.
public enum MeetingChunkPostUploadDisposition: Equatable, Sendable {
    case deleteTempFile
    case retainForRetry
}

/// Pure, cancellation-aware retry and file-retention policy for rolling live meeting WAV chunks.
public enum MeetingChunkRetryPolicy {
    public static let defaultBackoffNanoseconds: [UInt64] = [
        1_000_000_000,
        2_500_000_000,
        5_000_000_000,
    ]

    public static func disposition(
        for outcome: MeetingChunkUploadOutcome,
        isTaskCancelled: Bool,
        isSessionActive: Bool
    ) -> MeetingChunkPostUploadDisposition {
        if isTaskCancelled || !isSessionActive {
            return .deleteTempFile
        }
        switch outcome {
        case .succeeded, .cancelled:
            return .deleteTempFile
        case .failedRetriable:
            return .retainForRetry
        }
    }

    public static func runWithRetries(
        isolation: isolated (any Actor)? = #isolation,
        maxAttempts: Int,
        backoffNanoseconds: [UInt64] = defaultBackoffNanoseconds,
        isCancelled: () -> Bool = { Task.isCancelled },
        sleep: (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) },
        attempt: () async throws -> Void
    ) async -> MeetingChunkUploadOutcome {
        let totalAttempts = max(1, maxAttempts)
        var lastErrorMessage = "Upload failed"
        for idx in 0..<totalAttempts {
            if isCancelled() {
                return .cancelled
            }
            do {
                try await attempt()
                return isCancelled() ? .cancelled : .succeeded
            } catch is CancellationError {
                return .cancelled
            } catch {
                if isCancelled() {
                    return .cancelled
                }
                lastErrorMessage = error.localizedDescription
                if idx + 1 < totalAttempts {
                    let wait = backoffNanoseconds.isEmpty
                        ? 0
                        : backoffNanoseconds[min(idx, backoffNanoseconds.count - 1)]
                    do {
                        try await sleep(wait)
                    } catch {
                        return .cancelled
                    }
                    if isCancelled() {
                        return .cancelled
                    }
                    continue
                }
            }
        }
        return isCancelled() ? .cancelled : .failedRetriable(lastErrorMessage)
    }
}
