import AVFoundation
import MeekerCore
#if canImport(VisionKit) && !targetEnvironment(macCatalyst)
import VisionKit
#endif
import PencilKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Source Import Mode & Post-Import Studio Options

private enum ImportSourceMode: String, CaseIterable, Identifiable {
    case url
    case file
    case photo
    case text

    var id: String { rawValue }

    var pickerLabel: String {
        switch self {
        case .url: return "Link"
        case .file: return "File"
        case .photo: return "Photo"
        case .text: return "Text"
        }
    }
}

private enum PostImportStudioAction: String, CaseIterable, Identifiable {
    case importOnly
    case tutorial
    case studyDeck = "study_deck"
    case interactiveExplainer = "interactive_explainer"
    case knowledgeMap = "knowledge_map"
    case practiceExam = "practice_exam"
    case decisionMatrix = "decision_matrix"
    case video
    case parallaxStory = "parallax_story"
    case infographic
    case whitePaper
    case slides
    case sheet

    var id: String { rawValue }

    var label: String {
        switch self {
        case .importOnly: return "Brief only"
        case .tutorial: return "Tutorial"
        case .studyDeck: return "Study Deck"
        case .interactiveExplainer: return "Interactive explainer"
        case .knowledgeMap: return "Knowledge map"
        case .practiceExam: return "Practice exam"
        case .decisionMatrix: return "Decision matrix"
        case .video: return "Video"
        case .parallaxStory: return "Interactive story"
        case .infographic: return "Infographic"
        case .whitePaper: return "White paper"
        case .slides: return "Slides"
        case .sheet: return "Spreadsheet"
        }
    }

    var iconName: String {
        switch self {
        case .importOnly: return "tray.and.arrow.down.fill"
        case .tutorial: return "graduationcap.fill"
        case .studyDeck: return "rectangle.on.rectangle.angled"
        case .interactiveExplainer: return "slider.horizontal.below.square.and.square.filled"
        case .knowledgeMap: return "point.3.connected.trianglepath.dotted"
        case .practiceExam: return "timer.square"
        case .decisionMatrix: return "scale.3d"
        case .video: return "film.stack.fill"
        case .parallaxStory: return "square.3.layers.3d.top.filled"
        case .infographic: return "rectangle.3.group.fill"
        case .whitePaper: return "doc.richtext.fill"
        case .slides: return "rectangle.stack.fill"
        case .sheet: return "tablecells.fill"
        }
    }

}

// MARK: - Lightweight Flat Payloads

private struct SelectedFileAttachment: Sendable {
    let kind: UserSourceKind
    let fileName: String
    let mimeType: String
    let data: Data
    let utf8Text: String?

    var byteSize: Int { data.count }
}

private struct SelectedPhotoAttachment: Sendable {
    let data: Data
    let pixelWidth: Int
    let pixelHeight: Int
    let fileName: String

    var byteSize: Int { data.count }
}

private struct PreparedSourcePayload: Sendable {
    let kind: UserSourceKind
    let url: String?
    let fileName: String?
    let mimeType: String?
    let dataBase64: String?
    let text: String?
    let title: String?
}

// MARK: - Document Photo Compression & Formatting Helpers

private enum DocumentPhotoProcessor {
    static let maxDimension: CGFloat = 2400
    static let maxBytes: Int = 4 * 1024 * 1024
    static let defaultQuality: CGFloat = 0.82

    nonisolated static func process(_ rawData: Data) -> SelectedPhotoAttachment? {
        guard let sourceImage = UIImage(data: rawData) else { return nil }
        return process(sourceImage)
    }

    nonisolated static func process(_ sourceImage: UIImage) -> SelectedPhotoAttachment? {
        let scaled = normalizedAndScaled(sourceImage, maxDimension: maxDimension)
        let qualities: [CGFloat] = [defaultQuality, 0.72, 0.60, 0.48]
        var encoded: Data?
        for quality in qualities {
            if let jpeg = scaled.jpegData(compressionQuality: quality) {
                encoded = jpeg
                if jpeg.count <= maxBytes {
                    break
                }
            }
        }
        guard let finalData = encoded, finalData.count <= maxBytes else {
            return nil
        }
        let width = Int((scaled.size.width * scaled.scale).rounded())
        let height = Int((scaled.size.height * scaled.scale).rounded())
        return SelectedPhotoAttachment(
            data: finalData,
            pixelWidth: width,
            pixelHeight: height,
            fileName: "document-photo.jpg"
        )
    }

    private nonisolated static func normalizedAndScaled(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let pixelW = image.size.width * image.scale
        let pixelH = image.size.height * image.scale
        guard pixelW > 0, pixelH > 0 else { return image }
        let longest = max(pixelW, pixelH)
        let ratio = longest > maxDimension ? (maxDimension / longest) : 1.0
        let targetSize = CGSize(
            width: max(1, (pixelW * ratio).rounded()),
            height: max(1, (pixelH * ratio).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
        return renderer.image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: targetSize))
            image.draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}

private enum ImportSourceFormatting {
    static let maxFileBytes: Int = 18 * 1024 * 1024
    static let maxAudioBytes: Int = 24 * 1024 * 1024

    static let pptxMimeType = "application/vnd.openxmlformats-officedocument.presentationml.presentation"
    static let docxMimeType = "application/vnd.openxmlformats-officedocument.wordprocessingml.document"

    static func allowedClassroomFileTypes(includeAudio: Bool) -> [UTType] {
        var types: [UTType] = [.pdf, .plainText, .utf8PlainText, .text]

        func appendUnique(_ type: UTType?) {
            guard let type, !types.contains(type) else { return }
            types.append(type)
        }

        appendUnique(UTType(filenameExtension: "md"))
        appendUnique(UTType("org.openxmlformats.presentationml.presentation"))
        appendUnique(UTType(filenameExtension: "pptx"))
        appendUnique(UTType("org.openxmlformats.wordprocessingml.document"))
        appendUnique(UTType(filenameExtension: "docx"))

        if includeAudio {
            for audioType in [UTType.audio, .mpeg4Audio, .mp3, .wav] {
                appendUnique(audioType)
            }
            for ext in ["m4a", "aac", "ogg", "flac", "webm"] {
                appendUnique(UTType(filenameExtension: ext))
            }
        }
        return types
    }

    static func inferFileKindAndMime(for url: URL) -> (kind: UserSourceKind, mimeType: String, isTextBased: Bool) {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "pdf":
            return (.pdf, "application/pdf", false)
        case "pptx":
            return (.pptx, pptxMimeType, false)
        case "docx":
            return (.docx, docxMimeType, false)
        case "m4a", "mp4":
            return (.audio, "audio/mp4", false)
        case "mp3":
            return (.audio, "audio/mpeg", false)
        case "wav", "wave":
            return (.audio, "audio/wav", false)
        case "aac":
            return (.audio, "audio/aac", false)
        case "ogg", "oga":
            return (.audio, "audio/ogg", false)
        case "flac":
            return (.audio, "audio/flac", false)
        case "webm":
            return (.audio, "audio/webm", false)
        case "md", "markdown":
            return (.markdown, "text/markdown", true)
        default:
            if let ut = UTType(filenameExtension: ext) {
                if ut.conforms(to: .pdf) {
                    return (.pdf, "application/pdf", false)
                }
                if ut.identifier == "org.openxmlformats.presentationml.presentation" {
                    return (.pptx, pptxMimeType, false)
                }
                if ut.identifier == "org.openxmlformats.wordprocessingml.document" {
                    return (.docx, docxMimeType, false)
                }
                if ut.conforms(to: .audio) {
                    return (.audio, ut.preferredMIMEType ?? "audio/mp4", false)
                }
            }
            return (.text, "text/plain", true)
        }
    }

    static func loadSelectedFile(from url: URL, allowAudio: Bool) throws -> SelectedFileAttachment {
        let didAccess = url.startAccessingSecurityScopedResource()
        defer {
            if didAccess {
                url.stopAccessingSecurityScopedResource()
            }
        }

        let inferred = inferFileKindAndMime(for: url)
        if inferred.kind == .audio && !allowAudio {
            throw ImportValidationError.audioNotSupportedHere
        }

        let byteLimit = inferred.kind == .audio ? maxAudioBytes : maxFileBytes
        let limitMB = inferred.kind == .audio ? 24 : 18

        // Check file size metadata BEFORE reading the entire file into RAM on @MainActor.
        if let resourceValues = try? url.resourceValues(forKeys: [.fileSizeKey]),
           let reportedSize = resourceValues.fileSize,
           reportedSize > byteLimit {
            let sizeStr = byteCountLabel(reportedSize)
            throw ImportValidationError.fileTooLarge(sizeLabel: sizeStr, limitMB: limitMB)
        }

        let data = try Data(contentsOf: url)
        guard !data.isEmpty else {
            throw ImportValidationError.emptyFile
        }
        if data.count > byteLimit {
            let sizeStr = byteCountLabel(data.count)
            throw ImportValidationError.fileTooLarge(sizeLabel: sizeStr, limitMB: limitMB)
        }

        let utf8Text: String? = inferred.isTextBased ? String(data: data, encoding: .utf8) : nil
        return SelectedFileAttachment(
            kind: inferred.kind,
            fileName: url.lastPathComponent,
            mimeType: inferred.mimeType,
            data: data,
            utf8Text: utf8Text
        )
    }

    static func byteCountLabel(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(max(0, bytes)))
    }

    static func isYouTubeURL(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.contains("youtube.com") || lower.contains("youtu.be")
    }

    static func normalizedURLString(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let candidate: String
        let lower = trimmed.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            candidate = trimmed
        } else {
            candidate = "https://\(trimmed)"
        }
        guard let parsed = URL(string: candidate),
              let scheme = parsed.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = parsed.host,
              host.contains(".") else {
            return nil
        }
        return candidate
    }

    static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }

    static func formattedWords(_ count: Int) -> String {
        let clamped = max(0, count)
        if clamped >= 1000 {
            let thousands = Double(clamped) / 1000.0
            return String(format: "%.1fk words", thousands)
        }
        return "\(clamped) \(clamped == 1 ? "word" : "words")"
    }

    static func accentColor(for kind: UserSourceKind) -> Color {
        switch kind {
        case .youtube: return Color(red: 0.86, green: 0.14, blue: 0.14)
        case .pdf: return MeekerTheme.coral
        case .url: return MeekerTheme.cobalt
        case .image: return MeekerTheme.sage
        case .text, .markdown: return MeekerTheme.amber
        case .pptx: return MeekerTheme.slidesGold
        case .docx: return MeekerTheme.cobalt
        case .audio: return TutorialStudioPalette.teal
        }
    }
}

// MARK: - 1. Import Source Sheet

private struct SourceCamera: UIViewControllerRepresentable {
    let selected: (UIImage?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(selected: selected) }
    func makeUIViewController(context: Context) -> UIImagePickerController {
        let controller = UIImagePickerController()
        controller.sourceType = .camera
        controller.cameraCaptureMode = .photo
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let selected: (UIImage?) -> Void
        init(selected: @escaping (UIImage?) -> Void) { self.selected = selected }
        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { selected(nil) }
        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            selected(info[.originalImage] as? UIImage)
        }
    }
}

