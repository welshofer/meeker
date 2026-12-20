import Foundation
import MeekerCore
import UIKit
import Vision

/// On-device Apple Silicon Neural Engine OCR powered by `VNRecognizeTextRequest`.
/// Extracts editable text from imported photos, whiteboards, book pages, and receipts offline.
enum AppleVisionOCR {
    static func recognizeText(from imageData: Data) async -> String {
        await Task.detached(priority: .userInitiated) {
            guard let image = UIImage(data: imageData), let cgImage = image.cgImage else {
                return ""
            }
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.automaticallyDetectsLanguage = true

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            do {
                try handler.perform([request])
            } catch {
                return ""
            }
            let observations = (request.results ?? []).compactMap { result -> AppleVisionOCRFormatter.Observation? in
                guard let top = result.topCandidates(1).first else { return nil }
                return AppleVisionOCRFormatter.Observation(text: top.string, confidence: top.confidence)
            }
            return AppleVisionOCRFormatter.format(observations)
        }.value
    }
}
