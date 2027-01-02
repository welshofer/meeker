import Foundation
import Testing
@testable import MeekerCore

struct TutorialPDFExportPolicyTests {
    @Test func annotatedDriveExportWithNilBaseURLRequestsLoadAndRequiresAnnotatedBytes() {
        let tutorPolicy = TutorialPDFExportPolicy(documentKind: .tutor, hasAnnotations: true)
        let worksheetPolicy = TutorialPDFExportPolicy(documentKind: .worksheet, hasAnnotations: true)

        // When cached PDF URL is nil (e.g. Interactive mode or post-retypeset/diagram regen),
        // policy must request lazy loading of the matching base PDF rather than skipping flattening.
        #expect(tutorPolicy.drivePreparationPlan(cachedBasePDFURL: nil) == .loadBasePDF(.tutor))
        #expect(worksheetPolicy.drivePreparationPlan(cachedBasePDFURL: nil) == .loadBasePDF(.worksheet))

        let cachedTutorURL = URL(fileURLWithPath: "/tmp/tutor-base.pdf")
        let cachedWorksheetURL = URL(fileURLWithPath: "/tmp/worksheet-base.pdf")
        #expect(tutorPolicy.drivePreparationPlan(cachedBasePDFURL: cachedTutorURL) == .flattenCachedBasePDF(cachedTutorURL))
        #expect(worksheetPolicy.drivePreparationPlan(cachedBasePDFURL: cachedWorksheetURL) == .flattenCachedBasePDF(cachedWorksheetURL))

        // Once loaded and flattened to non-empty bytes, upload carries the annotated payload.
        let annotatedBytes = Data("%PDF-1.7 annotated".utf8)
        #expect(
            tutorPolicy.resolveDriveUpload(basePDFURL: cachedTutorURL, flattenedPDFData: annotatedBytes)
                == .upload(annotatedData: annotatedBytes)
        )
        #expect(
            worksheetPolicy.resolveDriveUpload(basePDFURL: cachedWorksheetURL, flattenedPDFData: annotatedBytes)
                == .upload(annotatedData: annotatedBytes)
        )
    }

    @Test func annotatedDriveExportFailsClosedWhenBaseMissingFlatteningFailsOrDataEmpty() {
        let baseURL = URL(fileURLWithPath: "/tmp/tutorial-base.pdf")

        for kind in [TutorialDocumentKind.tutor, TutorialDocumentKind.worksheet] {
            let policy = TutorialPDFExportPolicy(documentKind: kind, hasAnnotations: true)

            // 1. Base PDF failed to load
            let missingBase = policy.resolveDriveUpload(basePDFURL: nil, flattenedPDFData: nil)
            switch missingBase {
            case .failClosed(let message):
                #expect(!message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                #expect(message.localizedCaseInsensitiveContains("annotations"))
            case .upload:
                Issue.record("Expected failClosed when base PDF is nil and ink exists for \(kind)")
            }

            // 2. Base PDF resolved, but flattening returned nil or reading threw
            let nilFlattened = policy.resolveDriveUpload(basePDFURL: baseURL, flattenedPDFData: nil)
            switch nilFlattened {
            case .failClosed(let message):
                #expect(!message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                #expect(message.localizedCaseInsensitiveContains("annotated"))
            case .upload:
                Issue.record("Expected failClosed when flattened bytes are nil and ink exists for \(kind)")
            }

            // 3. Base PDF resolved, but flattened file read 0 bytes
            let emptyFlattened = policy.resolveDriveUpload(basePDFURL: baseURL, flattenedPDFData: Data())
            switch emptyFlattened {
            case .failClosed(let message):
                #expect(!message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                #expect(message.localizedCaseInsensitiveContains("annotated"))
            case .upload:
                Issue.record("Expected failClosed when flattened bytes are empty and ink exists for \(kind)")
            }
        }
    }

    @Test func unannotatedDriveExportUploadsWithoutFlatteningAndOpensExistingDriveLinks() {
        let existingDriveString = "https://drive.google.com/file/d/abc123/view"
        let expectedURL = URL(string: existingDriveString)!
        let cachedURL = URL(fileURLWithPath: "/tmp/cached.pdf")

        for kind in [TutorialDocumentKind.tutor, TutorialDocumentKind.worksheet] {
            let policy = TutorialPDFExportPolicy(documentKind: kind, hasAnnotations: false)

            // Unannotated tutorials never require loading or flattening locally before Drive upload.
            #expect(policy.drivePreparationPlan(cachedBasePDFURL: nil) == .uploadUnannotated)
            #expect(policy.drivePreparationPlan(cachedBasePDFURL: cachedURL) == .uploadUnannotated)
            #expect(policy.resolveDriveUpload(basePDFURL: nil, flattenedPDFData: nil) == .upload(annotatedData: nil))
            #expect(
                policy.resolveDriveUpload(basePDFURL: cachedURL, flattenedPDFData: Data([0x25, 0x50]))
                    == .upload(annotatedData: nil)
            )

            // Existing valid Drive URL opens directly when unannotated and not exporting.
            let openPresentation = policy.driveMenuPresentation(
                existingDriveURLString: "  \(existingDriveString)  ",
                isExportingDrive: false,
                isRetypesetting: false
            )
            #expect(openPresentation.action == .openExisting(expectedURL))
            #expect(openPresentation.systemImage == "arrow.up.right.square")
            #expect(!openPresentation.isDisabled)
            #expect(
                openPresentation.label
                    == (kind == .worksheet ? "Open Worksheet in Drive" : "Open PDF in Google Drive")
            )

            // Empty, whitespace, or non-web URLs fall back to uploading instead of opening.
            for invalid in [nil, "", "   ", "file:///tmp/x.pdf", "javascript:alert(1)"] {
                let fallback = policy.driveMenuPresentation(
                    existingDriveURLString: invalid,
                    isExportingDrive: false,
                    isRetypesetting: false
                )
                #expect(fallback.action == .upload)
                #expect(fallback.systemImage == "icloud.and.arrow.up")
                #expect(!fallback.isDisabled)
                #expect(
                    fallback.label
                        == (kind == .worksheet ? "Save Worksheet PDF to Drive" : "Save Tutor PDF to Drive")
                )
            }
        }
    }

    @Test func driveMenuPresentationAlignsAnnotatedLabelsAndDisabledGating() {
        let existingDriveString = "https://drive.google.com/file/d/unannotated/view"

        let tutorAnnotated = TutorialPDFExportPolicy(documentKind: .tutor, hasAnnotations: true)
        let worksheetAnnotated = TutorialPDFExportPolicy(documentKind: .worksheet, hasAnnotations: true)

        // When ink exists, even if an old Drive URL is present, menu offers annotated upload (not Open).
        let tutorReady = tutorAnnotated.driveMenuPresentation(
            existingDriveURLString: existingDriveString,
            isExportingDrive: false,
            isRetypesetting: false
        )
        #expect(tutorReady.action == .upload)
        #expect(tutorReady.label == "Save Annotated PDF to Drive")
        #expect(tutorReady.systemImage == "icloud.and.arrow.up")
        #expect(!tutorReady.isDisabled)

        let worksheetReady = worksheetAnnotated.driveMenuPresentation(
            existingDriveURLString: existingDriveString,
            isExportingDrive: false,
            isRetypesetting: false
        )
        #expect(worksheetReady.action == .upload)
        #expect(worksheetReady.label == "Save Annotated Worksheet to Drive")
        #expect(worksheetReady.systemImage == "icloud.and.arrow.up")
        #expect(!worksheetReady.isDisabled)

        // Retypesetting disables Drive upload in both menus while preserving the annotated label.
        let tutorRetypesetting = tutorAnnotated.driveMenuPresentation(
            existingDriveURLString: existingDriveString,
            isExportingDrive: false,
            isRetypesetting: true
        )
        #expect(tutorRetypesetting.action == .upload)
        #expect(tutorRetypesetting.label == "Save Annotated PDF to Drive")
        #expect(tutorRetypesetting.isDisabled)

        let worksheetRetypesetting = worksheetAnnotated.driveMenuPresentation(
            existingDriveURLString: nil,
            isExportingDrive: false,
            isRetypesetting: true
        )
        #expect(worksheetRetypesetting.action == .upload)
        #expect(worksheetRetypesetting.label == "Save Annotated Worksheet to Drive")
        #expect(worksheetRetypesetting.isDisabled)

        // Exporting to Drive disables the button and switches the label to "Saving to Drive…".
        let exporting = tutorAnnotated.driveMenuPresentation(
            existingDriveURLString: existingDriveString,
            isExportingDrive: true,
            isRetypesetting: false
        )
        #expect(exporting.action == .upload)
        #expect(exporting.label == "Saving to Drive…")
        #expect(exporting.isDisabled)

        // Unannotated upload is also disabled during retypesetting and exporting.
        let unannotatedRetypeset = TutorialPDFExportPolicy(documentKind: .tutor, hasAnnotations: false)
            .driveMenuPresentation(
                existingDriveURLString: nil,
                isExportingDrive: false,
                isRetypesetting: true
            )
        #expect(unannotatedRetypeset.action == .upload)
        #expect(unannotatedRetypeset.label == "Save Tutor PDF to Drive")
        #expect(unannotatedRetypeset.isDisabled)
    }

    @Test func printReadinessSurfacesNonEmptyToastMessagesOnAllFailuresAndReadyOnPrintableData() {
        let validPDFData = Data("%PDF-1.7 printable".utf8)

        for kind in [TutorialDocumentKind.tutor, TutorialDocumentKind.worksheet] {
            let policy = TutorialPDFExportPolicy(documentKind: kind, hasAnnotations: false)

            // 1. PDF resolution failed
            let unavailable = policy.resolvePrint(hasResolvedPDF: false, pdfData: nil, canPrint: false)
            #expect(unavailable == .failed(reason: .pdfUnavailable, message: policy.printFailureMessage(for: .pdfUnavailable)))
            #expect(unavailable.toastMessage?.isEmpty == false)

            // 2. Data(contentsOf:) failed (nil) or empty file
            let nilRead = policy.resolvePrint(hasResolvedPDF: true, pdfData: nil, canPrint: false)
            #expect(nilRead == .failed(reason: .unreadablePDF, message: policy.printFailureMessage(for: .unreadablePDF)))
            #expect(nilRead.toastMessage?.isEmpty == false)

            let emptyRead = policy.resolvePrint(hasResolvedPDF: true, pdfData: Data(), canPrint: true)
            #expect(emptyRead == .failed(reason: .unreadablePDF, message: policy.printFailureMessage(for: .unreadablePDF)))
            #expect(emptyRead.toastMessage?.isEmpty == false)

            // 3. UIPrintInteractionController.canPrint(data) returned false
            let unsupported = policy.resolvePrint(hasResolvedPDF: true, pdfData: validPDFData, canPrint: false)
            #expect(
                unsupported
                    == .failed(reason: .printingUnsupported, message: policy.printFailureMessage(for: .printingUnsupported))
            )
            #expect(unsupported.toastMessage?.isEmpty == false)

            if kind == .worksheet {
                #expect(unavailable.toastMessage?.contains("Student Worksheet PDF") == true)
                #expect(nilRead.toastMessage?.contains("Student Worksheet PDF") == true)
                #expect(unsupported.toastMessage?.contains("Student Worksheet PDF") == true)
            }

            // 4. Valid printable PDF succeeds with no error toast
            let ready = policy.resolvePrint(hasResolvedPDF: true, pdfData: validPDFData, canPrint: true)
            #expect(ready == .ready(validPDFData))
            #expect(ready.toastMessage == nil)
        }
    }

    @Test func temporaryFlattenedPDFCleanupDeletesTempFilesAfterReadOrCopyWithoutTouchingBasePDF() throws {
        let files = FileManager.default
        let tempDir = files.temporaryDirectory
            .appendingPathComponent("tutorial-pdf-policy-tests-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: tempDir) }

        let baseURL = tempDir.appendingPathComponent("base.pdf")
        let baseBytes = Data("%PDF-1.7 base".utf8)
        try baseBytes.write(to: baseURL)

        // 1. Non-empty temporary flattened PDF is read and immediately removed.
        let flattenedURL = tempDir.appendingPathComponent("meeker-annotated-read.pdf")
        let flattenedBytes = Data("%PDF-1.7 flattened".utf8)
        try flattenedBytes.write(to: flattenedURL)
        #expect(files.fileExists(atPath: flattenedURL.path))

        let readBytes = TutorialPDFExportPolicy.readAndRemoveTemporaryPDF(at: flattenedURL, fileManager: files)
        #expect(readBytes == flattenedBytes)
        #expect(!files.fileExists(atPath: flattenedURL.path))
        #expect(files.fileExists(atPath: baseURL.path))

        // 2. Empty temporary flattened PDF returns nil and is still removed.
        let emptyFlattenedURL = tempDir.appendingPathComponent("meeker-annotated-empty.pdf")
        try Data().write(to: emptyFlattenedURL)
        #expect(files.fileExists(atPath: emptyFlattenedURL.path))

        let emptyRead = TutorialPDFExportPolicy.readAndRemoveTemporaryPDF(at: emptyFlattenedURL, fileManager: files)
        #expect(emptyRead == nil)
        #expect(!files.fileExists(atPath: emptyFlattenedURL.path))

        // 3. Nil and nonexistent URLs fail safely with nil.
        #expect(TutorialPDFExportPolicy.readAndRemoveTemporaryPDF(at: nil, fileManager: files) == nil)
        let missingURL = tempDir.appendingPathComponent("does-not-exist.pdf")
        #expect(TutorialPDFExportPolicy.readAndRemoveTemporaryPDF(at: missingURL, fileManager: files) == nil)

        // 4. Temporary flattened PDF copied for Share Sheet is removed while named copy remains intact.
        let shareFlattenedURL = tempDir.appendingPathComponent("meeker-annotated-share.pdf")
        try flattenedBytes.write(to: shareFlattenedURL)
        let namedCopy = try TemporaryExport.copy(from: shareFlattenedURL, filename: "Sample - Tutorial (Annotated).pdf")
        defer { try? files.removeItem(at: namedCopy.deletingLastPathComponent()) }

        TutorialPDFExportPolicy.removeTemporaryPDFIfPresent(shareFlattenedURL, fileManager: files)
        #expect(!files.fileExists(atPath: shareFlattenedURL.path))
        #expect(files.fileExists(atPath: namedCopy.path))
        #expect((try? Data(contentsOf: namedCopy)) == flattenedBytes)
    }

    @Test func policyAndResolutionsTransferCleanlyAcrossConcurrencyBoundaries() async {
        let policy = TutorialPDFExportPolicy(documentKind: .worksheet, hasAnnotations: true)
        let presentation = policy.driveMenuPresentation(
            existingDriveURLString: nil,
            isExportingDrive: false,
            isRetypesetting: false
        )
        let uploadResolution = policy.resolveDriveUpload(
            basePDFURL: nil,
            flattenedPDFData: nil
        )
        let printResolution = policy.resolvePrint(
            hasResolvedPDF: false,
            pdfData: nil,
            canPrint: false
        )

        let transferred = await Task.detached {
            (policy, presentation, uploadResolution, printResolution)
        }.value

        #expect(transferred.0 == policy)
        #expect(transferred.1 == presentation)
        #expect(transferred.2 == uploadResolution)
        #expect(transferred.3 == printResolution)
    }
}