struct ImportSourceSheet: View {
    enum Start { case link, library, camera }
    @State private var showLibrary: Bool
    @State private var showCamera: Bool
    let model: MeekerAppModel
    var targetItem: ActionItem? = nil
    var targetReportId: String? = nil
    var onImportedNewItem: ((ActionItem) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss

    @State private var mode: ImportSourceMode = .url
    @State private var urlText: String = ""
    @State private var customTitle: String = ""
    @State private var pastedText: String = ""
    @State private var instructionsText: String = ""
    @State private var postImportAction: PostImportStudioAction = .importOnly

    @State private var sketch: SketchPaper?
    @State private var showPages = false
    @State private var showFileImporter = false
    @State private var selectedFile: SelectedFileAttachment?

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var selectedPhoto: SelectedPhotoAttachment?
    @State private var isProcessingPhoto = false

    @State private var isSubmitting = false
    @State private var errorMessage: String?

    init(
        model: MeekerAppModel,
        targetItem: ActionItem? = nil,
        targetReportId: String? = nil,
        start: Start = .link,
        onImportedNewItem: ((ActionItem) -> Void)? = nil
    ) {
        self.model = model
        self.targetItem = targetItem
        self.targetReportId = targetReportId
        self.onImportedNewItem = onImportedNewItem
        _mode = State(initialValue: start == .link ? .url : .photo)
        _showLibrary = State(initialValue: start == .library)
        _showCamera = State(initialValue: start == .camera && UIImagePickerController.isSourceTypeAvailable(.camera))
    }

    private static let allowedFileTypes: [UTType] = ImportSourceFormatting.allowedClassroomFileTypes(includeAudio: true)

    private var isAttachMode: Bool {
        targetReportId != nil && targetItem != nil
    }

    private var navigationTitleText: String {
        targetReportId == nil ? "Import source" : "Add source"
    }

    private var canSubmit: Bool {
        guard !isSubmitting, !isProcessingPhoto, !showPages, sketch == nil else { return false }
        switch mode {
        case .url:
            return ImportSourceFormatting.normalizedURLString(urlText) != nil
        case .file:
            return selectedFile != nil
        case .photo:
            return selectedPhoto != nil
        case .text:
            return pastedText.trimmingCharacters(in: .whitespacesAndNewlines).count >= 12
        }
    }

    private var submitButtonTitle: String {
        if isSubmitting {
            return "Reading source…"
        }
        if isAttachMode {
            return "Add to project"
        }
        switch postImportAction {
        case .importOnly:
            return "Create project"
        default:
            return "Import and create \(postImportAction.label.lowercased())"
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    ImportModeHeaderCard(
                        isAttachMode: isAttachMode,
                        selectedMode: $mode
                    )

                    activeModePanel

                    if targetReportId == nil {
                        ImportFocusInstructionsCard(instructionsText: $instructionsText)

                        PostImportStudioStripView(selected: $postImportAction)
                    }

                    if isSubmitting {
                        ImportSubmittingBanner()
                    }

                    if let errorMessage, !errorMessage.isEmpty {
                        ImportErrorBanner(message: errorMessage)
                    }

                    ImportSubmitButton(
                        title: errorMessage != nil && canSubmit ? "Try again" : submitButtonTitle,
                        accent: MeekerTheme.amber,
                        isSubmitting: isSubmitting,
                        isEnabled: canSubmit,
                        action: handleSubmit
                    )
                }
                .padding(16)
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle(navigationTitleText)
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isSubmitting)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSubmitting)
                }
            }
            .fullScreenCover(item: $sketch) { paper in
                SketchEditor(paper: paper) { result in
                    guard sketch?.id == paper.id, mode == .photo, !isSubmitting, !isProcessingPhoto,
                          selectedPhoto?.data == paper.original?.data else { return }
                    selectedPhotoItem = nil
                    selectedPhoto = result
                    errorMessage = nil
                    sketch = nil
                }
            }
            .sheet(isPresented: $showPages) {
                PageComposer(replacing: selectedFile != nil) { data in
                    guard showPages, mode == .file, !isSubmitting else { return }
                    selectedFile = SelectedFileAttachment(
                        kind: .pdf, fileName: "Scanned pages.pdf", mimeType: "application/pdf",
                        data: data, utf8Text: nil
                    )
                    errorMessage = nil
                    showPages = false
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: Self.allowedFileTypes,
                allowsMultipleSelection: false
            ) { result in
                handleFileImportResult(result)
            }
            .photosPicker(isPresented: $showLibrary, selection: $selectedPhotoItem, matching: .images)
            .fullScreenCover(isPresented: $showCamera) {
                SourceCamera { image in
                    showCamera = false
                    guard let image else { return }
                    isProcessingPhoto = true
                    errorMessage = nil
                    Task {
                        selectedPhoto = await Task.detached(priority: .userInitiated) {
                            DocumentPhotoProcessor.process(image)
                        }.value
                        if selectedPhoto == nil { errorMessage = "Try a smaller photo or a closer crop." }
                        isProcessingPhoto = false
                    }
                }.ignoresSafeArea()
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                loadSelectedPhoto(newItem)
            }
            .onChange(of: mode) { _, _ in
                errorMessage = nil
                MeekerHaptics.lightTap()
            }
        }
    }

    @ViewBuilder
    private var activeModePanel: some View {
        switch mode {
        case .url:
            ImportURLPanelView(
                urlText: $urlText,
                customTitle: $customTitle,
                onPasteURL: pasteURLFromClipboard
            )
        case .file:
            ImportFilePanelView(
                selectedFile: selectedFile,
                customTitle: $customTitle,
                onMakePDF: {
                    guard !isSubmitting else { return }
                    showPages = true
                },
                onChooseFile: {
                    MeekerHaptics.lightTap()
                    errorMessage = nil
                    showFileImporter = true
                },
                onClearFile: {
                    MeekerHaptics.lightTap()
                    selectedFile = nil
                }
            )
        case .photo:
            ImportPhotoPanelView(
                selectedPhotoItem: $selectedPhotoItem,
                selectedPhoto: selectedPhoto,
                isProcessing: isProcessingPhoto,
                customTitle: $customTitle,
                onSketch: {
                    guard !isProcessingPhoto, !isSubmitting else { return }
                    if let paper = SketchPaper(photo: selectedPhoto) {
                        sketch = paper
                    } else {
                        errorMessage = "Couldn’t open this photo. Try another image."
                    }
                },
                onClearPhoto: {
                    MeekerHaptics.lightTap()
                    selectedPhotoItem = nil
                    selectedPhoto = nil
                }
            )
            if let photo = selectedPhoto, !isProcessingPhoto {
                Button("Extract text on-device (Live Text OCR)", systemImage: "text.viewfinder") {
                    isProcessingPhoto = true
                    errorMessage = nil
                    Task {
                        let extracted = await AppleVisionOCR.recognizeText(from: photo.data)
                        await MainActor.run {
                            isProcessingPhoto = false
                            if extracted.isEmpty {
                                errorMessage = "No readable text found in this photo."
                            } else {
                                pastedText = pastedText.isEmpty ? extracted : "\(pastedText)\n\n\(extracted)"
                                mode = .text
                                MeekerHaptics.actionApproved()
                            }
                        }
                    }
                }
                .disabled(isSubmitting)
            }
            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button("Take a photo", systemImage: "camera") { showCamera = true }.disabled(isProcessingPhoto)
            }
        case .text:
            ImportTextPanelView(
                customTitle: $customTitle,
                pastedText: $pastedText,
                onPasteText: pasteTextFromClipboard
            )
        }
    }

    private func pasteURLFromClipboard(_ text: String) {
        MeekerHaptics.lightTap()
        errorMessage = nil
        let clip = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clip.isEmpty else {
            errorMessage = "Clipboard is empty — copy a web or YouTube link first."
            return
        }
        urlText = clip
    }

    private func pasteTextFromClipboard(_ text: String) {
        MeekerHaptics.lightTap()
        errorMessage = nil
        let clip = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clip.isEmpty else {
            errorMessage = "Clipboard is empty."
            return
        }
        if pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pastedText = clip
        } else {
            pastedText += "\n\n\(clip)"
        }
    }

    private func handleFileImportResult(_ result: Result<[URL], Error>) {
        errorMessage = nil
        switch result {
        case .failure(let error):
            errorMessage = "Could not open file: \(error.localizedDescription)"
        case .success(let urls):
            guard let url = urls.first else { return }
            do {
                selectedFile = try ImportSourceFormatting.loadSelectedFile(from: url, allowAudio: true)
                MeekerHaptics.actionApproved()
            } catch let validationError as ImportValidationError {
                MeekerHaptics.warning()
                errorMessage = validationError.localizedDescription
            } catch {
                MeekerHaptics.warning()
                errorMessage = "Could not read file: \(error.localizedDescription)"
            }
        }
    }

    private func loadSelectedPhoto(_ item: PhotosPickerItem?) {
        guard let item else { return }
        errorMessage = nil
        isProcessingPhoto = true
        Task {
            defer { isProcessingPhoto = false }
            do {
                guard let rawData = try await item.loadTransferable(type: Data.self), !rawData.isEmpty else {
                    errorMessage = "Could not load photo data."
                    return
                }
                let processed = await Task.detached(priority: .userInitiated) {
                    DocumentPhotoProcessor.process(rawData)
                }.value
                guard let processed else {
                    MeekerHaptics.warning()
                    errorMessage = "Photo could not be compressed under 4 MB. Try a clearer crop."
                    return
                }
                selectedPhoto = processed
                MeekerHaptics.lightTap()
            } catch {
                MeekerHaptics.warning()
                errorMessage = "Could not load photo: \(error.localizedDescription)"
            }
        }
    }

    private func buildPreparedPayload() -> Result<PreparedSourcePayload, Error> {
        let trimmedTitle = customTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let optTitle = trimmedTitle.isEmpty ? nil : trimmedTitle

        switch mode {
        case .url:
            guard let cleanURL = ImportSourceFormatting.normalizedURLString(urlText) else {
                return .failure(ImportValidationError.invalidURL)
            }
            let kind: UserSourceKind = ImportSourceFormatting.isYouTubeURL(cleanURL) ? .youtube : .url
            return .success(
                PreparedSourcePayload(
                    kind: kind,
                    url: cleanURL,
                    fileName: nil,
                    mimeType: nil,
                    dataBase64: nil,
                    text: nil,
                    title: optTitle
                )
            )

        case .file:
            guard let file = selectedFile else {
                return .failure(ImportValidationError.missingFile)
            }
            if file.kind == .pdf || file.kind == .pptx || file.kind == .docx || file.kind == .audio {
                return .success(
                    PreparedSourcePayload(
                        kind: file.kind,
                        url: nil,
                        fileName: file.fileName,
                        mimeType: file.mimeType,
                        dataBase64: file.data.base64EncodedString(),
                        text: nil,
                        title: optTitle
                    )
                )
            }
            if let decodedText = file.utf8Text, !decodedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .success(
                    PreparedSourcePayload(
                        kind: file.kind,
                        url: nil,
                        fileName: file.fileName,
                        mimeType: file.mimeType,
                        dataBase64: nil,
                        text: decodedText,
                        title: optTitle
                    )
                )
            }
            return .success(
                PreparedSourcePayload(
                    kind: file.kind,
                    url: nil,
                    fileName: file.fileName,
                    mimeType: file.mimeType,
                    dataBase64: file.data.base64EncodedString(),
                    text: nil,
                    title: optTitle
                )
            )

        case .photo:
            guard let photo = selectedPhoto else {
                return .failure(ImportValidationError.missingPhoto)
            }
            return .success(
                PreparedSourcePayload(
                    kind: .image,
                    url: nil,
                    fileName: photo.fileName,
                    mimeType: "image/jpeg",
                    dataBase64: photo.data.base64EncodedString(),
                    text: nil,
                    title: optTitle
                )
            )

        case .text:
            let trimmed = pastedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 12 else {
                return .failure(ImportValidationError.textTooShort)
            }
            return .success(
                PreparedSourcePayload(
                    kind: .text,
                    url: nil,
                    fileName: nil,
                    mimeType: "text/plain",
                    dataBase64: nil,
                    text: trimmed,
                    title: optTitle
                )
            )
        }
    }

    private func handleSubmit() {
        guard !isSubmitting, !showPages, sketch == nil else { return }
        errorMessage = nil
        let built = buildPreparedPayload()
        let payload: PreparedSourcePayload
        switch built {
        case .success(let value):
            payload = value
        case .failure(let error):
            MeekerHaptics.warning()
            errorMessage = error.localizedDescription
            return
        }

        isSubmitting = true
        MeekerHaptics.lightTap()

        if let reportId = targetReportId, let existingItem = targetItem {
            Task {
                await submitAttach(payload: payload, to: existingItem, reportId: reportId)
            }
        } else {
            let trimmedInstructions = instructionsText.trimmingCharacters(in: .whitespacesAndNewlines)
            let optInstructions = trimmedInstructions.isEmpty ? nil : trimmedInstructions
            let chosenStudio = postImportAction
            Task {
                await submitNewImport(
                    payload: payload,
                    instructions: optInstructions,
                    studioAction: chosenStudio
                )
            }
        }
    }

    @inline(never)
    private func submitAttach(
        payload: PreparedSourcePayload,
        to item: ActionItem,
        reportId: String
    ) async {
        defer { isSubmitting = false }
        do {
            _ = try await model.attachUserSource(
                to: item,
                reportId: reportId,
                kind: payload.kind,
                url: payload.url,
                fileName: payload.fileName,
                mimeType: payload.mimeType,
                dataBase64: payload.dataBase64,
                text: payload.text,
                title: payload.title
            )
            MeekerHaptics.actionApproved()
            dismiss()
        } catch {
            MeekerHaptics.warning()
            errorMessage = error.localizedDescription
        }
    }

    @inline(never)
    private func submitNewImport(
        payload: PreparedSourcePayload,
        instructions: String?,
        studioAction: PostImportStudioAction
    ) async {
        defer { isSubmitting = false }
        do {
            let result = try await model.ingestUserSource(
                kind: payload.kind,
                url: payload.url,
                fileName: payload.fileName,
                mimeType: payload.mimeType,
                dataBase64: payload.dataBase64,
                text: payload.text,
                title: payload.title,
                instructions: instructions
            )
            let importedItem = result.item
            if studioAction != .importOnly {
                Self.launchPostImportStudio(
                    action: studioAction,
                    model: model,
                    item: importedItem,
                    report: result.report
                )
            }
            MeekerHaptics.actionApproved()
            onImportedNewItem?(importedItem)
            dismiss()
        } catch {
            MeekerHaptics.warning()
            errorMessage = error.localizedDescription
        }
    }

    @inline(never)
    private static func launchPostImportStudio(
        action: PostImportStudioAction,
        model: MeekerAppModel,
        item: ActionItem,
        report: WhitePaperReport
    ) {
        Task { @MainActor in
            do {
                switch action {
                case .importOnly:
                    return
                case .tutorial:
                    await model.generateTutorial(
                        for: report.id,
                        style: ReportStyle.academic.rawValue,
                        visualThemeId: model.preferences.defaultTutorialThemeId,
                        learnerName: model.preferences.defaultTutorialLearnerName,
                        subject: .auto,
                        coachingMode: model.preferences.defaultTutorialCoachingMode,
                        forceRegenerate: false
                    )
                case .studyDeck:
                    _ = await model.generateStudyDeck(
                        for: report.id,
                        subject: .auto,
                        cardCount: 18,
                        visualThemeId: model.preferences.defaultTutorialThemeId,
                        instructions: nil,
                        protocolStandard: nil,
                        force: false
                    )
                case .interactiveExplainer:
                    _ = await model.generateInteractiveExplainer(
                        for: report.id,
                        domain: .auto,
                        visualThemeId: nil,
                        instructions: nil,
                        sourceVariantId: nil,
                        force: false
                    )
                case .knowledgeMap:
                    _ = await model.generateKnowledgeMap(
                        for: report.id,
                        mode: nil,
                        visualThemeId: nil,
                        instructions: nil,
                        force: false
                    )
                case .practiceExam:
                    _ = await model.generatePracticeExam(
                        for: report.id,
                        mode: .midterm,
                        subject: .auto,
                        instructions: nil,
                        force: false
                    )
                case .decisionMatrix:
                    _ = await model.generateDecisionMatrix(
                        for: report.id,
                        visualThemeId: nil,
                        instructions: nil,
                        force: false
                    )
                case .video:
                    _ = try await model.startVideo(for: item)
                case .parallaxStory:
                    await model.generateParallaxStory(
                        for: report.id,
                        style: report.style.rawValue,
                        visualThemeId: model.preferences.defaultInfographicThemeId ?? model.preferences.defaultVideoThemeId,
                        forceRegenerate: false
                    )
                case .infographic:
                    try await model.startInfographic(for: item, report: report)
                case .whitePaper:
                    // Generate from the imported project without starting a new web search.
                    await model.generateWhitePaperVariant(
                        for: report.id,
                        style: report.style.rawValue,
                        editorialVoice: model.preferences.editorialVoice.rawValue
                    )
                case .slides:
                    try await model.startGoogleSlidesDeck(for: item, report: report)
                case .sheet:
                    try await model.startGoogleSheet(for: item, report: report)
                }
            } catch {
                MeekerHaptics.warning()
                model.showToast("Could not start \(action.label): \(error.localizedDescription)")
            }
        }
    }
}

