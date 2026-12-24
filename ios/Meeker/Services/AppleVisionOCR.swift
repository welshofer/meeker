import Foundation
import ImageIO
import MeekerCore
import UIKit
import Vision

/// On-device Apple Silicon Neural Engine OCR powered by `VNRecognizeTextRequest`.
/// Extracts editable text from imported photos, whiteboards, book pages, and receipts offline,
/// honoring EXIF and `UIImage.Orientation` metadata so rotated camera photos decode upright.
enum AppleVisionOCR {
    static func recognizeText(from imageData: Data) async -> String {
        guard !imageData.isEmpty, !Task.isCancelled else { return "" }
        let task = Task.detached(priority: .userInitiated) { () -> String in
            guard !Task.isCancelled else { return "" }
            guard let image = UIImage(data: imageData), let cgImage = image.cgImage else {
                return ""
            }
            let orientation = resolveOrientation(imageData: imageData, imageOrientation: image.imageOrientation)
            return performRecognition(on: cgImage, orientation: orientation)
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    static func recognizeText(from image: UIImage) async -> String {
        guard !Task.isCancelled, let cgImage = image.cgImage else { return "" }
        let orientation = cgOrientation(for: image.imageOrientation)
        let task = Task.detached(priority: .userInitiated) { () -> String in
            guard !Task.isCancelled else { return "" }
            return performRecognition(on: cgImage, orientation: orientation)
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private static func resolveOrientation(
        imageData: Data,
        imageOrientation: UIImage.Orientation
    ) -> CGImagePropertyOrientation {
        let exif = AppleVisionOrientation.extractOrientation(from: imageData)
        if exif != .up {
            return exif
        }
        return cgOrientation(for: imageOrientation)
    }

    static func cgOrientation(for orientation: UIImage.Orientation) -> CGImagePropertyOrientation {
        switch orientation {
        case .up: return .up
        case .upMirrored: return .upMirrored
        case .down: return .down
        case .downMirrored: return .downMirrored
        case .left: return .left
        case .leftMirrored: return .leftMirrored
        case .right: return .right
        case .rightMirrored: return .rightMirrored
        @unknown default: return .up
        }
    }

    private static func performRecognition(
        on cgImage: CGImage,
        orientation: CGImagePropertyOrientation
    ) -> String {
        guard !Task.isCancelled else { return "" }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return ""
        }
        guard !Task.isCancelled else { return "" }
        let observations = (request.results ?? []).compactMap { result -> AppleVisionOCRFormatter.Observation? in
            guard let top = result.topCandidates(1).first else { return nil }
            return AppleVisionOCRFormatter.Observation(text: top.string, confidence: top.confidence)
        }
        return AppleVisionOCRFormatter.format(observations)
    }
}
