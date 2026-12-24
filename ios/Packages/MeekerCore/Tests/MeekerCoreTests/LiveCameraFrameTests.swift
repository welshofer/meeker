import CoreImage
import CoreVideo
import Foundation
import MeekerCore
import Testing

struct LiveCameraFrameTests {
    @Test func rotatesSensorPixelsBeforeMirroring() {
        // Older macOS software renderers can return an empty A8 bitmap.
        // Use black RGBA pixels and compare alpha so color management is irrelevant.
        let samples = (1...6).flatMap { index -> [UInt8] in [0, 0, 0, UInt8(index * 32)] }
        let sensor = CIImage(
            bitmapData: Data(samples), bytesPerRow: 3 * 4,
            size: CGSize(width: 3, height: 2), format: .RGBA8, colorSpace: nil
        )
        let context = CIContext(options: [.useSoftwareRenderer: true])
        let cases: [(CGFloat, Bool, Int, [UInt8])] = [
            (0,   false, 3, [1, 2, 3, 4, 5, 6]),
            (90,  false, 2, [4, 1, 5, 2, 6, 3]),
            (180, false, 3, [6, 5, 4, 3, 2, 1]),
            (270, false, 2, [3, 6, 2, 5, 1, 4]),
            (0,   true,  3, [3, 2, 1, 6, 5, 4]),
            (90,  true,  2, [1, 4, 2, 5, 3, 6]),
            (180, true,  3, [4, 5, 6, 1, 2, 3]),
            (270, true,  2, [6, 3, 5, 2, 4, 1]),
        ]
        for (angle, mirrored, width, expected) in cases {
            let frame = LiveCameraFrame.oriented(sensor, rotationAngle: angle, mirrored: mirrored)
            let bounds = CGRect(x: 0, y: 0, width: width, height: expected.count / width)
            #expect(frame.extent == bounds)
            var pixels = [UInt8](repeating: 0, count: expected.count * 4)
            pixels.withUnsafeMutableBytes { buffer in
                context.render(frame, toBitmap: buffer.baseAddress!, rowBytes: width * 4,
                               bounds: bounds, format: .RGBA8, colorSpace: nil)
            }
            let alpha = stride(from: 3, to: pixels.count, by: 4).map { pixels[$0] }
            #expect(alpha == expected.map { $0 * 32 }, "angle \(angle), mirrored \(mirrored)")
        }
    }

    @Test func preferredPixelFormatPrioritizesBiPlanarYUV420fAndRendersNativeYUVBuffer() throws {
        // Positive priority: 420f > 420v > 32BGRA
        #expect(
            LiveCameraCapturePolicy.preferredPixelFormat(from: [
                kCVPixelFormatType_32BGRA,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
                kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            ]) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        )
        #expect(
            LiveCameraCapturePolicy.preferredPixelFormat(from: [
                kCVPixelFormatType_32BGRA,
                kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            ]) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        )
        #expect(
            LiveCameraCapturePolicy.preferredPixelFormat(from: []) == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        )
        // Negative controls: falls back to 32BGRA when bi-planar YUV is unavailable
        #expect(
            LiveCameraCapturePolicy.preferredPixelFormat(from: [kCVPixelFormatType_32BGRA]) == kCVPixelFormatType_32BGRA
        )

        // End-to-end CoreVideo 420f bi-planar pixel buffer renders cleanly through LiveCameraFrame.oriented
        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            16,
            8,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            nil,
            &pixelBuffer
        )
        #expect(status == kCVReturnSuccess)
        let buffer = try #require(pixelBuffer)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        if let yBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 0) {
            memset(yBase, 200, CVPixelBufferGetBytesPerRowOfPlane(buffer, 0) * CVPixelBufferGetHeightOfPlane(buffer, 0))
        }
        if let uvBase = CVPixelBufferGetBaseAddressOfPlane(buffer, 1) {
            memset(uvBase, 128, CVPixelBufferGetBytesPerRowOfPlane(buffer, 1) * CVPixelBufferGetHeightOfPlane(buffer, 1))
        }

        let oriented = LiveCameraFrame.oriented(CIImage(cvPixelBuffer: buffer), rotationAngle: 90, mirrored: true)
        #expect(oriented.extent.width == 8 && oriented.extent.height == 16)
        let context = CIContext(options: [.useSoftwareRenderer: true])
        let cgImage = context.createCGImage(oriented, from: oriented.extent)
        #expect(cgImage != nil)
        #expect(cgImage?.width == 8 && cgImage?.height == 16)
    }

    @Test func recoveryPolicyDefersBackgroundErrorsAppliesExponentialBackoffAndResetsAfterWindow() {
        var policy = LiveCameraRecoveryPolicy(
            maxConsecutiveRetries: 3,
            resetWindowSeconds: 15,
            baseBackoffMilliseconds: 250
        )

        // Background errors never burn retries and mark foreground recovery pending.
        let bg1 = policy.recordRuntimeError(at: 100, isForegroundActive: false)
        let bg2 = policy.recordRuntimeError(at: 101, isForegroundActive: false)
        #expect(bg1 == .deferUntilForeground)
        #expect(bg2 == .deferUntilForeground)
        #expect(policy.consecutiveRetries == 0)
        #expect(policy.pendingForegroundRecovery)
        let consumed1 = policy.consumeForegroundRecovery()
        let consumed2 = policy.consumeForegroundRecovery()
        #expect(consumed1)
        #expect(!consumed2)

        // Foreground errors apply bounded exponential backoff (250, 500, 1000ms), then exhaust.
        let fg1 = policy.recordRuntimeError(at: 200, isForegroundActive: true)
        let fg2 = policy.recordRuntimeError(at: 202, isForegroundActive: true)
        let fg3 = policy.recordRuntimeError(at: 205, isForegroundActive: true)
        let fg4 = policy.recordRuntimeError(at: 208, isForegroundActive: true)
        #expect(fg1 == .retryAfterMilliseconds(250))
        #expect(fg2 == .retryAfterMilliseconds(500))
        #expect(fg3 == .retryAfterMilliseconds(1000))
        #expect(fg4 == .exhausted)

        // Negative control: after >15s of stability, retry counter resets cleanly.
        let afterWindow = policy.recordRuntimeError(at: 230, isForegroundActive: true)
        #expect(afterWindow == .retryAfterMilliseconds(250))
        #expect(policy.consecutiveRetries == 1)

        // Explicit manual reset clears pending recovery & retry count.
        policy.deferRecoveryUntilForeground()
        policy.reset()
        #expect(policy.consecutiveRetries == 0)
        let consumedAfterReset = policy.consumeForegroundRecovery()
        #expect(!consumedAfterReset)
    }
}
