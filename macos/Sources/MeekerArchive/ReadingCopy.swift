import AppKit
import CoreText
import CoreTransferable
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Share exactly the bytes that the user reviewed. The transfer has no URL
/// pointing to the backup, alternate text flavor or title in its filename.
struct ReadingCopy: Transferable, Sendable {
    let data: Data
    let pageCount: Int

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .pdf) { $0.data }
            .suggestedFileName("Meeker note.pdf")
    }

    static func make(for entry: Archive.Entry) async throws -> ReadingCopy {
        try await NoteTypesetter.shared.render(entry)
    }

    static func sanitizedPrintJobTitle(for rawTitle: String) -> String {
        let collapsed = rawTitle
            .replacingOccurrences(of: "[/\\\\:\\r\\n\\t]+", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return "Meeker note" }
        return String(collapsed.prefix(80))
    }

    @MainActor
    func makePrintOperation(title: String = "Meeker note") throws -> NSPrintOperation {
        guard let pdf = PDFDocument(data: data), pdf.pageCount == pageCount else {
            throw Issue.layout
        }
        let info = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        info.isHorizontallyCentered = true
        info.isVerticallyCentered = false
        guard let operation = pdf.printOperation(for: info, scalingMode: .pageScaleDownToFit, autoRotate: true) else {
            throw Issue.layout
        }
        operation.jobTitle = Self.sanitizedPrintJobTitle(for: title)
        operation.showsPrintPanel = true
        operation.showsProgressPanel = true
        return operation
    }

    nonisolated static func printFailureMessage(for error: Error) -> String {
        if let issue = error as? Issue, let description = issue.errorDescription, !description.isEmpty {
            return description
        }
        let localized = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return localized.isEmpty ? "The note couldn’t be printed. You can still select and copy text." : localized
    }

    @MainActor
    static func presentPrintError(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "Couldn’t Print Note"
        alert.informativeText = printFailureMessage(for: error)
        alert.addButton(withTitle: "OK")
        if let window = NSApp.keyWindow {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }

    typealias PrintRenderer = @MainActor (Archive.Entry) async throws -> ReadingCopy
    typealias PrintPresenter = @MainActor (ReadingCopy, String) throws -> Void
    typealias PrintErrorPresenter = @MainActor (Error) -> Void

    @MainActor
    static func presentPrintOperation(for copy: ReadingCopy, title: String) throws {
        let operation = try copy.makePrintOperation(title: title)
        if let window = NSApp.keyWindow {
            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
        } else {
            operation.run()
        }
    }

    @MainActor
    @discardableResult
    static func printEntry(
        _ entry: Archive.Entry,
        isCurrent: @escaping @MainActor () -> Bool = { true },
        render: @escaping PrintRenderer = { try await ReadingCopy.make(for: $0) },
        present: @escaping PrintPresenter = { copy, title in
            try presentPrintOperation(for: copy, title: title)
        },
        presentError: @escaping PrintErrorPresenter = { error in
            presentPrintError(error)
        },
        onComplete: @escaping @MainActor () -> Void = {}
    ) -> Task<Void, Never> {
        Task { @MainActor in
            defer { onComplete() }
            guard !Task.isCancelled, isCurrent() else { return }
            do {
                let copy = try await render(entry)
                guard !Task.isCancelled, isCurrent() else { return }
                try present(copy, entry.title)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, isCurrent() else { return }
                presentError(error)
            }
        }
    }

    enum Issue: LocalizedError, Equatable {
        case tooLarge, layout

        var errorDescription: String? {
            switch self {
            case .tooLarge: "This note is too long for a PDF. You can still select and copy text."
            case .layout: "The whole note couldn’t fit on the pages. You can still select and copy text."
            }
        }
    }
}

