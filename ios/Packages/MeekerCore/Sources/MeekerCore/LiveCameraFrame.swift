import CoreImage
import CoreVideo
import Foundation

public enum LiveCameraFrame {
    /// Applies AVFoundation's clockwise capture angle to a native sensor frame.
    /// Mirror in the upright image's coordinates so the front camera always flips left to right.
    public static func oriented(_ image: CIImage, rotationAngle: CGFloat, mirrored: Bool) -> CIImage {
        let upright = switch rotationAngle {
        case 90: image.oriented(.right)
        case 180: image.oriented(.down)
        case 270: image.oriented(.left)
        default: image
        }
        return mirrored ? upright.oriented(.upMirrored) : upright
    }
}

/// Pure pixel-format selection and foreground-gated runtime-error recovery policy
/// for `LiveCameraCaptureBridge`.
public enum LiveCameraCapturePolicy {
    /// Prefers native bi-planar 4:2:0 full-range YUV (`420f`, ~2.6x smaller CVPixelBuffers and zero
    /// wasted 32BGRA ISP conversions on discarded frames), falling back to video-range YUV (`420v`)
    /// and finally `32BGRA` only if the device does not advertise bi-planar YUV.
    public static func preferredPixelFormat(from available: [OSType]) -> OSType {
        let preferred: [OSType] = [
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_32BGRA,
        ]
        guard !available.isEmpty else {
            return kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
        }
        for candidate in preferred where available.contains(candidate) {
            return candidate
        }
        return available[0]
    }
}

public struct LiveCameraRecoveryPolicy: Equatable, Sendable {
    public enum Decision: Equatable, Sendable {
        case deferUntilForeground
        case retryAfterMilliseconds(Int)
        case exhausted
    }

    public let maxConsecutiveRetries: Int
    public let resetWindowSeconds: TimeInterval
    public let baseBackoffMilliseconds: Int
    public private(set) var consecutiveRetries: Int = 0
    public private(set) var lastErrorUptime: TimeInterval?
    public private(set) var pendingForegroundRecovery: Bool = false

    public init(
        maxConsecutiveRetries: Int = 3,
        resetWindowSeconds: TimeInterval = 15,
        baseBackoffMilliseconds: Int = 250
    ) {
        self.maxConsecutiveRetries = max(1, maxConsecutiveRetries)
        self.resetWindowSeconds = max(1, resetWindowSeconds)
        self.baseBackoffMilliseconds = max(50, baseBackoffMilliseconds)
    }

    public mutating func recordRuntimeError(
        at uptime: TimeInterval,
        isForegroundActive: Bool
    ) -> Decision {
        guard isForegroundActive else {
            pendingForegroundRecovery = true
            return .deferUntilForeground
        }
        if let last = lastErrorUptime, uptime - last > resetWindowSeconds {
            consecutiveRetries = 0
        }
        lastErrorUptime = uptime
        consecutiveRetries += 1
        guard consecutiveRetries <= maxConsecutiveRetries else {
            pendingForegroundRecovery = false
            return .exhausted
        }
        pendingForegroundRecovery = false
        let shift = min(consecutiveRetries - 1, 6)
        return .retryAfterMilliseconds(baseBackoffMilliseconds * (1 << shift))
    }

    public mutating func deferRecoveryUntilForeground() {
        pendingForegroundRecovery = true
    }

    public mutating func consumeForegroundRecovery() -> Bool {
        guard pendingForegroundRecovery else { return false }
        pendingForegroundRecovery = false
        return true
    }

    public mutating func reset() {
        consecutiveRetries = 0
        lastErrorUptime = nil
        pendingForegroundRecovery = false
    }
}