private enum ImportValidationError: LocalizedError {
    case invalidURL
    case missingFile
    case missingPhoto
    case textTooShort
    case emptyFile
    case fileTooLarge(sizeLabel: String, limitMB: Int)
    case audioNotSupportedHere

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Enter a valid web article or YouTube URL (e.g., https://...)."
        case .missingFile:
            return "Choose a PowerPoint (.pptx), Word (.docx), PDF, lecture audio, Markdown, or text file first."
        case .missingPhoto:
            return "Pick a document or whiteboard photo first."
        case .textTooShort:
            return "Paste at least a sentence of notes or text (12+ characters)."
        case .emptyFile:
            return "Selected file is empty."
        case .fileTooLarge(let sizeLabel, let limitMB):
            return "File is too large (\(sizeLabel)). Maximum supported size is \(limitMB) MB."
        case .audioNotSupportedHere:
            return "Choose a PDF, Word (.docx), PowerPoint (.pptx), text, or Markdown syllabus file."
        }
    }
}

// MARK: - Private Subviews for ImportSourceSheet

private struct ImportModeHeaderCard: View {
    let isAttachMode: Bool
    @Binding var selectedMode: ImportSourceMode

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(isAttachMode ? "Add to this project" : "Start with your sources")
                .font(.title2.bold())
            Text(isAttachMode
                 ? "Attach Canvas PowerPoints (.pptx), Word worksheets (.docx), PDFs, photos, YouTube links, lecture audio (.m4a/.mp3), or text."
                 : "Drop Canvas PowerPoints (.pptx), Word worksheets (.docx), PDFs, photos, YouTube links, or lecture audio (.m4a/.mp3). Web research stays off until you add it.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("Source Type", selection: $selectedMode) {
                ForEach(ImportSourceMode.allCases) { item in
                    Text(item.pickerLabel).tag(item)
                }
            }
            .pickerStyle(.segmented)
        }
    }
}

private struct ImportURLPanelView: View {
    @Binding var urlText: String
    @Binding var customTitle: String
    let onPasteURL: (String) -> Void

    private var isYouTube: Bool {
        ImportSourceFormatting.isYouTubeURL(urlText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: isYouTube ? "play.rectangle.fill" : "globe")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(isYouTube ? Color(red: 0.86, green: 0.14, blue: 0.14) : MeekerTheme.cobalt)
                Text("Article or YouTube link")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                Spacer()
                PasteButton(payloadType: String.self) { values in
                    onPasteURL(values.joined(separator: "\n"))
                }
                .controlSize(.small)
            }

            HStack(spacing: 6) {
                TextField("https://example.com/article or youtu.be/...", text: $urlText)
                    .font(.subheadline)
                    .meekerPaste()
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.done)

                if !urlText.isEmpty {
                    Button {
                        urlText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear URL")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(
                        isYouTube
                            ? Color(red: 0.86, green: 0.14, blue: 0.14).opacity(0.45)
                            : Color.primary.opacity(0.1),
                        lineWidth: 1
                    )
            )