/// Serialize layout away from the UI. Never return a partial export when a
/// page, text or size limit is reached, even for untrusted legacy backups.
private actor NoteTypesetter {
    static let shared = NoteTypesetter()

    private let ink = CGColor(srgbRed: 0.10, green: 0.16, blue: 0.21, alpha: 1)
    private let teal = CGColor(srgbRed: 0.02, green: 0.35, blue: 0.34, alpha: 1)
    private let muted = CGColor(srgbRed: 0.30, green: 0.37, blue: 0.42, alpha: 1)

    private func text(_ value: String, _ font: String, _ size: CGFloat, _ color: CGColor,
                      before: CGFloat = 0, leading: CGFloat = 0, action: Bool = false,
                      actionDetail: Bool = false) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = leading
        style.paragraphSpacingBefore = before
        if action {
            style.tabStops = [NSTextTab(textAlignment: .left, location: 84, options: [:])]
            style.headIndent = 84
        } else if actionDetail {
            style.firstLineHeadIndent = 84
            style.headIndent = 84
        }
        return NSAttributedString(string: value, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): CTFontCreateWithName(font as CFString, size, nil),
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            // Keep optional fi/fl ligatures searchable in other PDF readers.
            NSAttributedString.Key(kCTLigatureAttributeName as String): 0,
            .paragraphStyle: style
        ])
    }

    private func drawPageHeaderAndFooter(_ pdf: CGContext, page: Int, totalPages: Int) {
        func label(_ value: String, x: CGFloat, y: CGFloat, color: CGColor) {
            let line = CTLineCreateWithAttributedString(text(value, "HelveticaNeue-Bold", 10, color))
            pdf.textPosition = CGPoint(x: x, y: y)
            CTLineDraw(line, pdf)
        }
        pdf.setFillColor(teal)
        for (i, height) in [7, 15, 10, 19, 9].enumerated() {
            let h = CGFloat(height)
            let bar = CGRect(x: 54 + CGFloat(i) * 4, y: 744 - h / 2, width: 2.6, height: h)
            pdf.addPath(CGPath(roundedRect: bar, cornerWidth: 1.3, cornerHeight: 1.3, transform: nil))
            pdf.fillPath()
        }
        label("MEEKER", x: 81, y: 740, color: teal)
        pdf.setFillColor(CGColor(gray: 0.83, alpha: 1))
        for y: CGFloat in [722, 60] {
            pdf.fill(CGRect(x: 54, y: y, width: 504, height: 0.7))
        }
        label("Meeker Archive", x: 54, y: 39, color: muted)
        let footerLine = CTLineCreateWithAttributedString(
            text("Page \(page) of \(totalPages)", "HelveticaNeue-Bold", 10, muted)
        )
        let footerWidth = CGFloat(CTLineGetTypographicBounds(footerLine, nil, nil, nil))
        pdf.textPosition = CGPoint(x: 558 - footerWidth, y: 39)
        CTLineDraw(footerLine, pdf)
    }

    func render(_ entry: Archive.Entry) throws -> ReadingCopy {
        try Task.checkCancellation()
        guard entry.actions.count <= 500 else { throw ReadingCopy.Issue.tooLarge }
        let distinctSummary = entry.distinctSummary
        let hasTranscript = entry.canCopyTranscript
        let formattedActions: [(action: Archive.Entry.Action, meta: String?, notes: String?, answer: String?)] =
            entry.actions.map { action in
                var metaParts: [String] = []
                if let schedule = action.scheduleLabel?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !schedule.isEmpty {
                    metaParts.append(schedule)
                }
                if !action.tags.isEmpty {
                    metaParts.append(action.tags.map { "#\($0)" }.joined(separator: " "))
                }
                let meta = metaParts.isEmpty ? nil : metaParts.joined(separator: " · ")
                let trimmedNotes = action.notes.trimmingCharacters(in: .whitespacesAndNewlines)
                let notes = trimmedNotes.isEmpty ? nil : trimmedNotes
                let trimmedAnswer = action.answer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let answer = trimmedAnswer.isEmpty ? nil : trimmedAnswer
                return (action, meta, notes, answer)
            }

        var bytes = entry.title.utf8.count
        if hasTranscript {
            bytes += entry.transcript.utf8.count
        }
        if let distinctSummary {
            bytes += distinctSummary.utf8.count
        }
        for item in formattedActions {
            bytes += item.action.title.utf8.count + item.action.status.utf8.count
            if let meta = item.meta {
                bytes += meta.utf8.count
            }
            if let notes = item.notes {
                bytes += notes.utf8.count
            }
            if let answer = item.answer {
                bytes += answer.utf8.count
            }
        }
        guard bytes <= 128 * 1024 else { throw ReadingCopy.Issue.tooLarge }

        let body = NSMutableAttributedString()
        if let date = entry.date {
            let stamp = date.formatted(date: .long, time: .shortened)
            body.append(text(stamp + "\n", "HelveticaNeue-Medium", 11, muted))
        }
        body.append(text(entry.title, "Georgia-Bold", 26, ink, before: 10, leading: 3))
        var terminatorFontName = "Georgia-Bold"
        var terminatorFontSize: CGFloat = 26
        if let distinctSummary {
            body.append(text("\n", terminatorFontName, terminatorFontSize, ink))
            body.append(text("Summary\n", "HelveticaNeue-Bold", 12, teal, before: 14))
            body.append(text(distinctSummary, "Georgia", 13, muted, before: 3, leading: 3.5))
            terminatorFontName = "Georgia"
            terminatorFontSize = 13
        }
        if hasTranscript {
            body.append(text("\n", terminatorFontName, terminatorFontSize, ink))
            body.append(text(entry.transcript, "Georgia", 14, ink, before: 8, leading: 4))
            terminatorFontName = "Georgia"
            terminatorFontSize = 14
        }
        var heading: Range<Int>?
        if !formattedActions.isEmpty {
            body.append(text("\n", terminatorFontName, terminatorFontSize, ink))
            let start = body.length
            body.append(text("Actions\n", "HelveticaNeue-Bold", 16, teal, before: 22))
            heading = start..<body.length
            for (index, item) in formattedActions.enumerated() {
                let prefix = index == 0 ? "" : "\n"
                body.append(text(prefix + item.action.status + "\t", "HelveticaNeue-Bold", 11, teal,
                                 before: 11, action: true))
                body.append(text(item.action.title, "HelveticaNeue", 13, ink, leading: 3, action: true))

                if let meta = item.meta {
                    body.append(text("\n" + meta, "HelveticaNeue-Medium", 10.5, muted,
                                     before: 3, leading: 2, actionDetail: true))
                }
                if let notes = item.notes {
                    body.append(text("\n" + notes, "HelveticaNeue", 11.5, muted,
                                     before: 3, leading: 2.5, actionDetail: true))
                }
                if let answer = item.answer {
                    body.append(text("\n" + answer, "Georgia", 12, ink,
                                     before: 4, leading: 3, actionDetail: true))
                }
            }
        }
        try Task.checkCancellation()
        let layout = CTFramesetterCreateWithAttributedString(body)
        let column = CGPath(rect: CGRect(x: 54, y: 80, width: 504, height: 618), transform: nil)
        var start = 0
        var frames: [CTFrame] = []
        while start < body.length {
            try Task.checkCancellation()
            guard frames.count < 120 else { throw ReadingCopy.Issue.tooLarge }
            func frame(length: Int) -> CTFrame {
                CTFramesetterCreateFrame(layout, CFRange(location: start, length: length), column, nil)
            }
            var content = frame(length: 0)
            var visible = CTFrameGetVisibleStringRange(content)
            // Move the section heading with its first action.
            if let heading, start < heading.lowerBound,
               (heading.lowerBound + 1...heading.upperBound).contains(start + visible.length) {
                content = frame(length: heading.lowerBound - start)
                visible = CTFrameGetVisibleStringRange(content)
            }
            guard visible.location == start, visible.length > 0 else { throw ReadingCopy.Issue.layout }
            frames.append(content)
            start += visible.length
        }
        let totalPages = frames.count
        guard totalPages > 0 else { throw ReadingCopy.Issue.layout }
        var page = CGRect(x: 0, y: 0, width: 612, height: 792)
        let data = NSMutableData()
        guard let sink = CGDataConsumer(data: data),
              let pdf = CGContext(consumer: sink, mediaBox: &page, nil) else { throw ReadingCopy.Issue.layout }
        for (index, content) in frames.enumerated() {
            try Task.checkCancellation()
            guard data.length <= 16 * 1024 * 1024 else { throw ReadingCopy.Issue.tooLarge }
            pdf.beginPDFPage(nil)
            pdf.textMatrix = .identity
            drawPageHeaderAndFooter(pdf, page: index + 1, totalPages: totalPages)
            CTFrameDraw(content, pdf)
            pdf.endPDFPage()
        }
        pdf.closePDF()
        try Task.checkCancellation()
        guard data.length <= 16 * 1024 * 1024 else { throw ReadingCopy.Issue.tooLarge }
        let result = data as Data
        guard let source = CGDataProvider(data: result as CFData),
              CGPDFDocument(source)?.numberOfPages == totalPages else {
            throw ReadingCopy.Issue.layout
        }
        return ReadingCopy(data: result, pageCount: totalPages)
    }
}

