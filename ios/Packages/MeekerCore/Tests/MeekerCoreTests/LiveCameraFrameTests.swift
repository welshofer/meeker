import CoreImage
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
}