            if isYouTube {
                HStack(spacing: 6) {
                    Image(systemName: "play.rectangle.fill")
                        .font(.caption2.weight(.bold))
                    Text("YouTube Video Detected")
                        .font(.caption2.weight(.bold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color(red: 0.86, green: 0.14, blue: 0.14).opacity(0.14), in: Capsule())
                .foregroundStyle(Color(red: 0.86, green: 0.14, blue: 0.14))
            }

            TextField("Custom title (optional)", text: $customTitle)
                .font(.caption)
                .meekerPaste()
                .padding(.horizontal, 11)
                .padding(.vertical, 8.5)
                .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(13)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct ImportFilePanelView: View {
    let selectedFile: SelectedFileAttachment?
    @Binding var customTitle: String
    let onMakePDF: () -> Void
    let onChooseFile: () -> Void
    let onClearFile: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                Image(systemName: "doc.richtext.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.coral)
                Text("Slides, Docs, PDFs, Audio or Notes")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                Spacer()
                Text("18 MB · 24 MB audio")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            if let file = selectedFile {
                HStack(spacing: 10) {
                    Image(systemName: file.kind.iconName)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(ImportSourceFormatting.accentColor(for: file.kind))
                        .frame(width: 38, height: 38)
                        .background(
                            ImportSourceFormatting.accentColor(for: file.kind).opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.fileName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text("\(file.kind.displayName) · \(ImportSourceFormatting.byteCountLabel(file.byteSize))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)

                    Button(action: onClearFile) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove selected file")
                }
                .padding(10)
                .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                Button(action: onChooseFile) {
                    Label("Replace file", systemImage: "folder")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8.5)
                        .background(MeekerTheme.amber.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(MeekerTheme.amber)
                }
                .buttonStyle(.plain)
            } else {
                Button(action: onChooseFile) {
                    VStack(spacing: 7) {
                        Image(systemName: "doc.badge.plus")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(MeekerTheme.amber)
                        Text("Choose PPTX, DOCX, PDF or Audio")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Canvas PowerPoints (.pptx), Word worksheets (.docx), PDFs, lecture audio (.m4a/.mp3/.wav), or .txt/.md notes")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
                    .padding(.horizontal, 12)
                    .background(MeekerTheme.amber.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                MeekerTheme.amber.opacity(0.45),
                                style: StrokeStyle(lineWidth: 1.3, dash: [6, 4])
                            )
                    )
                }
                .buttonStyle(.plain)
            }

            Button(action: onMakePDF) {
                Label("Make a PDF", systemImage: "doc.on.doc")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Combine photos or scanned pages into a single file.")
            .accessibilityIdentifier("file.pages")

            TextField("Custom title (optional)", text: $customTitle)
                .font(.caption)
                .meekerPaste()
                .padding(.horizontal, 11)
                .padding(.vertical, 8.5)
                .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(13)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

// MARK: - Scan or combine pages

private actor PageRenderer {
    static let shared = PageRenderer()

    func photo(_ url: URL) throws -> PageDocument.Page {
        try PageDocument.Page(photo: url)
    }

    func scan(_ image: UIImage) throws -> PageDocument.Page {
        try Task.checkCancellation()
        let size = image.size
        guard size.width > 0, size.height > 0 else { throw PageDocument.Failure.unreadable }
        let scale = min(image.scale, CGFloat(PageDocument.longEdge) / max(size.width, size.height))
        let bounds = CGRect(x: 0, y: 0, width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.preferredRange = .standard
        let upright = UIGraphicsImageRenderer(size: bounds.size, format: format).image { _ in
            image.draw(in: bounds)
        }
        guard let pixels = upright.cgImage else { throw PageDocument.Failure.unreadable }
        return try PageDocument.Page(pixels: pixels)
    }

    func pdf(_ pages: [PageDocument.Page]) throws -> Data {
        try PageDocument.pdf(pages)
    }
}

private struct PickedPage: Transferable {
    let page: PageDocument.Page

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .image) { received in
            let page = try await PageRenderer.shared.photo(received.file)
            return PickedPage(page: page)
        }
    }
}

private struct PageComposer: View {
    let replacing: Bool
    let onUse: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var pages: [PageDocument.Page] = []
    @State private var photos: [PhotosPickerItem] = []
    @State private var scanning = false
    @State private var preview: PageDocument.Page?
    @State private var job: Task<Void, Never>?
    @State private var message: String?

    private var available: Int { PageDocument.limit - pages.count }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if available > 0 {
                        #if canImport(VisionKit) && !targetEnvironment(macCatalyst)
                        if VNDocumentCameraViewController.isSupported {
                            Button("Scan pages", systemImage: "doc.viewfinder", action: openCamera)
                        }
                        #endif
                        PhotosPicker(
                            selection: $photos, maxSelectionCount: available,
                            selectionBehavior: .ordered, matching: .images
                        ) {
                            Label("Choose pages", systemImage: "photo.on.rectangle.angled")
                        }
                    }
                    if job != nil { ProgressView("Preparing PDF pages…") }
                    if let message { Text(message).foregroundStyle(.secondary) }
                } footer: {
                    if available == 0 {
                        Text("All \(PageDocument.limit) pages are in use. Remove a page to add another.")
                    } else if replacing {
                        Text("Your current file stays selected until you tap Replace File.")
                    } else {
                        Text("Choose up to \(PageDocument.limit) pages in reading order. Review them here before importing.")
                    }
                }

                if pages.isEmpty {
                    ContentUnavailableView(
                        "Make a PDF", systemImage: "doc.on.doc",
                        description: Text("Turn notes, receipts or whiteboards into a single source.")
                    )
                    .listRowBackground(Color.clear)
                } else {
                    Section("Page order") {
                        ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
                            row(page, at: index)
                        }
                    }
                }
            }
            .disabled(job != nil)
            .navigationTitle("PDF pages")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(job != nil)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        job?.cancel()
                        dismiss()
                    }
                    .accessibilityIdentifier("pages.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(replacing ? "Replace File" : "Create PDF") {
                        run {
                            let data = try await PageRenderer.shared.pdf(pages)
                            try Task.checkCancellation()
                            onUse(data)
                        }
                    }
                    .disabled(job != nil || pages.isEmpty)
                    .accessibilityIdentifier("pages.confirm")
                }
            }
            .sheet(item: $preview) { page in
                NavigationStack {
                    if let image = UIImage(data: page.jpeg) {
                        Image(uiImage: image).resizable().scaledToFit()
                            .accessibilityLabel("Page preview")
                            .toolbar {
                                ToolbarItem(placement: .confirmationAction) {
                                    Button("Done") { preview = nil }
                                }
                            }
                    }
                }
            }
            .onChange(of: photos) { _, selection in
                guard !selection.isEmpty else { return }
                photos = []
                add(count: selection.count) { index in
                    guard let transfer = try await selection[index].loadTransferable(type: PickedPage.self)
                    else { throw PageDocument.Failure.unreadable }
                    return transfer.page
                }
            }
            #if canImport(VisionKit) && !targetEnvironment(macCatalyst)
            .fullScreenCover(isPresented: $scanning) {
                PageScanner { outcome in
                    scanning = false
                    switch outcome {
                    case .cancelled: break
                    case .failed: message = "Scanning failed. Try again or choose photos."
                    case .complete(let scan):
                        add(count: scan.pageCount) { index in
                            try await PageRenderer.shared.scan(scan.imageOfPage(at: index))
                        }
                    }
                }
                .ignoresSafeArea()
            }
            #endif
            .onDisappear { job?.cancel() }
        }
    }

    private func row(_ page: PageDocument.Page, at index: Int) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout()) : AnyLayout(HStackLayout())
        return layout {
            Button {
                preview = page
            } label: {
                HStack {
                    if let image = UIImage(data: page.preview) {
                        Image(uiImage: image).resizable().scaledToFit()
                            .frame(width: 68, height: 80)
                            .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
                    }
                    Text("Page \(index + 1)").font(.headline)
                }
                .foregroundStyle(.primary)
            }
            .accessibilityLabel("Preview page \(index + 1)")
            .accessibilityIdentifier("pages.preview.\(index)")
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            HStack(spacing: 0) {
                Button { move(page, by: -1) } label: {
                    Image(systemName: "arrow.up").frame(width: 44, height: 44)
                }
                .disabled(index == 0)
                .accessibilityLabel("Move page \(index + 1) up")
                .accessibilityIdentifier("pages.up.\(index)")
                Button { move(page, by: 1) } label: {
                    Image(systemName: "arrow.down").frame(width: 44, height: 44)
                }
                .disabled(index + 1 == pages.count)
                .accessibilityLabel("Move page \(index + 1) down")
                .accessibilityIdentifier("pages.down.\(index)")
                Button(role: .destructive) {
                    pages.removeAll { $0.id == page.id }
                    message = nil
                } label: {
                    Image(systemName: "trash").frame(width: 44, height: 44)
                }
                .accessibilityLabel("Remove page \(index + 1)")
                .accessibilityIdentifier("pages.remove.\(index)")
            }
        }
        .buttonStyle(.borderless)
    }

    private func move(_ page: PageDocument.Page, by offset: Int) {
        guard let current = pages.firstIndex(where: { $0.id == page.id }),
              pages.indices.contains(current + offset) else { return }
        pages.swapAt(current, current + offset)
        MeekerHaptics.lightTap()
    }

    private func openCamera() {
        run {
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            try Task.checkCancellation()
            if allowed {
                scanning = true
            } else {
                message = "Allow camera access in Settings to scan, or choose photos instead."
            }
        }
    }

    private func add(count: Int, load: @escaping @MainActor (Int) async throws -> PageDocument.Page) {
        guard count > 0, count <= available else {
            message = "That selection won’t fit. You can add up to \(available) more."
            return
        }
        run {
            var batch: [PageDocument.Page] = []
            for index in 0..<count {
                try Task.checkCancellation()
                batch.append(try await load(index))
            }
            try Task.checkCancellation()
            pages += batch
        }
    }

    private func run(_ work: @escaping @MainActor () async throws -> Void) {
        guard job == nil else { return }
        message = nil
        job = Task {
            defer { job = nil }
            do {
                try Task.checkCancellation()
                try await work()
            } catch {
                if !Task.isCancelled {
                    message = "Couldn’t prepare those pages. Try smaller photos or a different selection."
                }
            }
        }
    }
}

#if canImport(VisionKit) && !targetEnvironment(macCatalyst)
private struct PageScanner: UIViewControllerRepresentable {
    // VisionKit supplies an immutable scan. Pass it once to the main actor before reading any page.
    enum Outcome: @unchecked Sendable {
        case complete(VNDocumentCameraScan), cancelled, failed
    }

    let receive: @MainActor @Sendable (Outcome) -> Void

    func makeCoordinator() -> Delegate { Delegate(receive: receive) }

    func makeUIViewController(context: Context) -> VNDocumentCameraViewController {
        let controller = VNDocumentCameraViewController()
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ controller: VNDocumentCameraViewController, context: Context) {}

    final class Delegate: NSObject, VNDocumentCameraViewControllerDelegate {
        let receive: @MainActor @Sendable (Outcome) -> Void

        init(receive: @escaping @MainActor @Sendable (Outcome) -> Void) {
            self.receive = receive
        }

        private func finish(_ outcome: Outcome) {
            Task { @MainActor [receive] in receive(outcome) }
        }

        func documentCameraViewControllerDidCancel(_ controller: VNDocumentCameraViewController) {
            finish(.cancelled)
        }

        func documentCameraViewController(_ controller: VNDocumentCameraViewController, didFailWithError error: Error) {
            finish(.failed)
        }

        func documentCameraViewController(
            _ controller: VNDocumentCameraViewController, didFinishWith scan: VNDocumentCameraScan
        ) {
            finish(.complete(scan))
        }
    }
}
#endif

// MARK: - PencilKit sources

private struct SketchPaper: Identifiable {
    let id = UUID()
    let original: SelectedPhotoAttachment?
    let image: UIImage?
    let size: CGSize

    init?(photo: SelectedPhotoAttachment?) {
        original = photo
        if let photo {
            guard let source = UIImage(data: photo.data), source.size.width > 0, source.size.height > 0 else {
                return nil
            }
            image = source
            let factor = 960 / max(source.size.width, source.size.height)
            size = CGSize(width: source.size.width * factor, height: source.size.height * factor)
        } else {
            image = nil
            size = CGSize(width: 720, height: 960)
        }
    }
}

private actor SketchRenderer {
    static let shared = SketchRenderer()

    func image(snapshot: Data, paper: CGSize, photo: UIImage?) -> SelectedPhotoAttachment? {
        guard !Task.isCancelled, let drawing = try? PKDrawing(data: snapshot),
              !drawing.strokes.isEmpty else { return nil }
        let bounds = CGRect(origin: .zero, size: paper)
        let scale = photo.map { max($0.size.width, $0.size.height) * $0.scale / max(paper.width, paper.height) } ?? 2
        var result: SelectedPhotoAttachment?
        // PencilKit can adapt ink to the current interface style. Match the white paper in the editor.
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            let marks = drawing.image(from: bounds, scale: scale)
            guard !Task.isCancelled else { return }
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = true
            format.preferredRange = .standard
            let image = UIGraphicsImageRenderer(size: paper, format: format).image { context in
                UIColor.white.setFill()
                context.fill(bounds)
                photo?.draw(in: bounds)
                marks.draw(in: bounds)
            }
            result = DocumentPhotoProcessor.process(image)
        }
        return result
    }
}

private enum SketchColor: String, CaseIterable {
    case midnight = "Midnight", ocean = "Teal", orange = "Orange", plum = "Plum"

    var color: UIColor {
        switch self {
        case .midnight: return UIColor(red: 0.09, green: 0.18, blue: 0.32, alpha: 1)
        case .ocean: return UIColor(red: 0.01, green: 0.48, blue: 0.45, alpha: 1)
        case .orange: return UIColor(red: 0.90, green: 0.28, blue: 0.04, alpha: 1)
        case .plum: return UIColor(red: 0.50, green: 0.22, blue: 0.69, alpha: 1)
        }
    }
}

private enum SketchTool: String, CaseIterable {
    case pen = "Pen", marker = "Marker", eraser = "Eraser"

    var symbol: String {
        switch self {
        case .pen: return "pencil.tip"
        case .marker: return "highlighter"
        case .eraser: return "eraser"
        }
    }
}

private final class SketchCanvas: PKCanvasView {
    // Keep undo scoped to strokes. The presenting form may have its own text edits.
    private let history = UndoManager()
    override var undoManager: UndoManager? { history }
}

@MainActor
private final class SketchSession: NSObject, ObservableObject, PKCanvasViewDelegate, UIPencilInteractionDelegate {
    let canvas = SketchCanvas()
    @Published private(set) var hasInk = false
    @Published private(set) var drawing = false
    @Published private(set) var tool = SketchTool.pen
    @Published private(set) var tone = SketchColor.midnight
    private var pencilState = ApplePencilToolState(initial: .pen)

    override init() {
        super.init()
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.overrideUserInterfaceStyle = .light
        canvas.drawingPolicy = .anyInput
        canvas.isScrollEnabled = false
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.accessibilityIdentifier = "sketch.canvas"
        canvas.accessibilityLabel = "Drawing area"
        canvas.delegate = self
        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = self
        canvas.addInteraction(pencilInteraction)
        select(.pen, color: .midnight)
    }

    func select(_ newTool: SketchTool, color: SketchColor) {
        tool = newTool
        tone = color
        pencilState.select(Self.coreTool(for: newTool))
        switch tool {
        case .pen: canvas.tool = PKInkingTool(.pen, color: color.color, width: 7)
        case .marker: canvas.tool = PKInkingTool(.marker, color: color.color, width: 28)
        case .eraser: canvas.tool = PKEraserTool(.vector)
        }
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        applyPencilPreference(UIPencilInteraction.preferredTapAction)
    }

    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        applyPencilPreference(UIPencilInteraction.preferredSqueezeAction)
    }

    private func applyPencilPreference(_ action: UIPencilPreferredAction) {
        let mapped: ApplePencilToolState.PreferredAction
        switch action {
        case .switchEraser: mapped = .switchEraser
        case .switchPrevious: mapped = .switchPrevious
        default: mapped = .ignore
        }
        let next = pencilState.handleGesture(preferredAction: mapped)
        let uiTool = Self.sketchTool(for: next)
        guard uiTool != tool else { return }
        select(uiTool, color: tone)
    }

    private static func coreTool(for tool: SketchTool) -> ApplePencilToolState.Tool {
        switch tool {
        case .pen: .pen
        case .marker: .marker
        case .eraser: .eraser
        }
    }

    private static func sketchTool(for tool: ApplePencilToolState.Tool) -> SketchTool {
        switch tool {
        case .pen: .pen
        case .marker: .marker
        case .eraser: .eraser
        }
    }

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) { drawing = true }
    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) { drawing = false }
    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        hasInk = !canvasView.drawing.strokes.isEmpty
    }
}

private struct SketchSurface: UIViewRepresentable {
    let paper: SketchPaper
    let canvas: SketchCanvas

    func makeUIView(context: Context) -> Board {
        let view = Board()
        view.size = paper.size
        view.canvas = canvas
        view.addSubview(canvas)
        return view
    }

