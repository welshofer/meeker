import Foundation
import Testing
#if canImport(CoreGraphics) && canImport(ImageIO) && canImport(UniformTypeIdentifiers)
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
#endif
@testable import MeekerCore

@Suite("ThumbnailDecodePolicyTests")
struct ThumbnailDecodePolicyTests {
    #if canImport(CoreGraphics) && canImport(ImageIO) && canImport(UniformTypeIdentifiers)
    private static func makePNG(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ))
        ctx.setFillColor(red: 0.9, green: 0.45, blue: 0.15, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try #require(ctx.makeImage())

        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, cgImage, nil)
        #expect(CGImageDestinationFinalize(dest))
        return out as Data
    }

    @Test("ImageIO downsamples 2000x2800 PNG to <= 600px preserving aspect ratio and avoids 22.4 MB bitmap bloat")
    func downsamplesOversizedInfographicPNG() throws {
        let png = try Self.makePNG(width: 2000, height: 2800)
        let cg = try #require(ThumbnailDecodePolicy.downsampledCGImage(
            data: png,
            maxPixelDimension: ThumbnailDecodePolicy.shelfCardMaxPixelDimension
        ))
        #expect(cg.height == 600)
        #expect(cg.width >= 428 && cg.width <= 430)
        let decodedBytes = cg.width * cg.height * 4
        let fullResBytes = 2000 * 2800 * 4
        #expect(decodedBytes * 20 < fullResBytes)
    }

    @Test("Negative control: small 300x200 PNG preserves exact native dimensions without upscaling")
    func preservesNativeSizeForSmallImages() throws {
        let png = try Self.makePNG(width: 300, height: 200)
        let cg = try #require(ThumbnailDecodePolicy.downsampledCGImage(
            data: png,
            maxPixelDimension: ThumbnailDecodePolicy.shelfCardMaxPixelDimension
        ))
        #expect(cg.width == 300)
        #expect(cg.height == 200)
    }

    @Test("Negative control: invalid image bytes or non-positive maxPixelDimension return nil safely")
    func rejectsInvalidBytesAndBounds() throws {
        let valid = try Self.makePNG(width: 64, height: 64)
        #expect(ThumbnailDecodePolicy.downsampledCGImage(data: Data(), maxPixelDimension: 600) == nil)
        #expect(ThumbnailDecodePolicy.downsampledCGImage(data: Data("not-an-image".utf8), maxPixelDimension: 600) == nil)
        #expect(ThumbnailDecodePolicy.downsampledCGImage(data: valid, maxPixelDimension: 0) == nil)
        #expect(ThumbnailDecodePolicy.downsampledCGImage(data: valid, maxPixelDimension: .nan) == nil)
    }
    @Test("EXIF orientation 6 (90 deg CW) swaps output dimensions and clamps extreme Double pixel bounds safely")
    func respectsEXIFOrientationAndClampsExtremePixelBounds() throws {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let ctx = try #require(CGContext(
            data: nil,
            width: 1200,
            height: 600,
            bitsPerComponent: 8,
            bytesPerRow: 1200 * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: 1200, height: 600))
        let rawCG = try #require(ctx.makeImage())

        let out = NSMutableData()
        let dest = try #require(CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil))
        let props: [CFString: Any] = [kCGImagePropertyOrientation: 6] // 90 deg CW: 1200x600 -> 600x1200
        CGImageDestinationAddImage(dest, rawCG, props as CFDictionary)
        #expect(CGImageDestinationFinalize(dest))

        let rotated = try #require(ThumbnailDecodePolicy.downsampledCGImage(
            data: out as Data,
            maxPixelDimension: 400
        ))
        #expect(rotated.height == 400)
        #expect(rotated.width == 200)

        // Extreme finite Double bound must not trap Int conversion and must not upscale small source.
        let smallPNG = try Self.makePNG(width: 80, height: 40)
        let bounded = try #require(ThumbnailDecodePolicy.downsampledCGImage(
            data: smallPNG,
            maxPixelDimension: Double.greatestFiniteMagnitude
        ))
        #expect(bounded.width == 80 && bounded.height == 40)
        let key = ThumbnailDecodePolicy.cacheKey(
            namespace: "extreme",
            id: "img",
            maxPixelDimension: Double.greatestFiniteMagnitude,
            payload: smallPNG
        )
        #expect(key.contains("::px\(Int32.max)::"))
    }
    #endif

    @Test("Content-fingerprinted cache keys stay deterministic for identical payloads and invalidate on single-byte mutation")
    func cacheKeyFingerprintsContentAndSize() {
        let base = Data(repeating: 0x41, count: 4096)
        var mutated = base
        mutated[2048] = 0x42

        let k1 = ThumbnailDecodePolicy.cacheKey(namespace: "infographic-thumb", id: "rep1::a1", maxPixelDimension: 600, payload: base)
        let k2 = ThumbnailDecodePolicy.cacheKey(namespace: "infographic-thumb", id: "rep1::a1", maxPixelDimension: 600, payload: base)
        let kMut = ThumbnailDecodePolicy.cacheKey(namespace: "infographic-thumb", id: "rep1::a1", maxPixelDimension: 600, payload: mutated)
        let kLarge = ThumbnailDecodePolicy.cacheKey(namespace: "infographic-thumb", id: "rep1::a1", maxPixelDimension: 1600, payload: base)

        #expect(k1 == k2)
        #expect(k1 != kMut, "Regenerated asset bytes under same ID must invalidate cached bitmap")
        #expect(k1 != kLarge, "Different target pixel budgets must not collide in DecodedImageCache")
    }
}
