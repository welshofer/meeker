import Foundation

/// Pure PCM16 / WAV codec utilities shared between Gemini 4 Live (16kHz in / 24kHz out)
/// and Gemini 3.8 Flash TTS audio playback.
public enum PCM16AudioCodec {
    /// Converts normalized [-1.0, 1.0] Float32 audio samples into signed 16-bit little-endian PCM bytes.
    public static func encodeFloat32ToPCM16(_ samples: [Float]) -> Data {
        var data = Data(capacity: samples.count * 2)
        for sample in samples {
            let clamped = max(-1.0, min(1.0, sample))
            let scaled = clamped < 0 ? clamped * 32768.0 : clamped * 32767.0
            var int16 = Int16(max(-32768.0, min(32767.0, scaled.rounded()))).littleEndian
            withUnsafeBytes(of: &int16) { data.append(contentsOf: $0) }
        }
        return data
    }

    /// Converts signed 16-bit little-endian PCM bytes into normalized [-1.0, 1.0] Float32 samples.
    public static func decodePCM16ToFloat32(_ data: Data) -> [Float] {
        let count = data.count / 2
        guard count > 0 else { return [] }
        var out = [Float](repeating: 0, count: count)
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            for i in 0..<count {
                let lo = UInt16(base.load(fromByteOffset: i * 2, as: UInt8.self))
                let hi = UInt16(base.load(fromByteOffset: i * 2 + 1, as: UInt8.self))
                let int16 = Int16(bitPattern: lo | (hi << 8))
                out[i] = Float(int16) / 32768.0
            }
        }
        return out
    }

    /// Computes normalized RMS energy [0.0, 1.0] from signed 16-bit PCM bytes for live orb visualization.
    public static func rmsLevel(pcm16 data: Data) -> Double {
        let samples = decodePCM16ToFloat32(data)
        guard !samples.isEmpty else { return 0 }
        var sumSq: Double = 0
        for s in samples {
            let d = Double(s)
            sumSq += d * d
        }
        let rms = sqrt(sumSq / Double(samples.count))
        return min(1.0, max(0.0, rms * 3.2))
    }

    /// Returns true if bytes already begin with a standard RIFF....WAVE header.
    public static func isWAVContainer(_ data: Data) -> Bool {
        guard data.count >= 12 else { return false }
        let riff = data.prefix(4)
        let wave = data.subdata(in: 8..<12)
        return riff == Data("RIFF".utf8) && wave == Data("WAVE".utf8)
    }

    /// Wraps raw signed 16-bit little-endian PCM bytes into a valid 44-byte RIFF/WAV container
    /// (passing through unchanged if already a WAV container).
    public static func ensureWAVContainer(_ data: Data, sampleRate: UInt32 = 24_000, channels: UInt16 = 1) -> Data {
        if isWAVContainer(data) { return data }
        let bitsPerSample: UInt16 = 16
        let byteRate: UInt32 = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign: UInt16 = channels * (bitsPerSample / 8)
        let dataSize = UInt32(min(Int(UInt32.max - 36), data.count))
        let chunkSize = 36 &+ dataSize

        var wav = Data(capacity: 44 + data.count)
        wav.append(contentsOf: "RIFF".utf8)
        appendLE(&wav, chunkSize)
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendLE(&wav, UInt32(16))       // PCM subchunk size
        appendLE(&wav, UInt16(1))        // AudioFormat = 1 (PCM)
        appendLE(&wav, channels)
        appendLE(&wav, sampleRate)
        appendLE(&wav, byteRate)
        appendLE(&wav, blockAlign)
        appendLE(&wav, bitsPerSample)
        wav.append(contentsOf: "data".utf8)
        appendLE(&wav, dataSize)
        wav.append(data)
        return wav
    }

    private static func appendLE<T: FixedWidthInteger>(_ data: inout Data, _ value: T) {
        var le = value.littleEndian
        withUnsafeBytes(of: &le) { data.append(contentsOf: $0) }
    }
}