    func updateUIView(_ uiView: Board, context: Context) {}

    final class Board: UIView {
        var size = CGSize.zero
        var canvas: SketchCanvas?

        override func layoutSubviews() {
            super.layoutSubviews()
            guard let canvas, bounds.width > 0, bounds.height > 0 else { return }
            // Resize the surface, never the stroke coordinates, during rotation and window changes.
            let scale = min(bounds.width / size.width, bounds.height / size.height)
            canvas.bounds = CGRect(origin: .zero, size: size)
            canvas.center = CGPoint(x: bounds.midX, y: bounds.midY)
            canvas.transform = CGAffineTransform(scaleX: scale, y: scale)
        }
    }
}

private struct SketchEditor: View {
    let paper: SketchPaper
    let onUse: (SelectedPhotoAttachment) -> Void

    private struct Preview: Identifiable {
        let id = UUID()
        let image: UIImage
        let attachment: SelectedPhotoAttachment
        let drawing: PKDrawing
    }

    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = SketchSession()
    @State private var preview: Preview?
    @State private var rendering: Task<Void, Never>?
    @State private var showDiscard = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                SketchSurface(paper: paper, canvas: session.canvas)
                    .aspectRatio(paper.size, contentMode: .fit)
                    .background {
                        if let image = paper.image {
                            Image(uiImage: image).resizable().scaledToFit().accessibilityHidden(true)
                        }
                    }
                    .background(.white)
                    .clipped()
                    .shadow(color: .black.opacity(0.13), radius: 9, y: 3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let error { Text(error).font(.callout) }
                palette
            }
            .padding(14)
            .background(MeekerTheme.groupedBackground)
            .disabled(rendering != nil)
            .overlay { if rendering != nil { ProgressView("Preparing preview…").padding().background(.regularMaterial) } }
            .navigationTitle(paper.image == nil ? "Sketch" : "Markup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if session.hasInk { showDiscard = true } else { dismiss() }
                    }
                    .accessibilityIdentifier("sketch.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Preview", action: render)
                        .disabled(!session.hasInk || session.drawing || rendering != nil)
                        .accessibilityIdentifier("sketch.preview")
                }
            }
            .confirmationDialog("Discard drawing?", isPresented: $showDiscard, titleVisibility: .visible) {
                Button("Discard drawing", role: .destructive) { dismiss() }
                Button("Keep editing", role: .cancel) {}
            }
            .sheet(item: $preview) { copy in
                NavigationStack {
                    VStack {
                        Image(uiImage: copy.image).resizable().scaledToFit()
                            .accessibilityLabel("Drawing preview")
                        Text("Only this flattened image will be attached.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding()
                    .navigationTitle("Preview")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Edit") { preview = nil }
                                .accessibilityIdentifier("sketch.edit")
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Use Image") {
                                guard copy.drawing == session.canvas.drawing else {
                                    preview = nil
                                    error = "Your drawing changed. Preview it again."
                                    return
                                }
                                onUse(copy.attachment)
                            }
                            .accessibilityIdentifier("sketch.use")
                        }
                    }
                }
            }
            .onDisappear { rendering?.cancel() }
        }
    }

    private var palette: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { tools; colors; history }
            VStack(spacing: 4) {
                HStack { tools; Spacer(); history }
                colors
            }
        }
        .disabled(session.drawing)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
    }

    private var tools: some View {
        HStack(spacing: 0) {
            ForEach(SketchTool.allCases, id: \.self) { tool in
                Button {
                    session.select(tool, color: session.tone)
                } label: {
                    Image(systemName: tool.symbol).font(.title3)
                        .frame(width: 44, height: 44)
                        .background(session.tool == tool ? Color.primary.opacity(0.10) : .clear, in: Circle())
                }
                .accessibilityLabel(tool.rawValue)
                .accessibilityAddTraits(tool == session.tool ? .isSelected : [])
            }
        }
        .fixedSize()
    }

    private var colors: some View {
        HStack(spacing: 0) {
            ForEach(SketchColor.allCases, id: \.self) { tone in
                Button {
                    session.select(session.tool == .eraser ? .pen : session.tool, color: tone)
                } label: {
                    Circle().fill(Color(uiColor: tone.color))
                        .frame(width: 29, height: 29)
                        .overlay {
                            if tone == session.tone {
                                Image(systemName: "checkmark").font(.system(size: 14, weight: .bold))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("\(tone.rawValue) ink")
                .accessibilityAddTraits(tone == session.tone ? .isSelected : [])
            }
        }
        .fixedSize()
    }

    private var history: some View {
        HStack(spacing: 0) {
            Button { session.canvas.undoManager?.undo() } label: {
                Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Undo stroke")
            .keyboardShortcut("z", modifiers: .command)
            .disabled(session.canvas.undoManager?.canUndo != true)
            Button { session.canvas.undoManager?.redo() } label: {
                Image(systemName: "arrow.uturn.forward").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Redo stroke")
            .keyboardShortcut("z", modifiers: [.command, .shift])
            .disabled(session.canvas.undoManager?.canRedo != true)
        }
        .fixedSize()
    }

    private func render() {
        guard rendering == nil, !session.drawing else { return }
        error = nil
        let drawing = session.canvas.drawing
        rendering = Task {
            defer { rendering = nil }
            // Older SDKs cannot share a PKDrawing between the renderer and the editor's preview.
            let snapshot = drawing.dataRepresentation()
            let result = await SketchRenderer.shared.image(snapshot: snapshot, paper: paper.size, photo: paper.image)
            guard !Task.isCancelled else { return }
            guard let result, let image = UIImage(data: result.data) else {
                error = "Couldn’t prepare the image. Try fewer strokes or a smaller photo."
                return
            }
            preview = Preview(image: image, attachment: result, drawing: drawing)
        }
    }
}

private struct ImportPhotoPanelView: View {
    @Binding var selectedPhotoItem: PhotosPickerItem?
    let selectedPhoto: SelectedPhotoAttachment?
    let isProcessing: Bool
    @Binding var customTitle: String
    let onSketch: () -> Void
    let onClearPhoto: () -> Void

    @State private var previewImage: UIImage?

    private var photoCacheKey: String {
        guard let photo = selectedPhoto else { return "" }
        return "importphoto::\(photo.fileName)::\(photo.byteSize)::\(photo.pixelWidth)x\(photo.pixelHeight)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                Image(systemName: "photo.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.sage)
                Text("Photo")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                Spacer()
                Text("Auto-optimized")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            if isProcessing {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MeekerTheme.sage)
                    Text("Preparing photo…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 18)
                .padding(.horizontal, 12)
                .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if let photo = selectedPhoto {
                let resolvedPhoto = previewImage ?? DecodedImageCache.shared.cachedImage(forKey: photoCacheKey)
                VStack(alignment: .leading, spacing: 9) {
                    if let uiImage = resolvedPhoto {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 210)
                            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                            )
                    }
                    Color.clear
                        .frame(height: 0)
                        .task(id: photoCacheKey) {
                            let img = await DecodedImageCache.shared.image(
                                forKey: photoCacheKey,
                                data: photo.data,
                                maxPixelDimension: 1200
                            )
                            if !Task.isCancelled {
                                previewImage = img
                            }
                        }

                    HStack(spacing: 8) {
                        Text("\(photo.pixelWidth)×\(photo.pixelHeight) · \(ImportSourceFormatting.byteCountLabel(photo.byteSize))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                            Text("Replace")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(MeekerTheme.sage.opacity(0.14), in: Capsule())
                                .foregroundStyle(MeekerTheme.sage)
                        }
                        Button(action: onClearPhoto) {
                            Text("Remove")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(MeekerTheme.coral.opacity(0.12), in: Capsule())
                                .foregroundStyle(MeekerTheme.coral)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    VStack(spacing: 7) {
                        Image(systemName: "photo.badge.plus")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(MeekerTheme.sage)
                        Text("Pick Photo from Library")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Charts, book pages, slides, or whiteboard notes (auto-scaled <= 4 MB)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
                    .padding(.horizontal, 12)
                    .background(MeekerTheme.sage.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                MeekerTheme.sage.opacity(0.45),
                                style: StrokeStyle(lineWidth: 1.3, dash: [6, 4])
                            )
                    )
                }
            }

            if !isProcessing {
                Button(action: onSketch) {
                    Label(selectedPhoto == nil ? "Draw a sketch" : "Mark up photo", systemImage: "pencil.tip.crop.circle")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("photo.sketch")
            }

            TextField("Custom title (optional)", text: $customTitle)
                .font(.caption)
                .meekerPaste()
                .padding(.horizontal, 11)
                .padding(.vertical, 8.5)
                .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .padding(13)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct ImportTextPanelView: View {
    @Binding var customTitle: String
    @Binding var pastedText: String
    let onPasteText: (String) -> Void

    private var wordsCount: Int {
        ImportSourceFormatting.wordCount(pastedText)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.amber)
                Text("Notes, article or transcript")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                Spacer()
                if wordsCount > 0 {
                    Text(ImportSourceFormatting.formattedWords(wordsCount))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                PasteButton(payloadType: String.self) { values in
                    onPasteText(values.joined(separator: "\n"))
                }
                .controlSize(.small)
            }

            TextField("Title (optional)", text: $customTitle)
                .font(.subheadline)
                .meekerPaste()
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            ZStack(alignment: .topLeading) {
                if pastedText.isEmpty {
                    Text("Paste meeting notes, article excerpts, memos, or raw transcripts...")
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                }
                TextEditor(text: $pastedText)
                    .accessibilityIdentifier("import.text")
                    .font(.subheadline)
                    .meekerPaste()
                    .frame(minHeight: 145)
                    .padding(6)
                    .scrollContentBackground(.hidden)
            }
            .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(MeekerTheme.amber.opacity(0.25), lineWidth: 1)
            )
        }
        .padding(13)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct ImportFocusInstructionsCard: View {
    @Binding var instructionsText: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Focus angle (optional)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField(
                "e.g., Focus on financials, risks, and action items",
                text: $instructionsText,
                axis: .vertical
            )
            .meekerPaste()
            .font(.subheadline)
            .lineLimit(1...3)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }
}

private struct PostImportStudioStripView: View {
    @Binding var selected: PostImportStudioAction

    var body: some View {
        LabeledContent("After import") {
            Picker("After import", selection: $selected) {
                ForEach(PostImportStudioAction.allCases) { option in
                    Label(option.label, systemImage: option.iconName).tag(option)
                }
            }
            .labelsHidden()
            .tint(MeekerTheme.amber)
        }
        .padding(12)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12))
    }
}

private struct ImportSubmittingBanner: View {
    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
                .tint(MeekerTheme.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text("Reading your source…")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text("Preparing a summary and key passages.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(MeekerTheme.amber.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(MeekerTheme.amber.opacity(0.28), lineWidth: 1)
        )
    }
}

private struct ImportErrorBanner: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.caption.weight(.medium))
            .foregroundStyle(MeekerTheme.coral)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(11)
            .background(MeekerTheme.coral.opacity(0.1), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(MeekerTheme.coral.opacity(0.3), lineWidth: 1)
            )
    }
}

private struct ImportSubmitButton: View {
    let title: String
    let accent: Color
    let isSubmitting: Bool
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if isSubmitting {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white)
                } else {
                    Image(systemName: "sparkles")
                        .font(.subheadline.weight(.bold))
                }
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .font(.subheadline.weight(.bold))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 13)
            .background(
                isEnabled ? accent : Color.secondary.opacity(0.32),
                in: RoundedRectangle(cornerRadius: 13, style: .continuous)
            )
            .foregroundStyle(.white)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
    }
}

// MARK: - 2. Attached Sources Strip View (for ResearchReportSheet)

