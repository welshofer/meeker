import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A local, ordered set of image pages. Originals and source metadata stay out of the PDF.
public enum PageDocument {
    public static let limit = 25
    public static let longEdge = 1800

    public enum Failure: Error, Equatable {
        case unreadable, pageCount, tooLarge, rendering
    }

    public struct Page: Identifiable, Sendable {
        public let id = UUID()
        public let jpeg: Data
        public let preview: Data

        /// Read the picker's temporary file before the transfer callback returns.
        public init(photo: URL) throws {
            try Task.checkCancellation()
            guard photo.isFileURL,
                  let size = try photo.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                  size > 0, size <= 64 * 1024 * 1024 else { throw Failure.tooLarge }
            guard let source = CGImageSourceCreateWithURL(photo as CFURL, nil),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = properties[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties[kCGImagePropertyPixelHeight] as? Int,
                  (1...32_768).contains(width), (1...32_768).contains(height),
                  width * height <= 100_000_000,
                  let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: longEdge
                  ] as CFDictionary) else { throw Failure.unreadable }
            try self.init(pixels: image)
        }

        /// Expects upright pixels. Flatten transparency onto paper and discard original metadata.
        public init(pixels: CGImage) throws {
            try Task.checkCancellation()
            let page = try Self.render(pixels, maxEdge: longEdge)
            let encoded = try Self.encode(page, quality: 0.86)
            guard encoded.count <= 2 * 1024 * 1024 else { throw Failure.tooLarge }
            jpeg = encoded
            preview = try Self.encode(Self.render(page, maxEdge: 240), quality: 0.76)
        }

        private static func render(_ image: CGImage, maxEdge: Int) throws -> CGImage {
            let scale = min(1, CGFloat(maxEdge) / CGFloat(max(image.width, image.height)))
            let width = max(1, Int((CGFloat(image.width) * scale).rounded()))
            let height = max(1, Int((CGFloat(image.height) * scale).rounded()))
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            guard let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
            ) else { throw Failure.rendering }
            context.setFillColor(gray: 1, alpha: 1)
            context.fill(bounds)
            context.interpolationQuality = .high
            context.draw(image, in: bounds)
            guard let result = context.makeImage() else { throw Failure.rendering }
            return result
        }

        private static func encode(_ image: CGImage, quality: CGFloat) throws -> Data {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                output, UTType.jpeg.identifier as CFString, 1, nil
            ) else { throw Failure.rendering }
            CGImageDestinationAddImage(destination, image, [
                kCGImageDestinationLossyCompressionQuality: quality
            ] as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { throw Failure.rendering }
            return output as Data
        }
    }

    public static func pdf(_ pages: [Page]) throws -> Data {
        try Task.checkCancellation()
        guard (1...limit).contains(pages.count) else { throw Failure.pageCount }
        let output = NSMutableData()
        var sheet = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let sink = CGDataConsumer(data: output),
              let context = CGContext(consumer: sink, mediaBox: &sheet, nil) else { throw Failure.rendering }
        for page in pages {
            try Task.checkCancellation()
            guard let provider = CGDataProvider(data: page.jpeg as CFData),
                  let image = CGImage(
                    jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
                  ) else { throw Failure.unreadable }
            let width = CGFloat(image.width), height = CGFloat(image.height)
            var paper = width > height ? CGRect(x: 0, y: 0, width: sheet.height, height: sheet.width) : sheet
            let scale = min((paper.width - 36) / width, (paper.height - 36) / height)
            context.beginPage(mediaBox: &paper)
            context.draw(image, in: CGRect(
                x: (paper.width - width * scale) / 2, y: (paper.height - height * scale) / 2,
                width: width * scale, height: height * scale
            ))
            context.endPage()
        }
        context.closePDF()
        try Task.checkCancellation()
        guard output.length <= 18 * 1024 * 1024 else { throw Failure.tooLarge }
        let result = output as Data
        guard let provider = CGDataProvider(data: result as CFData),
              CGPDFDocument(provider)?.numberOfPages == pages.count else { throw Failure.rendering }
        return result
    }
}
