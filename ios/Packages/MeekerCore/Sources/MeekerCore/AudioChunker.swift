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

        // Header size for each synthesized WAV chunk: "RIFF" (4) + size (4) + "WAVE" (4)
        // + "fmt " (4) + fmtSize (4) + fmtData (+pad) + "data" (4) + dataSize (4)
        let fmtPad = meta.formatChunkData.count % 2
        let headerSize = 12 + 8 + meta.formatChunkData.count + fmtPad + 8
        var rawMaxPayload = maxChunkBytes - headerSize
        if let maxDurationSeconds, maxDurationSeconds > 0, meta.byteRate > 0 {
            let durationByteLimit = Int(Double(meta.byteRate) * maxDurationSeconds)
            if durationByteLimit >= meta.blockAlign {
                rawMaxPayload = min(rawMaxPayload, durationByteLimit)
            }
        }
        let alignedMaxPayload = (rawMaxPayload / meta.blockAlign) * meta.blockAlign
        guard alignedMaxPayload >= meta.blockAlign else { return [wav] }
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