struct AttachedSourcesStripView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let sources: [UserSourceAttachment]
    let canAddMore: Bool
    let onAddSource: () -> Void
    let onDeleteSource: (String) -> Void

    @State private var expandedSourceIds: Set<String> = []
    @State private var pendingDeleteSource: UserSourceAttachment?

    var body: some View {
        Group {
            if sources.isEmpty {
                emptyAttachButton
            } else {
                populatedCard
            }
        }
        .confirmationDialog(
            "Remove Imported Source?",
            isPresented: Binding(
                get: { pendingDeleteSource != nil },
                set: { if !$0 { pendingDeleteSource = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = pendingDeleteSource {
                Button("Remove \"\(target.title)\"", role: .destructive) {
                    let targetId = target.id
                    pendingDeleteSource = nil
                    expandedSourceIds.remove(targetId)
                    MeekerHaptics.lightTap()
                    onDeleteSource(targetId)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteSource = nil
            }
        } message: {
            Text("This removes the attached source from this research report.")
        }
    }

    private var emptyAttachButton: some View {
        Button(action: onAddSource) {
            HStack(spacing: 8) {
                Image(systemName: "paperclip.badge.ellipsis")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.amber)
                Text("+ Attach PPTX, DOCX, PDF, Audio or Link")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.86)
                Spacer(minLength: 4)
                Image(systemName: "plus.circle.fill")
                    .font(.subheadline)
                    .foregroundStyle(MeekerTheme.amber)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(MeekerTheme.amber.opacity(0.24), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Attach PowerPoint, Word document, PDF, lecture audio, web article, or YouTube source to this report")
    }

    private var populatedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "doc.on.doc.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.amber)
                    .frame(width: 26, height: 26)
                    .background(MeekerTheme.amber.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    Text("Imported Sources (\(sources.count))")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                    Text("Grounded across Tutorials, Study Decks, Slides, Sheets, Infographics & Video")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if canAddMore {
                    Button(action: onAddSource) {
                        HStack(spacing: 3.5) {
                            Image(systemName: "plus")
                                .font(.caption2.weight(.bold))
                            Text("Add Source")
                                .font(.caption2.weight(.bold))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5.5)
                        .background(MeekerTheme.amber.opacity(0.15), in: Capsule())
                        .foregroundStyle(MeekerTheme.amber)
                        .higTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel("Add another source to this report")
                }
            }

            VStack(spacing: 8) {
                ForEach(sources) { source in
                    AttachedSourceRowView(
                        source: source,
                        isExpanded: expandedSourceIds.contains(source.id),
                        onToggleExpand: {
                            MeekerHaptics.lightTap()
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                                if expandedSourceIds.contains(source.id) {
                                    expandedSourceIds.remove(source.id)
                                } else {
                                    expandedSourceIds.insert(source.id)
                                }
                            }
                        },
                        onRequestDelete: {
                            MeekerHaptics.lightTap()
                            pendingDeleteSource = source
                        }
                    )
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(MeekerTheme.amber.opacity(0.28), lineWidth: 1)
        )
    }
}

private struct AttachedSourceRowView: View {
    let source: UserSourceAttachment
    let isExpanded: Bool
    let onToggleExpand: () -> Void
    let onRequestDelete: () -> Void

    private var kindAccent: Color {
        ImportSourceFormatting.accentColor(for: source.kind)
    }

    private var keyPoints: [String] {
        (source.keyPoints ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var hasDetails: Bool {
        !source.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !keyPoints.isEmpty
    }

    private var externalURL: URL? {
        ExternalWebURL.validated(source.url)
    }

    private var subtitleLine: String {
        var parts: [String] = [source.kind.shortLabel]
        if source.wordCount > 0 {
            parts.append("\(source.wordCount) words")
        }
        if let bytes = source.byteSize, bytes > 0 {
            parts.append(ImportSourceFormatting.byteCountLabel(bytes))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 9) {
                Button {
                    if hasDetails {
                        onToggleExpand()
                    }
                } label: {
                    HStack(alignment: .center, spacing: 9) {
                        Image(systemName: source.kind.iconName)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(kindAccent)
                            .frame(width: 28, height: 28)
                            .background(kindAccent.opacity(0.13), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                        VStack(alignment: .leading, spacing: 1.5) {
                            Text(source.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)

                            Text(subtitleLine)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!hasDetails)

                if let externalURL {
                    Link(destination: externalURL) {
                        Image(systemName: "arrow.up.right.square")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MeekerTheme.cobalt)
                            .higTouchTarget()
                    }
                    .hoverEffect(.highlight)
                    .accessibilityLabel("Open \(source.title) link")
                }

                if hasDetails {
                    Button(action: onToggleExpand) {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .higTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel(isExpanded ? "Hide source details" : "Show source summary and key points")
                }

                Button(action: onRequestDelete) {
                    Image(systemName: "trash")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(MeekerTheme.coral.opacity(0.85))
                        .higTouchTarget()
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel("Remove \(source.title)")
            }

            if isExpanded && hasDetails {
                VStack(alignment: .leading, spacing: 6) {
                    let cleanSummary = source.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !cleanSummary.isEmpty {
                        Text(cleanSummary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if !keyPoints.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(keyPoints.enumerated()), id: \.offset) { _, point in
                                HStack(alignment: .top, spacing: 6) {
                                    Circle()
                                        .fill(MeekerTheme.amber)
                                        .frame(width: 4.5, height: 4.5)
                                        .padding(.top, 5)
                                    Text(point)
                                        .font(.caption2)
                                        .foregroundStyle(.primary.opacity(0.88))
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
                .padding(.top, 2)
                .padding(.leading, 37)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(9)
        .background(MeekerTheme.groupedBackground.opacity(0.75), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }
}

// MARK: - 3. Week-1 Course Syllabus Auto-Importer Sheet

private enum SyllabusInputMode: String, CaseIterable, Identifiable {
    case file
    case photo
    case text

    var id: String { rawValue }

    var label: String {
        switch self {
        case .file: return "File"
        case .photo: return "Photo / Scan"
        case .text: return "Paste Text"
        }
    }
}

private enum SyllabusFormatting {
    static let allowedSyllabusTypes: [UTType] = ImportSourceFormatting.allowedClassroomFileTypes(includeAudio: false)

    static func displayCourseTitle(for result: SyllabusImportResult, overrideName: String) -> String {
        let trimmedOverride = overrideName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedOverride.isEmpty {
            return trimmedOverride
        }
        let name = result.courseName.trimmingCharacters(in: .whitespacesAndNewlines)
        let code = result.courseCode?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !code.isEmpty && !name.lowercased().hasPrefix(code.lowercased()) {
            return "\(code) — \(name)"
        }
        return name.isEmpty ? (code.isEmpty ? "Imported Course" : code) : name
    }

    static func parseISODate(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let datePart = String(trimmed.prefix(10))
        let parts = datePart.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]),
              let day = Int(parts[2]),
              year >= 2000 && year <= 2100,
              month >= 1 && month <= 12,
              day >= 1 && day <= 31 else {
            return nil
        }
        var comps = DateComponents()
        comps.calendar = Calendar.current
        comps.year = year
        comps.month = month
        comps.day = day
        comps.hour = 12
        return comps.date
    }

    static func formattedDateBadge(_ raw: String) -> (month: String, day: String, fullLabel: String, relativeLabel: String?) {
        guard let date = parseISODate(raw) else {
            let clean = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return (month: "DATE", day: clean.isEmpty ? "—" : String(clean.prefix(6)), fullLabel: clean.isEmpty ? "TBD" : clean, relativeLabel: nil)
        }
        let month = date.formatted(.dateTime.month(.abbreviated)).uppercased()
        let day = date.formatted(.dateTime.day())
        let full = date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())

        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let target = cal.startOfDay(for: date)
        let diff = cal.dateComponents([.day], from: today, to: target).day
        let relative: String?
        if let diff {
            if diff == 0 {
                relative = "Today"
            } else if diff == 1 {
                relative = "Tomorrow"
            } else if diff > 1 && diff <= 180 {
                relative = "In \(diff)d"
            } else if diff == -1 {
                relative = "Yesterday"
            } else if diff < -1 && diff >= -30 {
                relative = "\(-diff)d ago"
            } else {
                relative = nil
            }
        } else {
            relative = nil
        }
        return (month: month, day: day, fullLabel: full, relativeLabel: relative)
    }

    static func milestoneKindDisplay(_ rawKind: String) -> (label: String, icon: String, color: Color) {
        switch rawKind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "final":
            return ("Final", "flag.checkered", MeekerTheme.coral)
        case "midterm":
            return ("Midterm", "exclamationmark.circle.fill", MeekerTheme.coral)
        case "exam":
            return ("Exam", "doc.text.magnifyingglass", MeekerTheme.amber)
        case "practical":
            return ("Practical", "stethoscope", TutorialStudioPalette.teal)
        case "quiz":
            return ("Quiz", "checkmark.circle.fill", MeekerTheme.cobalt)
        case "project":
            return ("Project", "hammer.fill", MeekerTheme.sage)
        case "deadline":
            return ("Deadline", "calendar.badge.exclamationmark", MeekerTheme.amber)
        default:
            let pretty = rawKind.trimmingCharacters(in: .whitespacesAndNewlines)
            return (pretty.isEmpty ? "Milestone" : pretty.capitalized, "calendar", MeekerTheme.cobalt)
        }
    }

    static func weightBadge(_ weight: Double?) -> String? {
        guard let weight, weight > 0 else { return nil }
        if abs(weight - weight.rounded()) < 0.05 {
            return "\(Int(weight.rounded()))%"
        }
        return String(format: "%.1f%%", weight)
    }

    static func subjectAccent(_ subject: TutorialSubject) -> Color {
        switch subject {
        case .chemistry, .stem: return TutorialStudioPalette.teal
        case .math: return MeekerTheme.cobalt
        case .coding: return MeekerTheme.sage
        case .emergencyCare: return MeekerTheme.coral
        case .filmMedia: return MeekerTheme.slidesGold
        case .humanities, .auto: return MeekerTheme.amber
        }
    }
}

struct CourseSyllabusImporterSheet: View {
    private let explicitModel: MeekerAppModel?
    let onImported: ((SyllabusImportResult) -> Void)?

    @Environment(MeekerAppModel.self) private var envModel: MeekerAppModel?
    @Environment(\.dismiss) private var dismiss

    @State private var inputMode: SyllabusInputMode = .file
    @State private var selectedFile: SelectedFileAttachment?
    @State private var showFileImporter = false
    @State private var showPageComposer = false

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var selectedPhoto: SelectedPhotoAttachment?
    @State private var showCamera = false
    @State private var isProcessingPhoto = false

    @State private var pastedText: String = ""
    @State private var courseNameOverride: String = ""
    @State private var createStudyDeck: Bool = false

    @State private var previewResult: SyllabusImportResult?
    @State private var showAllTopics = false
    @State private var isAnalyzing = false
    @State private var isCreating = false
    @State private var errorMessage: String?

    init(onImported: ((SyllabusImportResult) -> Void)? = nil) {
        self.explicitModel = nil
        self.onImported = onImported
    }

    init(model: MeekerAppModel, onImported: ((SyllabusImportResult) -> Void)? = nil) {
        self.explicitModel = model
        self.onImported = onImported
    }

    private var resolvedModel: MeekerAppModel? {
        explicitModel ?? envModel
    }

    private var isBusy: Bool {
        isAnalyzing || isCreating
    }

    private var hasSyllabusSource: Bool {
        switch inputMode {
        case .file:
            return selectedFile != nil
        case .photo:
            return selectedPhoto != nil
        case .text:
            return pastedText.trimmingCharacters(in: .whitespacesAndNewlines).count >= 24
        }
    }

    private var canAnalyze: Bool {
        !isBusy && !isProcessingPhoto && !showPageComposer && hasSyllabusSource && resolvedModel != nil
    }

    private var canCommit: Bool {
        !isBusy && previewResult != nil && resolvedModel != nil
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    SyllabusStepIndicatorBar(
                        isReviewStep: previewResult != nil,
                        canReturnToStep1: !isBusy,
                        onTapStep1: {
                            MeekerHaptics.lightTap()
                            errorMessage = nil
                            previewResult = nil
                        }
                    )

                    if let preview = previewResult {
                        reviewStepContent(preview)
                    } else {
                        pickStepContent
                    }

                    if let errorMessage, !errorMessage.isEmpty {
                        ImportErrorBanner(message: errorMessage)
                    }
                }
                .padding(16)
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle(previewResult == nil ? "Import Course Syllabus" : "Review Syllabus Plan")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isBusy)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    if previewResult != nil {
                        Button("Back") {
                            MeekerHaptics.lightTap()
                            errorMessage = nil
                            previewResult = nil
                        }
                        .disabled(isBusy)
                    } else {
                        Button("Cancel") { dismiss() }
                            .disabled(isBusy)
                    }
                }
                if previewResult != nil {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Cancel") { dismiss() }
                            .disabled(isBusy)
                    }
                }
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: SyllabusFormatting.allowedSyllabusTypes,
                allowsMultipleSelection: false
            ) { result in
                handleSyllabusFileImport(result)
            }
            .sheet(isPresented: $showPageComposer) {
                PageComposer(replacing: selectedFile != nil) { data in
                    guard showPageComposer, !isBusy else { return }
                    selectedFile = SelectedFileAttachment(
                        kind: .pdf,
                        fileName: "Scanned Syllabus.pdf",
                        mimeType: "application/pdf",
                        data: data,
                        utf8Text: nil
                    )
                    inputMode = .file
                    errorMessage = nil
                    showPageComposer = false
                }
            }
            .fullScreenCover(isPresented: $showCamera) {
                SourceCamera { image in
                    showCamera = false
                    guard let image else { return }
                    isProcessingPhoto = true
                    errorMessage = nil
                    Task {
                        let processed = await Task.detached(priority: .userInitiated) {
                            DocumentPhotoProcessor.process(image)
                        }.value
                        selectedPhoto = processed
                        if processed == nil {
                            errorMessage = "Try a smaller photo or a closer crop of the syllabus page."
                        }
                        isProcessingPhoto = false
                    }
                }
                .ignoresSafeArea()
            }
            .onChange(of: selectedPhotoItem) { _, newItem in
                loadSyllabusPhoto(newItem)
            }
            .onChange(of: inputMode) { _, _ in
                errorMessage = nil
                MeekerHaptics.lightTap()
            }
        }
        .macSpaciousSheetSizing()
    }

    // MARK: - Step 1: Pick Syllabus

    @ViewBuilder
    private var pickStepContent: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Week-1 Course Auto-Setup")
                .font(.title2.bold())
            Text("Drop a syllabus PDF, Word doc (.docx), PowerPoint (.pptx), scan, or pasted text. Meeker extracts exam dates, grading rules, and weekly topics for your review first.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("Syllabus Input", selection: $inputMode) {
                ForEach(SyllabusInputMode.allCases) { item in
                    Text(item.label).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .padding(.top, 2)
        }

        switch inputMode {
        case .file:
            syllabusFileCard
        case .photo:
            syllabusPhotoCard
        case .text:
            syllabusTextCard
        }

        syllabusOptionsCard

        if isAnalyzing {
            SyllabusProgressBanner(
                title: "Analyzing syllabus…",
                subtitle: "Extracting course metadata, exam dates, % weights, grade rules, and weekly topics."
            )
        }

        ImportSubmitButton(
            title: isAnalyzing ? "Analyzing Syllabus…" : "Analyze Syllabus",
            accent: TutorialStudioPalette.teal,
            isSubmitting: isAnalyzing,
            isEnabled: canAnalyze,
            action: {
                Task { await runAnalyzeSyllabus() }
            }
        )
    }

    private var syllabusFileCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text.magnifyingglass")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(TutorialStudioPalette.teal)
                Text("PDF, Word (.docx), PowerPoint (.pptx) or Notes")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                Spacer()
                Text("Up to 18 MB")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            if let file = selectedFile {
                HStack(spacing: 10) {
                    Image(systemName: file.kind.iconName)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(ImportSourceFormatting.accentColor(for: file.kind))
                        .frame(width: 38, height: 38)
                        .background(
                            ImportSourceFormatting.accentColor(for: file.kind).opacity(0.14),
                            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(file.fileName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text("\(file.kind.displayName) · \(ImportSourceFormatting.byteCountLabel(file.byteSize))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)

                    Button {
                        MeekerHaptics.lightTap()
                        selectedFile = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.body)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Remove syllabus file")
                }
                .padding(10)
                .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                Button {
                    MeekerHaptics.lightTap()
                    errorMessage = nil
                    showFileImporter = true
                } label: {
                    Label("Choose different file", systemImage: "folder")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8.5)
                        .background(TutorialStudioPalette.teal.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(TutorialStudioPalette.teal)
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    MeekerHaptics.lightTap()
                    errorMessage = nil
                    showFileImporter = true
                } label: {
                    VStack(spacing: 7) {
                        Image(systemName: "doc.badge.plus")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(TutorialStudioPalette.teal)
                        Text("Choose Syllabus File")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Canvas PDF, Word (.docx), PowerPoint (.pptx), .txt, or .md")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
                    .padding(.horizontal, 12)
                    .background(TutorialStudioPalette.teal.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                TutorialStudioPalette.teal.opacity(0.42),
                                style: StrokeStyle(lineWidth: 1.3, dash: [6, 4])
                            )
                    )
                }
                .buttonStyle(.plain)
            }

            Button {
                guard !isBusy else { return }
                MeekerHaptics.lightTap()
                showPageComposer = true
            } label: {
                Label("Scan multi-page paper syllabus into PDF", systemImage: "doc.viewfinder")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(13)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var syllabusPhotoCard: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                Image(systemName: "camera.viewfinder")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.sage)
                Text("Syllabus Photo or Screenshot")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                Spacer()
                Text("Auto-optimized")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            if isProcessingPhoto {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MeekerTheme.sage)
                    Text("Preparing photo…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 18)
                .padding(.horizontal, 12)
                .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            } else if let photo = selectedPhoto {
                VStack(alignment: .leading, spacing: 9) {
                    if let uiImage = UIImage(data: photo.data) {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 200)
                            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                            )
                    }

                    HStack(spacing: 8) {
                        Text("\(photo.pixelWidth)×\(photo.pixelHeight) · \(ImportSourceFormatting.byteCountLabel(photo.byteSize))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Spacer()
                        PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                            Text("Replace")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(MeekerTheme.sage.opacity(0.14), in: Capsule())
                                .foregroundStyle(MeekerTheme.sage)
                        }
                        Button {
                            MeekerHaptics.lightTap()
                            selectedPhotoItem = nil
                            selectedPhoto = nil
                        } label: {
                            Text("Remove")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4.5)
                                .background(MeekerTheme.coral.opacity(0.12), in: Capsule())
                                .foregroundStyle(MeekerTheme.coral)
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                PhotosPicker(selection: $selectedPhotoItem, matching: .images) {
                    VStack(spacing: 7) {
                        Image(systemName: "photo.badge.plus")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(MeekerTheme.sage)
                        Text("Pick Syllabus Photo or Screenshot")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text("Great for Canvas schedule screenshots or printed exam calendars")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 22)
                    .padding(.horizontal, 12)
                    .background(MeekerTheme.sage.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .strokeBorder(
                                MeekerTheme.sage.opacity(0.45),
                                style: StrokeStyle(lineWidth: 1.3, dash: [6, 4])
                            )
                    )
                }
            }

            if UIImagePickerController.isSourceTypeAvailable(.camera) {
                Button {
                    showCamera = true
                } label: {
                    Label("Take a photo of syllabus", systemImage: "camera")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isProcessingPhoto || isBusy)
            }
        }
        .padding(13)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var syllabusTextCard: some View {
        let wordCount = ImportSourceFormatting.wordCount(pastedText)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "doc.plaintext.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(TutorialStudioPalette.teal)
                Text("Pasted Syllabus Text")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                Spacer()
                if wordCount > 0 {
                    Text(ImportSourceFormatting.formattedWords(wordCount))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                PasteButton(payloadType: String.self) { values in
                    let clip = values.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !clip.isEmpty else { return }
                    MeekerHaptics.lightTap()
                    if pastedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        pastedText = clip
                    } else {
                        pastedText += "\n\n\(clip)"
                    }
                }
                .controlSize(.small)
            }

            ZStack(alignment: .topLeading) {
                if pastedText.isEmpty {
                    Text("Paste course description, exam dates, grading policy, and weekly schedule from Canvas or Blackboard…")
                        .font(.subheadline)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 12)
                }
                TextEditor(text: $pastedText)
                    .font(.subheadline)
                    .meekerPaste()
                    .frame(minHeight: 155)
                    .padding(6)
                    .scrollContentBackground(.hidden)
            }
            .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(TutorialStudioPalette.teal.opacity(0.25), lineWidth: 1)
            )
        }
        .padding(13)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var syllabusOptionsCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Course Name Override (optional)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                TextField("e.g., CHEM 110 — Chemical Principles I", text: $courseNameOverride)
                    .font(.subheadline)
                    .meekerPaste()
                    .padding(.horizontal, 11)
                    .padding(.vertical, 9)
                    .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            Divider()

            Toggle(isOn: $createStudyDeck) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Also generate starter Study Deck")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("Creates spaced-repetition flashcards from core syllabus terms & Week-1 concepts")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(TutorialStudioPalette.teal)
        }
        .padding(13)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Step 2: Review Syllabus Preview Card

    @ViewBuilder
    private func reviewStepContent(_ preview: SyllabusImportResult) -> some View {
        SyllabusPreviewSummaryCard(
            result: preview,
            courseNameOverride: $courseNameOverride
        )

        SyllabusMilestoneTimelineCard(milestones: preview.examMilestones)

        if !preview.topics.isEmpty {
            SyllabusTopicChipsCard(
                topics: preview.topics,
                showAllTopics: $showAllTopics
            )
        }

        VStack(alignment: .leading, spacing: 10) {
            Toggle(isOn: $createStudyDeck) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Also generate starter Study Deck")
                        .font(.subheadline.weight(.semibold))
                    Text("Kick off spaced-repetition cards alongside your exam countdowns")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .tint(TutorialStudioPalette.teal)
            .disabled(isCreating)
        }
        .padding(13)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )

        if isCreating {
            SyllabusProgressBanner(
                title: "Setting up your course workspace…",
                subtitle: createStudyDeck
                    ? "Creating course workspace, exam countdowns, study sprints, and starter Study Deck."
                    : "Creating course workspace, exam countdowns, and study sprints."
            )
        }

        ImportSubmitButton(
            title: isCreating ? "Creating Course…" : "Create Course, Countdowns & Study Sprints",
            accent: TutorialStudioPalette.teal,
            isSubmitting: isCreating,
            isEnabled: canCommit,
            action: {
                Task { await runCommitSyllabus() }
            }
        )
    }

    // MARK: - Payload & Networking

    private func handleSyllabusFileImport(_ result: Result<[URL], Error>) {
        errorMessage = nil
        switch result {
        case .failure(let error):
            errorMessage = "Could not open file: \(error.localizedDescription)"
        case .success(let urls):
            guard let url = urls.first else { return }
            do {
                selectedFile = try ImportSourceFormatting.loadSelectedFile(from: url, allowAudio: false)
                MeekerHaptics.actionApproved()
            } catch let validationError as ImportValidationError {
                MeekerHaptics.warning()
                errorMessage = validationError.localizedDescription
            } catch {
                MeekerHaptics.warning()
                errorMessage = "Could not read file: \(error.localizedDescription)"
            }
        }
    }

    private func loadSyllabusPhoto(_ item: PhotosPickerItem?) {
        guard let item else { return }
        errorMessage = nil
        isProcessingPhoto = true
        Task {
            defer { isProcessingPhoto = false }
            do {
                guard let rawData = try await item.loadTransferable(type: Data.self), !rawData.isEmpty else {
                    errorMessage = "Could not load photo data."
                    return
                }
                let processed = await Task.detached(priority: .userInitiated) {
                    DocumentPhotoProcessor.process(rawData)
                }.value
                guard let processed else {
                    MeekerHaptics.warning()
                    errorMessage = "Photo could not be compressed under 4 MB. Try a closer crop."
                    return
                }
                selectedPhoto = processed
                MeekerHaptics.lightTap()
            } catch {
                MeekerHaptics.warning()
                errorMessage = "Could not load photo: \(error.localizedDescription)"
            }
        }
    }

    private func buildSyllabusPayload() -> Result<PreparedSourcePayload, Error> {
        let trimmedOverride = courseNameOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        let optTitle = trimmedOverride.isEmpty ? nil : trimmedOverride

        switch inputMode {
        case .file:
            guard let file = selectedFile else {
                return .failure(ImportValidationError.missingFile)
            }
            if file.kind == .pdf || file.kind == .pptx || file.kind == .docx {
                return .success(
                    PreparedSourcePayload(
                        kind: file.kind,
                        url: nil,
                        fileName: file.fileName,
                        mimeType: file.mimeType,
                        dataBase64: file.data.base64EncodedString(),
                        text: nil,
                        title: optTitle
                    )
                )
            }
            if let decodedText = file.utf8Text, !decodedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .success(
                    PreparedSourcePayload(
                        kind: file.kind,
                        url: nil,
                        fileName: file.fileName,
                        mimeType: file.mimeType,
                        dataBase64: nil,
                        text: decodedText,
                        title: optTitle
                    )
                )
            }
            return .success(
                PreparedSourcePayload(
                    kind: file.kind,
                    url: nil,
                    fileName: file.fileName,
                    mimeType: file.mimeType,
                    dataBase64: file.data.base64EncodedString(),
                    text: nil,
                    title: optTitle
                )
            )

        case .photo:
            guard let photo = selectedPhoto else {
                return .failure(ImportValidationError.missingPhoto)
            }
            return .success(
                PreparedSourcePayload(
                    kind: .image,
                    url: nil,
                    fileName: photo.fileName,
                    mimeType: "image/jpeg",
                    dataBase64: photo.data.base64EncodedString(),
                    text: nil,
                    title: optTitle
                )
            )

        case .text:
            let trimmed = pastedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.count >= 24 else {
                return .failure(ImportValidationError.textTooShort)
            }
            return .success(
                PreparedSourcePayload(
                    kind: .text,
                    url: nil,
                    fileName: "syllabus.txt",
                    mimeType: "text/plain",
                    dataBase64: nil,
                    text: trimmed,
                    title: optTitle
                )
            )
        }
    }

    @inline(never)
    private func runAnalyzeSyllabus() async {
        guard let model = resolvedModel, !isBusy else { return }
        errorMessage = nil
        let payload: PreparedSourcePayload
        switch buildSyllabusPayload() {
        case .success(let built):
            payload = built
        case .failure(let error):
            MeekerHaptics.warning()
            errorMessage = error.localizedDescription
            return
        }

        let trimmedOverride = courseNameOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        isAnalyzing = true
        MeekerHaptics.lightTap()
        defer { isAnalyzing = false }

        do {
            let preview = try await model.importCourseSyllabus(
                kind: payload.kind,
                url: payload.url,
                fileName: payload.fileName,
                mimeType: payload.mimeType,
                dataBase64: payload.dataBase64,
                text: payload.text,
                title: payload.title,
                courseNameOverride: trimmedOverride.isEmpty ? nil : trimmedOverride,
                createStudyDeck: createStudyDeck,
                previewOnly: true
            )
            previewResult = preview
            showAllTopics = false
            MeekerHaptics.actionApproved()
        } catch {
            MeekerHaptics.warning()
            errorMessage = error.localizedDescription
        }
    }

    @inline(never)
    private func runCommitSyllabus() async {
        guard let model = resolvedModel, !isBusy else { return }
        errorMessage = nil
        let payload: PreparedSourcePayload
        switch buildSyllabusPayload() {
        case .success(let built):
            payload = built
        case .failure(let error):
            MeekerHaptics.warning()
            errorMessage = error.localizedDescription
            return
        }

        let trimmedOverride = courseNameOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        isCreating = true
        MeekerHaptics.lightTap()
        defer { isCreating = false }

        do {
            let created = try await model.importCourseSyllabus(
                kind: payload.kind,
                url: payload.url,
                fileName: payload.fileName,
                mimeType: payload.mimeType,
                dataBase64: payload.dataBase64,
                text: payload.text,
                title: payload.title,
                courseNameOverride: trimmedOverride.isEmpty ? nil : trimmedOverride,
                createStudyDeck: createStudyDeck,
                previewOnly: false
            )
            MeekerHaptics.actionApproved()
            let milestoneCount = created.examMilestones.count
            let sprintCount = created.createdActionItemIds.count
            let summaryBit: String
            if sprintCount > 0 {
                summaryBit = "with \(sprintCount) countdowns & study sprints"
            } else if milestoneCount > 0 {
                summaryBit = "with \(milestoneCount) exam \(milestoneCount == 1 ? "milestone" : "milestones")"
            } else {
                summaryBit = "course workspace ready"
            }
            model.showToast("Created \(created.courseName) — \(summaryBit)")
            onImported?(created)
            dismiss()
        } catch {
            MeekerHaptics.warning()
            errorMessage = error.localizedDescription
        }
    }
}

// MARK: - Private Subviews for CourseSyllabusImporterSheet

private struct SyllabusStepIndicatorBar: View {
    let isReviewStep: Bool
    let canReturnToStep1: Bool
    let onTapStep1: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Button {
                if isReviewStep && canReturnToStep1 {
                    onTapStep1()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: isReviewStep ? "checkmark.circle.fill" : "1.circle.fill")
                        .font(.caption.weight(.bold))
                    Text("Pick Syllabus")
                        .font(.caption.weight(.bold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    (isReviewStep ? MeekerTheme.sage : TutorialStudioPalette.teal).opacity(0.14),
                    in: Capsule()
                )
                .foregroundStyle(isReviewStep ? MeekerTheme.sage : TutorialStudioPalette.teal)
            }
            .buttonStyle(.plain)
            .disabled(!isReviewStep || !canReturnToStep1)

            Image(systemName: "chevron.right")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.tertiary)

            HStack(spacing: 6) {
                Image(systemName: "2.circle.fill")
                    .font(.caption.weight(.bold))
                Text("Review & Create")
                    .font(.caption.weight(.bold))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                isReviewStep ? TutorialStudioPalette.teal.opacity(0.14) : Color.primary.opacity(0.06),
                in: Capsule()
            )
            .foregroundStyle(isReviewStep ? TutorialStudioPalette.teal : .secondary)

            Spacer()
        }
    }
}

