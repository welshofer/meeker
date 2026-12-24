import Foundation
import Testing
@testable import MeekerCore

@Suite("AudioChunkerStreamingTests")
struct AudioChunkerStreamingTests {
    private func makeWAVWithOddListMetadata(sampleRate: UInt32, pcm: Data) -> Data {
        var fmt = Data()
        fmt.append(contentsOf: [1, 0]) // PCM
        fmt.append(contentsOf: [1, 0]) // Mono
        var sr = sampleRate.littleEndian
        fmt.append(Data(bytes: &sr, count: 4))
        var br = (sampleRate * 2).littleEndian
        fmt.append(Data(bytes: &br, count: 4))
        fmt.append(contentsOf: [2, 0]) // blockAlign
        fmt.append(contentsOf: [16, 0]) // bitsPerSample

        let listPayload = Data("odd15byteslabel".utf8) // 15 bytes -> requires 1-byte RIFF word pad
        let listPad = listPayload.count % 2
        let dataPad = pcm.count % 2
        let riffBodySize = 4 + (8 + listPayload.count + listPad) + (8 + fmt.count) + (8 + pcm.count + dataPad)

        var out = Data()
        out.append(contentsOf: "RIFF".utf8)
        var riffLE = UInt32(riffBodySize).littleEndian
        out.append(Data(bytes: &riffLE, count: 4))
        out.append(contentsOf: "WAVE".utf8)

        out.append(contentsOf: "LIST".utf8)
        var listLE = UInt32(listPayload.count).littleEndian
        out.append(Data(bytes: &listLE, count: 4))
        out.append(listPayload)
        if listPad == 1 { out.append(0) }

        out.append(contentsOf: "fmt ".utf8)
        var fmtLE = UInt32(fmt.count).littleEndian
        out.append(Data(bytes: &fmtLE, count: 4))
        out.append(fmt)

        out.append(contentsOf: "data".utf8)
        var dataLE = UInt32(pcm.count).littleEndian
        out.append(Data(bytes: &dataLE, count: 4))
        out.append(pcm)
        if dataPad == 1 { out.append(0) }
        return out
    }

    @Test("Streaming FileHandle WAV chunks match in-memory splitWAV byte-for-byte including odd-padded LIST metadata")
    func streamingChunksMatchSplitWAVByteForByte() throws {
        let pcmCount = 32_000 * 3 // 3 seconds at 16 kHz mono 16-bit
        var pcm = Data(count: pcmCount)
        pcm.withUnsafeMutableBytes { raw in
            for i in 0..<pcmCount {
                raw[i] = UInt8(truncatingIfNeeded: (i &* 37) &+ 11)
            }
        }
        let wav = makeWAVWithOddListMetadata(sampleRate: 16_000, pcm: pcm)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-stream-parity-\(UUID().uuidString).wav")
        try wav.write(to: url, options: [.atomic])
        defer { try? FileManager.default.removeItem(at: url) }

        let expectedChunks = AudioChunker.splitWAV(wav, maxChunkBytes: 40_000, maxDurationSeconds: 1.0)
        let plan = try #require(AudioChunker.planWAVFileChunks(at: url, maxChunkBytes: 40_000, maxDurationSeconds: 1.0))
        #expect(plan.usesStreamingChunks)
        #expect(plan.chunkCount == expectedChunks.count)
        #expect(plan.chunkCount == 3)

        var reassembledPCM = Data()
        for idx in 0..<plan.chunkCount {
            let chunk = try #require(try AudioChunker.readWAVChunk(at: url, plan: plan, index: idx))
            #expect(chunk == expectedChunks[idx])
            #expect(chunk.count <= 40_000)
            let meta = try #require(AudioChunker.parseWAVMetadata(chunk))
            #expect(meta.dataSize % meta.blockAlign == 0)
            reassembledPCM.append(chunk.subdata(in: meta.dataOffset..<(meta.dataOffset + meta.dataSize)))
        }
        #expect(reassembledPCM == pcm)

        // Out-of-bounds indices return nil safely.
        #expect(try AudioChunker.readWAVChunk(at: url, plan: plan, index: -1) == nil)
        #expect(try AudioChunker.readWAVChunk(at: url, plan: plan, index: plan.chunkCount) == nil)
    }

    @Test("Large 15 MB 48 kHz mono WAV streams under 6 MB and 50s caps without whole-file splitting")
    func largeRecordingStreamsWithinByteAndDurationCaps() throws {
        // 48 kHz * 2 bytes/sample = 96_000 bytes/sec; 160 seconds = 15.36 MB (~4 chunks at 50s cap = 4.8 MB each)
        let pcmCount = 96_000 * 160
        let pcm = Data(repeating: 0x2A, count: pcmCount)
        let wav = AudioChunker.makeSyntheticPCM16WAV(sampleRate: 48_000, pcmPayload: pcm)

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-stream-large-\(UUID().uuidString).wav")
        try wav.write(to: url, options: [.atomic])
        defer { try? FileManager.default.removeItem(at: url) }

        let plan = try #require(AudioChunker.planWAVFileChunks(at: url))
        #expect(plan.usesStreamingChunks)
        #expect(plan.chunkCount == 4)

        var totalPCMBytes = 0
        for idx in 0..<plan.chunkCount {
            let chunk = try #require(try AudioChunker.readWAVChunk(at: url, plan: plan, index: idx))
            #expect(chunk.count <= AudioChunker.defaultMaxChunkBytes)
            let meta = try #require(AudioChunker.parseWAVMetadata(chunk))
            #expect(meta.dataSize <= Int(Double(meta.byteRate) * AudioChunker.defaultMaxChunkDurationSeconds))
            #expect(meta.dataSize % meta.blockAlign == 0)
            totalPCMBytes += meta.dataSize
        }
        #expect(totalPCMBytes == pcmCount)
    }

