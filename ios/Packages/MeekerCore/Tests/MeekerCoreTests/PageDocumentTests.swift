import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import MeekerCore

struct PageDocumentTests {
    private func pixels(red: CGFloat, width: Int = 120, height: Int = 60) throws -> CGImage {
        let canvas = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        canvas.setFillColor(red: red, green: 0, blue: 1 - red, alpha: 1)
        canvas.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return try #require(canvas.makeImage())
    }

    @Test func renderedPagesFollowChosenOrderAndOrientation() throws {
        let red = try PageDocument.Page(pixels: pixels(red: 1))
        let blue = try PageDocument.Page(pixels: pixels(red: 0, width: 60, height: 120))
        let data = try PageDocument.pdf([blue, red])
        let provider = try #require(CGDataProvider(data: data as CFData))
        let document = try #require(CGPDFDocument(provider))
        #expect(document.numberOfPages == 2)
        for index in 1...2 {
            let page = try #require(document.page(at: index))
            let box = page.getBoxRect(.mediaBox)
            #expect((box.width > box.height) == (index == 2))
            let context = try #require(CGContext(
                data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            context.translateBy(x: -box.midX, y: -box.midY)
            context.drawPDFPage(page)
            let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            #expect(bytes[index == 1 ? 2 : 0] > 220)
            #expect(bytes[index == 1 ? 0 : 2] < 30)
        }
    }

    @Test func sourceOrientationAppliedWithoutCarryingOverMetadata() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".jpg")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
        let original = try pixels(red: 1, width: 2400, height: 1200)
        let options: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFArtist: "Private artist marker"]
        ]
        CGImageDestinationAddImage(writer, original, options as CFDictionary)
        let finalized = CGImageDestinationFinalize(writer)
        #expect(finalized)
        let input = try Data(contentsOf: url)
        let marker = Data("Private artist marker".utf8)
        #expect(input.range(of: marker) != nil)
        let page = try PageDocument.Page(photo: url)
        let pdf = try PageDocument.pdf([page])
        for bytes in [page.preview, page.jpeg, pdf] {
            #expect(bytes.range(of: marker) == nil)
        }
        let source = try #require(CGImageSourceCreateWithData(page.jpeg as CFData, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        #expect(image.height == PageDocument.longEdge)
        #expect(image.width == PageDocument.longEdge / 2)
    }

    @Test func rejectsUnreadableAndOversizedBatches() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        try Data("No image here".utf8).write(to: url)
        #expect(throws: PageDocument.Failure.unreadable) { try PageDocument.Page(photo: url) }
        let page = try PageDocument.Page(pixels: pixels(red: 1))
        let full = Array(repeating: page, count: PageDocument.limit)
        #expect(throws: PageDocument.Failure.pageCount) { try PageDocument.pdf([]) }
        #expect(throws: PageDocument.Failure.pageCount) { try PageDocument.pdf(full + [page]) }
        let data = try PageDocument.pdf(full)
        #expect(data.starts(with: Data("%PDF-".utf8)))
    }

    @Test func cancellationStopsAssembly() async throws {
        let page = try PageDocument.Page(pixels: pixels(red: 1))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try PageDocument.pdf([page])
        }
        do {
            _ = try await task.value
            Issue.record("A canceled operation should never return a document.")
        } catch {
            #expect(error is CancellationError)
        }
    }
}
