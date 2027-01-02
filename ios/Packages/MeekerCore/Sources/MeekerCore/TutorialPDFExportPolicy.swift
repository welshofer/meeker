import Foundation

/// Pure policy governing `TutorialReaderSheet` PDF Google Drive upload gating,
/// fail-closed annotated export resolution, print readiness feedback, and
/// temporary flattened PDF cleanup.
public struct TutorialPDFExportPolicy: Equatable, Sendable {
    public enum DriveMenuAction: Equatable, Sendable {
        case openExisting(URL)
        case upload
    }

    public struct DriveMenuPresentation: Equatable, Sendable {
        public let action: DriveMenuAction
        public let label: String
        public let systemImage: String
        public let isDisabled: Bool

        public init(
            action: DriveMenuAction,
            label: String,
            systemImage: String,
            isDisabled: Bool
        ) {
            self.action = action
            self.label = label
            self.systemImage = systemImage
            self.isDisabled = isDisabled
        }
    }

    public enum DrivePreparationPlan: Equatable, Sendable {
        /// No PencilKit ink exists on the active document; upload directly with `annotatedPdfData: nil`.
        case uploadUnannotated
        /// PencilKit ink exists, but the base PDF is not cached yet; load it for `documentKind` first.
        case loadBasePDF(TutorialDocumentKind)
        /// PencilKit ink exists and the cached base PDF is ready to flatten immediately.
        case flattenCachedBasePDF(URL)
    }

    public enum DriveUploadResolution: Equatable, Sendable {
        case upload(annotatedData: Data?)
        case failClosed(message: String)
    }

    public enum PrintFailureReason: Equatable, Sendable {
        case pdfUnavailable
        case unreadablePDF
        case printingUnsupported
    }

    public enum PrintResolution: Equatable, Sendable {
        case ready(Data)
        case failed(reason: PrintFailureReason, message: String)

        public var toastMessage: String? {
            switch self {
            case .ready:
                return nil
            case .failed(_, let message):
                return message
            }
        }
    }

    public let documentKind: TutorialDocumentKind
    public let hasAnnotations: Bool

    public init(documentKind: TutorialDocumentKind, hasAnnotations: Bool) {
        self.documentKind = documentKind
        self.hasAnnotations = hasAnnotations
    }

    /// Computes the shared Google Drive menu item action, label, icon, and disabled state
    /// used by both the toolbar overflow menu and `topModeStrip`.
    public func driveMenuPresentation(
        existingDriveURLString: String?,
        isExportingDrive: Bool,
        isRetypesetting: Bool
    ) -> DriveMenuPresentation {
        if !isExportingDrive,
           !hasAnnotations,
           let existingURL = Self.validatedDriveURL(from: existingDriveURLString) {
            return DriveMenuPresentation(
                action: .openExisting(existingURL),
                label: documentKind == .worksheet ? "Open Worksheet in Drive" : "Open PDF in Google Drive",
                systemImage: "arrow.up.right.square",
                isDisabled: false
            )
        }

        let label: String
        if isExportingDrive {
            label = "Saving to Drive…"
        } else if hasAnnotations {
            label = documentKind == .worksheet
                ? "Save Annotated Worksheet to Drive"
                : "Save Annotated PDF to Drive"
        } else {
            label = documentKind == .worksheet
                ? "Save Worksheet PDF to Drive"
                : "Save Tutor PDF to Drive"
        }

        return DriveMenuPresentation(
            action: .upload,
            label: label,
            systemImage: "icloud.and.arrow.up",
            isDisabled: isExportingDrive || isRetypesetting
        )
    }

    /// Determines whether Google Drive export should upload directly without flattening,
    /// lazily load the active base PDF first, or flatten the already-cached base PDF.
    public func drivePreparationPlan(cachedBasePDFURL: URL?) -> DrivePreparationPlan {
        guard hasAnnotations else {
            return .uploadUnannotated
        }
        if let cachedBasePDFURL {
            return .flattenCachedBasePDF(cachedBasePDFURL)
        }
        return .loadBasePDF(documentKind)
    }