private struct SyllabusProgressBanner: View {
    let title: String
    let subtitle: String

    var body: some View {
        HStack(spacing: 10) {
            ProgressView()
                .controlSize(.small)
                .tint(TutorialStudioPalette.teal)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(TutorialStudioPalette.teal.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(TutorialStudioPalette.teal.opacity(0.28), lineWidth: 1)
        )
    }
}

private struct SyllabusPreviewSummaryCard: View {
    let result: SyllabusImportResult
    @Binding var courseNameOverride: String

    private var subject: TutorialSubject {
        result.parsedSubject
    }

    private var subjectColor: Color {
        SyllabusFormatting.subjectAccent(subject)
    }

    private var headlineTitle: String {
        SyllabusFormatting.displayCourseTitle(for: result, overrideName: courseNameOverride)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: subject.iconName)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(subjectColor)
                    .frame(width: 40, height: 40)
                    .background(subjectColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                VStack(alignment: .leading, spacing: 5) {
                    Text(headlineTitle)
                        .font(.headline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)

                    MeekerFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        Label(subject.displayName, systemImage: subject.iconName)
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(subjectColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(subjectColor)

                        if let standard = result.protocolStandard?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !standard.isEmpty {
                            Label(standard, systemImage: "checkmark.shield.fill")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(MeekerTheme.coral.opacity(0.12), in: Capsule())
                                .foregroundStyle(MeekerTheme.coral)
                        }

                        if let nextDate = result.nextExamDate?.trimmingCharacters(in: .whitespacesAndNewlines),
                           !nextDate.isEmpty {
                            let badge = SyllabusFormatting.formattedDateBadge(nextDate)
                            let labelPrefix = result.nextExamLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
                            let text = [labelPrefix, badge.fullLabel].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                            Label("Next: \(text)", systemImage: "timer")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(MeekerTheme.amber.opacity(0.14), in: Capsule())
                                .foregroundStyle(MeekerTheme.amber)
                        }
                    }
                }
            }