    @Test("Negative controls: small WAV, non-WAV, truncated file, and malformed huge fmt header fail safely")
    func negativeControlsHandleSmallCorruptAndNonWAVSafely() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("meeker-stream-neg-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }

        // 1. Small WAV passes through as single non-streaming chunk matching original bytes.
        let smallWAV = AudioChunker.makeSyntheticPCM16WAV(sampleRate: 16_000, pcmPayload: Data(repeating: 7, count: 4000))
        let smallURL = dir.appendingPathComponent("small.wav")
        try smallWAV.write(to: smallURL)
        let smallPlan = try #require(AudioChunker.planWAVFileChunks(at: smallURL))
        #expect(!smallPlan.usesStreamingChunks)
        #expect(smallPlan.chunkCount == 1)
        #expect(try AudioChunker.readWAVChunk(at: smallURL, plan: smallPlan, index: 0) == smallWAV)

        // 2. Non-WAV file yields passthrough single chunk (parseWAVMetadata returns nil).
        let nonWAV = Data("not a riff wave payload at all".utf8)
        let nonWAVURL = dir.appendingPathComponent("raw.bin")
        try nonWAV.write(to: nonWAVURL)
        #expect(AudioChunker.parseWAVMetadata(at: nonWAVURL) == nil)
        let nonWAVPlan = try #require(AudioChunker.planWAVFileChunks(at: nonWAVURL))
        #expect(!nonWAVPlan.usesStreamingChunks)
        #expect(try AudioChunker.readWAVChunk(at: nonWAVURL, plan: nonWAVPlan, index: 0) == nonWAV)

        // 3. Truncated < 44-byte WAV returns nil metadata without crashing.
        let truncURL = dir.appendingPathComponent("trunc.wav")
        try Data("RIFF\u{10}\u{00}\u{00}\u{00}WAVE".utf8).write(to: truncURL)
        #expect(AudioChunker.parseWAVMetadata(at: truncURL) == nil)

        // 4. Malformed WAV with huge fmt chunk size (> 64 KiB) is rejected safely without OOM.
        var badFmt = Data()
        badFmt.append(contentsOf: "RIFF".utf8)
        badFmt.append(contentsOf: [0xFF, 0xFF, 0xFF, 0x7F])
        badFmt.append(contentsOf: "WAVE".utf8)
        badFmt.append(contentsOf: "fmt ".utf8)
        badFmt.append(contentsOf: [0x00, 0x00, 0x10, 0x00]) // 1 MiB fmt chunk claim
        badFmt.append(Data(repeating: 0, count: 128 * 1024))
        let badFmtURL = dir.appendingPathComponent("badfmt.wav")
        try badFmt.write(to: badFmtURL)
        #expect(AudioChunker.parseWAVMetadata(at: badFmtURL) == nil)

        // 5. Missing file returns nil.
        #expect(AudioChunker.planWAVFileChunks(at: dir.appendingPathComponent("missing.wav")) == nil)

        // 6. Oversized non-WAV / bad-fmt file exceeding maxChunkBytes throws .fileReadTooLarge without loading into RAM.
        let oversizedNonWAV = Data(repeating: 0x55, count: 4096)
        let oversizedURL = dir.appendingPathComponent("oversized.bin")
        try oversizedNonWAV.write(to: oversizedURL)
        let oversizedPlan = try #require(AudioChunker.planWAVFileChunks(at: oversizedURL, maxChunkBytes: 1024))
        #expect(!oversizedPlan.usesStreamingChunks)
        do {
            _ = try AudioChunker.readWAVChunk(at: oversizedURL, plan: oversizedPlan, index: 0)
            Issue.record("Expected CocoaError.fileReadTooLarge for oversized non-streamable passthrough file")
        } catch let error as CocoaError {
            #expect(error.code == .fileReadTooLarge)
        }

        // 7. File truncated mid-stream after planning throws .fileReadCorruptFile instead of returning nil.
        let multiWAV = AudioChunker.makeSyntheticPCM16WAV(sampleRate: 16_000, pcmPayload: Data(repeating: 3, count: 64_000))
        let truncMidURL = dir.appendingPathComponent("trunc-mid.wav")
        try multiWAV.write(to: truncMidURL)
        let truncPlan = try #require(AudioChunker.planWAVFileChunks(at: truncMidURL, maxChunkBytes: 20_000, maxDurationSeconds: 1.0))
        #expect(truncPlan.usesStreamingChunks)
        #expect(truncPlan.chunkCount >= 2)
        try Data(multiWAV.prefix(1000)).write(to: truncMidURL, options: [.atomic])
        do {
            _ = try AudioChunker.readWAVChunk(at: truncMidURL, plan: truncPlan, index: 1)
            Issue.record("Expected CocoaError.fileReadCorruptFile when planned WAV is truncated mid-stream")
        } catch let error as CocoaError {
            #expect(error.code == .fileReadCorruptFile)
        }
    }
}