    /// Resolves the payload to upload to Google Drive.
    ///
    /// - When `hasAnnotations == false`, always returns `.upload(annotatedData: nil)` so
    ///   unannotated tutorials upload without local flattening.
    /// - When `hasAnnotations == true`, fails closed with a descriptive toast message unless
    ///   a base PDF resolved AND flattening produced non-empty PDF bytes. Never falls back
    ///   to `.upload(annotatedData: nil)` when annotations are present.
    public func resolveDriveUpload(
        basePDFURL: URL?,
        flattenedPDFData: Data?
    ) -> DriveUploadResolution {
        guard hasAnnotations else {
            return .upload(annotatedData: nil)
        }
        guard basePDFURL != nil else {
            let baseLabel = documentKind == .worksheet ? "Student Worksheet PDF" : "Tutor PDF"
            return .failClosed(
                message: "Could not load the \(baseLabel) to apply your annotations before saving to Drive. Try again in a moment."
            )
        }
        guard let flattenedPDFData, !flattenedPDFData.isEmpty else {
            let annotatedLabel = documentKind == .worksheet ? "annotated worksheet PDF" : "annotated PDF"
            return .failClosed(
                message: "Could not prepare the \(annotatedLabel) for Google Drive. Try again in a moment."
            )
        }
        return .upload(annotatedData: flattenedPDFData)
    }

    /// Evaluates whether the prepared PDF bytes can be sent to `UIPrintInteractionController`,
    /// returning an explicit non-empty toast message for resolution, read, or print-support failures.
    public func resolvePrint(
        hasResolvedPDF: Bool,
        pdfData: Data?,
        canPrint: Bool
    ) -> PrintResolution {
        guard hasResolvedPDF else {
            return .failed(reason: .pdfUnavailable, message: printFailureMessage(for: .pdfUnavailable))
        }
        guard let pdfData, !pdfData.isEmpty else {
            return .failed(reason: .unreadablePDF, message: printFailureMessage(for: .unreadablePDF))
        }
        guard canPrint else {
            return .failed(reason: .printingUnsupported, message: printFailureMessage(for: .printingUnsupported))
        }
        return .ready(pdfData)
    }

    /// Returns a clear, user-facing toast message for a print preparation failure.
    public func printFailureMessage(for reason: PrintFailureReason) -> String {
        let docLabel = documentKind == .worksheet ? "Student Worksheet PDF" : "PDF"
        switch reason {
        case .pdfUnavailable:
            return "Could not prepare \(docLabel) for printing. Try again in a moment."
        case .unreadablePDF:
            return "Could not read \(docLabel) data for printing."
        case .printingUnsupported:
            return "Printing this \(docLabel) is not available on this device."
        }
    }

    /// Reads all bytes from a temporary flattened PDF file and deletes the temporary file
    /// before returning (even if reading fails or returns 0 bytes).
    ///
    /// Never pass a cached base PDF URL—only temporary flattened export artifacts.
    public static func readAndRemoveTemporaryPDF(
        at temporaryFileURL: URL?,
        fileManager: FileManager = .default
    ) -> Data? {
        guard let temporaryFileURL else { return nil }
        defer { removeTemporaryPDFIfPresent(temporaryFileURL, fileManager: fileManager) }
        guard let data = try? Data(contentsOf: temporaryFileURL), !data.isEmpty else {
            return nil
        }
        return data
    }

    /// Removes a temporary flattened PDF file once it has been read or copied.
    /// Never pass a cached base PDF URL—only temporary flattened export artifacts.
    public static func removeTemporaryPDFIfPresent(
        _ temporaryFileURL: URL?,
        fileManager: FileManager = .default
    ) {
        guard let temporaryFileURL else { return }
        try? fileManager.removeItem(at: temporaryFileURL)
    }

    private static func validatedDriveURL(from raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              (scheme == "https" || scheme == "http"),
              let host = url.host,
              !host.isEmpty else {
            return nil
        }
        return url
    }
}