struct ReadingCopySheet: View {
    let entry: Archive.Entry
    @Environment(\.dismiss) private var dismiss
    @State private var preview: ReadingCopyPreview.Document?
    @State private var error: String?

    var body: some View {
        Group {
            if let preview {
                ReadingCopyPreview(document: preview, title: entry.title)
            } else {
                VStack(spacing: 18) {
                    if let error {
                        ContentUnavailableView("PDF unavailable", systemImage: "doc",
                                               description: Text(error))
                    } else {
                        ProgressView("Preparing PDF…")
                    }
                    Button(error == nil ? "Cancel" : "Close") { dismiss() }.keyboardShortcut(.cancelAction)
                }
                .padding()
            }
        }
        .frame(minWidth: 500, idealWidth: 620, minHeight: 360, idealHeight: 650)
        .task {
            do {
                let result = try await ReadingCopy.make(for: entry)
                if !Task.isCancelled { preview = try ReadingCopyPreview.Document(result) }
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }
}

struct ReadingCopyPreview: View {
    struct Document {
        let copy: ReadingCopy
        let pdf: PDFDocument

        init(_ copy: ReadingCopy) throws {
            guard let pdf = PDFDocument(data: copy.data), pdf.pageCount == copy.pageCount else {
                throw ReadingCopy.Issue.layout
            }
            self.copy = copy
            self.pdf = pdf
        }
    }

    let document: Document
    var title: String = "Meeker note"
    private var copy: ReadingCopy { document.copy }
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("PDF Preview").font(.headline)
                    Text(copy.pageCount == 1 ? "1 page" : "\(copy.pageCount) pages")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Label("Drag PDF", systemImage: "hand.draw")
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(.quaternary, in: Capsule())
                    .draggable(copy) { Label("Meeker note.pdf", systemImage: "doc.richtext").padding() }
                Button("Print…", systemImage: "printer") {
                    do {
                        let operation = try copy.makePrintOperation(title: title)
                        if let window = NSApp.keyWindow {
                            operation.runModal(for: window, delegate: nil, didRun: nil, contextInfo: nil)
                        } else {
                            operation.run()
                        }
                    } catch {
                        ReadingCopy.presentPrintError(error)
                    }
                }
                .keyboardShortcut("p", modifiers: .command)
                .help("Print this note (⌘P)")
                ShareLink(item: copy, preview: SharePreview("Meeker note.pdf", image: Image(systemName: "doc.richtext"))) {
                    Label("Share PDF", systemImage: "square.and.arrow.up")
                }
                .controlSize(.large)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding()
            Divider()
            DocumentView(document: document.pdf)
        }
    }

    private struct DocumentView: NSViewRepresentable {
        let document: PDFDocument

        func makeNSView(context: Context) -> PDFView {
            let view = PDFView()
            view.displayMode = .singlePageContinuous
            view.autoScales = true
            return view
        }

        func updateNSView(_ nsView: PDFView, context: Context) {
            if nsView.document !== document {
                nsView.document = document
            }
        }
    }
}