            if let instructor = result.instructor?.trimmingCharacters(in: .whitespacesAndNewlines), !instructor.isEmpty {
                Label(instructor, systemImage: "person.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let schedule = result.meetingSchedule?.trimmingCharacters(in: .whitespacesAndNewlines), !schedule.isEmpty {
                Label(schedule, systemImage: "clock.fill")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let gradeRule = result.gradeRule?.trimmingCharacters(in: .whitespacesAndNewlines), !gradeRule.isEmpty {
                HStack(alignment: .top, spacing: 9) {
                    Image(systemName: "graduationcap.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(MeekerTheme.amber)
                        .padding(.top, 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Grade & Standing Rule")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(MeekerTheme.amber)
                        Text(gradeRule)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(MeekerTheme.amber.opacity(0.10), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(MeekerTheme.amber.opacity(0.32), lineWidth: 1)
                )
            }

            TextField("Rename course before creating (optional)", text: $courseNameOverride)
                .font(.caption)
                .meekerPaste()
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(MeekerTheme.groupedBackground, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .padding(14)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(subjectColor.opacity(0.28), lineWidth: 1.1)
        )
    }
}

private struct SyllabusMilestoneTimelineCard: View {
    let milestones: [SyllabusExamMilestone]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "calendar.badge.clock")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(TutorialStudioPalette.teal)
                Text("Exam & Milestone Timeline")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                Spacer()
                Text("\(milestones.count) \(milestones.count == 1 ? "date" : "dates")")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            if milestones.isEmpty {
                Text("No dated exams were detected in this syllabus. You can still create the course workspace and add exam countdowns later.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 4)
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(milestones.enumerated()), id: \.offset) { _, milestone in
                        SyllabusMilestoneRow(milestone: milestone)
                    }
                }
            }
        }
        .padding(13)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct SyllabusMilestoneRow: View {
    let milestone: SyllabusExamMilestone

    var body: some View {
        let dateInfo = SyllabusFormatting.formattedDateBadge(milestone.date)
        let kindInfo = SyllabusFormatting.milestoneKindDisplay(milestone.kind)
        let weightText = SyllabusFormatting.weightBadge(milestone.weightPercent)

        HStack(alignment: .top, spacing: 10) {
            VStack(spacing: 1) {
                Text(dateInfo.month)
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(kindInfo.color)
                Text(dateInfo.day)
                    .font(.subheadline.monospacedDigit().weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(width: 46, height: 42)
            .background(kindInfo.color.opacity(0.11), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

            VStack(alignment: .leading, spacing: 4) {
                Text(milestone.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                MeekerFlowLayout(horizontalSpacing: 5, verticalSpacing: 4) {
                    Label(kindInfo.label, systemImage: kindInfo.icon)
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(kindInfo.color.opacity(0.13), in: Capsule())
                        .foregroundStyle(kindInfo.color)

                    if let weightText {
                        Text(weightText)
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                            .foregroundStyle(.primary)
                    }

                    if let rel = dateInfo.relativeLabel {
                        Text(rel)
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(TutorialStudioPalette.teal.opacity(0.12), in: Capsule())
                            .foregroundStyle(TutorialStudioPalette.teal)
                    }
                }

                if let notes = milestone.notes?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
                    Text(notes)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Spacer(minLength: 0)
        }
        .padding(9)
        .background(MeekerTheme.groupedBackground.opacity(0.85), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }
}

private struct SyllabusTopicChipsCard: View {
    let topics: [String]
    @Binding var showAllTopics: Bool

    private static let initialLimit = 14

    private var visibleTopics: [String] {
        if showAllTopics || topics.count <= Self.initialLimit {
            return topics
        }
        return Array(topics.prefix(Self.initialLimit))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Image(systemName: "list.bullet.indent")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(TutorialStudioPalette.teal)
                Text("Weekly Topics Preview")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                Spacer()
                Text("\(topics.count) topics")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
            }

            MeekerFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                ForEach(Array(visibleTopics.enumerated()), id: \.offset) { idx, topic in
                    HStack(spacing: 4) {
                        Text("\(idx + 1)")
                            .font(.system(size: 10, weight: .bold).monospacedDigit())
                            .foregroundStyle(TutorialStudioPalette.teal)
                        Text(topic)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(MeekerTheme.groupedBackground, in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                    )
                }
            }

            if topics.count > Self.initialLimit {
                Button {
                    MeekerHaptics.lightTap()
                    showAllTopics.toggle()
                } label: {
                    Text(showAllTopics ? "Show fewer topics" : "Show all \(topics.count) topics")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(TutorialStudioPalette.teal)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(13)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}
