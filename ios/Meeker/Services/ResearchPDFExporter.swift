import Foundation
import MeekerCore
import PDFKit
import UIKit
import WebKit

/// Multi-page vector PDF generator for Meeker Research Briefs & Publication White Papers.
/// Runs Markdown/SVG/base64 HTML assembly, weekly digest aggregation, and temporary file I/O
/// off `@MainActor`, hopping to `@MainActor` only for WebKit/UIKit print pagination and AirPrint.
enum ResearchPDFExporter {
    enum ExportError: LocalizedError {
        case emptyContent
        case renderFailed

        var errorDescription: String? {
            switch self {
            case .emptyContent: return "There is no research content to export yet."
            case .renderFailed: return "Could not render PDF pages."
            }
        }
    }

    static func exportPDF(for item: ActionItem, style: ReportStyle = .editorial) async throws -> URL {
        let prepared = try await prepareOffMainActor {
            try ResearchPDFDocumentBuilder.prepareBriefHTML(for: item, style: style)
        }
        return try await renderAndWriteMarkupPDF(prepared)
    }

    /// Renders a full publication White Paper PDF using modern WebKit print pagination so
    /// embedded Nano Banana PNG/JPEG figures, inline vector `<svg>` charts, cover hero artwork,
    /// KPI cards, and all 5 ReportStyle stylesheets print at publication fidelity.
    static func exportWhitePaperPDF(
        report: WhitePaperReport,
        assetsByFileName: [String: WhitePaperAssetPayload],
        style: ReportStyle
    ) async throws -> URL {
        let prepared = try await prepareOffMainActor {
            try ResearchPDFDocumentBuilder.prepareWhitePaperHTML(
                report: report,
                assetsByFileName: assetsByFileName,
                style: style
            )
        }
        let pdfData: Data
        do {
            pdfData = try await renderWebKitHTMLToPDFData(
                html: prepared.html,
                documentTitle: prepared.documentTitle,
                headerLabel: prepared.headerLabel
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            pdfData = try await renderHTMLToPDFData(
                html: prepared.html,
                documentTitle: prepared.documentTitle,
                headerLabel: prepared.headerLabel
            )
        }
        return try await writeTemporaryExportOffMainActor(pdfData, filename: prepared.filename)
    }

    /// Renders a pre-built self-contained HTML5 document (such as a Tutorial Guide with native
    /// MathML Core and vector SVG coordinate plots) to a US Letter vector PDF on-device.
    static func exportRawHTMLToPDF(
        html: String,
        documentTitle: String,
        headerLabel: String = "Meeker Tutorial Guide"
    ) async throws -> URL {
        guard !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExportError.emptyContent
        }
        let pdfData = try await renderWebKitHTMLToPDFData(
            html: html,
            documentTitle: documentTitle,
            headerLabel: headerLabel
        )
        let slug = documentTitle
            .lowercased()
            .replacingOccurrences(of: "[^a-z0-9]+", with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let filename = "\(slug.isEmpty ? "tutorial" : String(slug.prefix(48))).pdf"
        return try await writeTemporaryExportOffMainActor(pdfData, filename: filename)
    }

    static func writeBundleZip(data: Data, title: String) async throws -> URL {
        guard !data.isEmpty else { throw ExportError.emptyContent }
        let filename = ResearchPDFDocumentBuilder.suggestedBundleZipFilename(for: title)
        return try await writeTemporaryExportOffMainActor(data, filename: filename)
    }

    static func exportSessionPDF(
        title: String,
        transcript: String,
        liveSummary: String,
        ideasSummary: String,
        actionItems: [ActionItem],
        capturedAt: Date,
        compaction: CompactionMetrics? = nil,
        style: ReportStyle = .editorial
    ) async throws -> URL {
        let prepared = try await prepareOffMainActor {
            try ResearchPDFDocumentBuilder.prepareSessionHTML(
                title: title,
                transcript: transcript,
                liveSummary: liveSummary,
                ideasSummary: ideasSummary,
                actionItems: actionItems,
                capturedAt: capturedAt,
                compaction: compaction,
                style: style
            )
        }
        return try await renderAndWriteMarkupPDF(prepared)
    }

    static func exportMarkdownPDF(
        kicker: String,
        title: String,
        subtitle: String,
        summaryLabel: String? = nil,
        summaryText: String? = nil,
        markdownBody: String,
        sources: [GroundingSource]? = nil,
        style: ReportStyle = .editorial
    ) async throws -> URL {
        let prepared = try await prepareOffMainActor {
            try ResearchPDFDocumentBuilder.prepareMarkdownHTML(
                kicker: kicker,
                title: title,
                subtitle: subtitle,
                summaryLabel: summaryLabel,
                summaryText: summaryText,
                markdownBody: markdownBody,
                sources: sources,
                style: style
            )
        }
        return try await renderAndWriteMarkupPDF(prepared)
    }

    static func exportWeeklyDigestPDF(
        sessions: [MeekerSession],
        actionItems: [ActionItem],
        referenceDate: Date = Date(),
        style: ReportStyle = .editorial
    ) async throws -> URL {
        let prepared = try await prepareOffMainActor {
            try ResearchPDFDocumentBuilder.prepareWeeklyDigestHTML(
                sessions: sessions,
                actionItems: actionItems,
                referenceDate: referenceDate,
                style: style
            )
        }
        return try await renderAndWriteMarkupPDF(prepared)
    }

    /// Removes temporary files and share directories from the app's export cache off `@MainActor`
    /// and returns the count removed.
    @discardableResult
    static func clearExportCacheAsync() async -> Int {
        await Task.detached(priority: .utility) {
            Self.clearExportCacheSync()
        }.value
    }

    static func cachedExportFileCountAsync() async -> Int {
        await Task.detached(priority: .utility) {
            Self.cachedExportFileCountSync()
        }.value
    }

    @discardableResult
    static func clearExportCache() -> Int {
        clearExportCacheSync()
    }

    static func cachedExportFileCount() -> Int {
        cachedExportFileCountSync()
    }

    private static func clearExportCacheSync() -> Int {
        let exportDir = TemporaryExport.exportsRootDirectory
        guard let urls = try? FileManager.default.contentsOfDirectory(at: exportDir, includingPropertiesForKeys: nil) else {
            return 0
        }
        var removed = 0
        for url in urls {
            if (try? FileManager.default.removeItem(at: url)) != nil {
                removed += 1
            }
        }
        return removed
    }

    private static func cachedExportFileCountSync() -> Int {
        let exportDir = TemporaryExport.exportsRootDirectory
        return (try? FileManager.default.contentsOfDirectory(at: exportDir, includingPropertiesForKeys: nil).count) ?? 0
    }

    private static func renderAndWriteMarkupPDF(_ prepared: PreparedPrintableHTML) async throws -> URL {
        let pdfData = try await renderHTMLToPDFData(
            html: prepared.html,
            documentTitle: prepared.documentTitle,
            headerLabel: prepared.headerLabel
        )
        return try await writeTemporaryExportOffMainActor(pdfData, filename: prepared.filename)
    }

    private static func prepareOffMainActor(
        _ work: @escaping @Sendable () throws -> PreparedPrintableHTML
    ) async throws -> PreparedPrintableHTML {
        do {
            return try await runOffMainActor(work)
        } catch ResearchPDFDocumentError.emptyContent {
            throw ExportError.emptyContent
        }
    }

    private static func writeTemporaryExportOffMainActor(_ data: Data, filename: String) async throws -> URL {
        try await runOffMainActor {
            try TemporaryExport.write(data, filename: filename)
        }
    }

    private static func runOffMainActor<T: Sendable>(
        _ work: @escaping @Sendable () throws -> T
    ) async throws -> T {
        try Task.checkCancellation()
        let task = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let result = try work()
            try Task.checkCancellation()
            return result
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    @MainActor
    private static func renderWebKitHTMLToPDFData(
        html: String,
        documentTitle: String,
        headerLabel: String
    ) async throws -> Data {
        let paperRect = CGRect(x: 0, y: 0, width: 612, height: 792)
        let printableRect = paperRect.inset(by: UIEdgeInsets(top: 52, left: 46, bottom: 54, right: 46))

        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: printableRect.width, height: printableRect.height), configuration: config)
        let waiter = WebKitNavigationWaiter()
        webView.navigationDelegate = waiter
        defer {
            webView.navigationDelegate = nil
            webView.stopLoading()
        }

        try await waiter.load(html: html, in: webView)
        webView.layoutIfNeeded()
        // Brief settle so embedded base64 images, MathML Core, and inline SVGs complete final layout pass.
        try await Task.sleep(for: .milliseconds(240))

        let formatter = webView.viewPrintFormatter()
        let renderer = MeekerResearchPrintPageRenderer(documentTitle: documentTitle, headerLabel: headerLabel)
        renderer.addPrintFormatter(formatter, startingAtPageAt: 0)
        renderer.setValue(NSValue(cgRect: paperRect), forKey: "paperRect")
        renderer.setValue(NSValue(cgRect: printableRect), forKey: "printableRect")

        renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
        let rawPageCount = max(1, renderer.numberOfPages)

        let meta: [String: Any] = [
            kCGPDFContextCreator as String: "Meeker for iOS",
            kCGPDFContextTitle as String: documentTitle,
            kCGPDFContextAuthor as String: "Meeker White Paper Studio",
        ]
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = meta

        // Pass 1: let WKWebView's print formatter render vector body content once without chrome
        // so we can deterministically inspect each page and drop blank mid-document / trailing pages.
        renderer.suppressChrome = true
        let bodyRenderer = UIGraphicsPDFRenderer(bounds: paperRect, format: format)
        let bodyData = bodyRenderer.pdfData { ctx in
            for rawIdx in 0..<rawPageCount {
                ctx.beginPage()
                renderer.drawPage(at: rawIdx, in: paperRect)
            }
        }
        renderer.suppressChrome = false

        guard let pdfDoc = PDFDocument(data: bodyData), pdfDoc.pageCount > 0 else {
            guard !bodyData.isEmpty else { throw ExportError.renderFailed }
            return bodyData
        }

        let keptIndices = Self.nonBlankPageIndices(in: pdfDoc, paperRect: paperRect, printableRect: printableRect)
        let headerRect = CGRect(
            x: printableRect.minX,
            y: printableRect.minY,
            width: printableRect.width,
            height: renderer.headerHeight
        )
        let footerRect = CGRect(
            x: printableRect.minX,
            y: printableRect.maxY - renderer.footerHeight,
            width: printableRect.width,
            height: renderer.footerHeight
        )

        // Pass 2: composite kept vector PDF pages with contiguous running headers & footers.
        let finalRenderer = UIGraphicsPDFRenderer(bounds: paperRect, format: format)
        let data = finalRenderer.pdfData { ctx in
            let displayTotal = keptIndices.count
            for (displayIdx, rawIdx) in keptIndices.enumerated() {
                guard let page = pdfDoc.page(at: rawIdx) else { continue }
                renderer.activeDisplayPage = (index: displayIdx, total: displayTotal)
                ctx.beginPage()
                let cgCtx = ctx.cgContext
                cgCtx.saveGState()
                // CoreGraphics PDF drawing uses bottom-left origin; flip UIKit's top-left context.
                cgCtx.translateBy(x: 0, y: paperRect.height)
                cgCtx.scaleBy(x: 1, y: -1)
                page.draw(with: .mediaBox, to: cgCtx)
                cgCtx.restoreGState()
                renderer.drawHeaderForPage(at: rawIdx, in: headerRect)
                renderer.drawFooterForPage(at: rawIdx, in: footerRect)
            }
            renderer.activeDisplayPage = nil
        }
        guard !data.isEmpty else { throw ExportError.renderFailed }
        return data
    }

    /// Detects and filters completely blank pages (both mid-document forced breaks and trailing
    /// overflow pages emitted by `WKWebView`'s print formatter) by rasterizing each rendered
    /// `PDFPage` at low resolution inside `printableRect` and checking for any visible non-white ink.
    @MainActor
    private static func nonBlankPageIndices(
        in pdfDoc: PDFDocument,
        paperRect: CGRect,
        printableRect: CGRect
    ) -> [Int] {
        let count = pdfDoc.pageCount
        guard count > 1 else { return [0] }
        let sampleScale: CGFloat = 0.25
        let sampleW = max(32, Int((paperRect.width * sampleScale).rounded()))
        let sampleH = max(32, Int((paperRect.height * sampleScale).rounded()))
        let bytesPerRow = sampleW * 4
        var buffer = [UInt8](repeating: 255, count: bytesPerRow * sampleH)
        let colorSpace = CGColorSpaceCreateDeviceRGB()

        // Inspect strictly inside printableRect so stray edge anti-aliasing never gives false positives
        let minX = max(0, Int((printableRect.minX * sampleScale).rounded(.down)))
        let maxX = min(sampleW - 1, Int((printableRect.maxX * sampleScale).rounded(.up)))
        let minY = max(0, Int((printableRect.minY * sampleScale).rounded(.down)))
        let maxY = min(sampleH - 1, Int((printableRect.maxY * sampleScale).rounded(.up)))

        var kept: [Int] = []
        kept.reserveCapacity(count)

        for rawIdx in 0..<count {
            guard let page = pdfDoc.page(at: rawIdx) else { continue }
            buffer.withUnsafeMutableBytes { ptr in
                guard let base = ptr.baseAddress else { return }
                memset(base, 255, bytesPerRow * sampleH)
                guard let cgCtx = CGContext(
                    data: base,
                    width: sampleW,
                    height: sampleH,
                    bitsPerComponent: 8,
                    bytesPerRow: bytesPerRow,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return }
                cgCtx.scaleBy(x: sampleScale, y: sampleScale)
                page.draw(with: .mediaBox, to: cgCtx)
            }

            var hasInk = false
            outer: for y in minY...maxY {
                let rowOffset = y * bytesPerRow
                for x in minX...maxX {
                    let p = rowOffset + x * 4
                    if buffer[p] < 248 || buffer[p + 1] < 248 || buffer[p + 2] < 248 {
                        hasInk = true
                        break outer
                    }
                }
            }
            if hasInk {
                kept.append(rawIdx)
            }
        }
        return kept.isEmpty ? [0] : kept
    }

    @MainActor
    private static func renderHTMLToPDFData(html: String, documentTitle: String, headerLabel: String) throws -> Data {
        let formatter = UIMarkupTextPrintFormatter(markupText: html)
        let renderer = MeekerResearchPrintPageRenderer(documentTitle: documentTitle, headerLabel: headerLabel)
        renderer.addPrintFormatter(formatter, startingAtPageAt: 0)

        let paperRect = CGRect(x: 0, y: 0, width: 612, height: 792)
        let printableRect = paperRect.inset(by: UIEdgeInsets(top: 54, left: 48, bottom: 56, right: 48))
        renderer.setValue(NSValue(cgRect: paperRect), forKey: "paperRect")
        renderer.setValue(NSValue(cgRect: printableRect), forKey: "printableRect")

        renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
        let pageCount = max(1, renderer.numberOfPages)

        let meta: [String: Any] = [
            kCGPDFContextCreator as String: "Meeker for iOS",
            kCGPDFContextTitle as String: documentTitle,
            kCGPDFContextAuthor as String: "Meeker Research Assistant",
        ]
        let format = UIGraphicsPDFRendererFormat()
        format.documentInfo = meta

        let pdfRenderer = UIGraphicsPDFRenderer(bounds: paperRect, format: format)
        let data = pdfRenderer.pdfData { ctx in
            for pageIndex in 0..<pageCount {
                ctx.beginPage()
                renderer.drawPage(at: pageIndex, in: paperRect)
            }
        }
        guard !data.isEmpty else { throw ExportError.renderFailed }
        return data
    }
}

@MainActor
private final class WebKitNavigationWaiter: NSObject, WKNavigationDelegate {
    private var continuation: CheckedContinuation<Void, Error>?
    private var timeoutTask: Task<Void, Never>?
    private weak var activeWebView: WKWebView?
    private var finished = false
    private var pendingResult: Result<Void, Error>?

    func load(html: String, in webView: WKWebView, timeoutSeconds: Double = 15) async throws {
        try Task.checkCancellation()
        activeWebView = webView

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                if finished {
                    let result = pendingResult ?? .failure(CancellationError())
                    pendingResult = nil
                    cont.resume(with: result)
                    return
                }
                self.continuation = cont
                self.timeoutTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .seconds(timeoutSeconds))
                    guard !Task.isCancelled else { return }
                    self?.activeWebView?.stopLoading()
                    self?.finish(.failure(ResearchPDFExporter.ExportError.renderFailed))
                }
                webView.loadHTMLString(html, baseURL: nil)
            }
        } onCancel: {
            Task { @MainActor in
                self.cancelLoad()
            }
        }
    }

    private func cancelLoad() {
        activeWebView?.stopLoading()
        finish(.failure(CancellationError()))
    }

    private func finish(_ result: Result<Void, Error>) {
        guard !finished else { return }
        finished = true
        timeoutTask?.cancel()
        timeoutTask = nil
        activeWebView = nil
        if let continuation {
            self.continuation = nil
            continuation.resume(with: result)
        } else {
            pendingResult = result
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard navigationAction.navigationType == .other,
              navigationAction.targetFrame?.isMainFrame == true,
              let url = navigationAction.request.url,
              url.absoluteString.lowercased() == "about:blank" else {
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        finish(.success(()))
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(.failure(error))
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        finish(.failure(ResearchPDFExporter.ExportError.renderFailed))
    }
}

private final class MeekerResearchPrintPageRenderer: UIPrintPageRenderer {
    private let documentTitle: String
    private let headerLabel: String
    /// When true, omits header/footer chrome during the initial body-only pass.
    var suppressChrome = false
    /// When blank pages are filtered out, overrides the displayed page number & total count cleanly.
    var activeDisplayPage: (index: Int, total: Int)?

    init(documentTitle: String, headerLabel: String = "MEEKER RESEARCH BRIEF") {
        self.documentTitle = documentTitle
        self.headerLabel = headerLabel
        super.init()
        self.headerHeight = 24
        self.footerHeight = 28
    }

    override func drawHeaderForPage(at pageIndex: Int, in headerRect: CGRect) {
        guard !suppressChrome else { return }
        let displayIndex = activeDisplayPage?.index ?? pageIndex
        guard displayIndex > 0 else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 8.5, weight: .semibold),
            .foregroundColor: UIColor(red: 0.48, green: 0.44, blue: 0.40, alpha: 1),
        ]
        let left = headerLabel as NSString
        let leftSize = left.size(withAttributes: attrs)
        left.draw(at: CGPoint(x: printableRect.minX, y: headerRect.minY + 6), withAttributes: attrs)

        let maxTitleWidth = max(90, printableRect.width - leftSize.width - 20)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .right
        paragraph.lineBreakMode = .byTruncatingTail
        var rightAttrs = attrs
        rightAttrs[.paragraphStyle] = paragraph
        let rightRect = CGRect(
            x: printableRect.maxX - maxTitleWidth,
            y: headerRect.minY + 6,
            width: maxTitleWidth,
            height: max(14, headerRect.height - 6)
        )
        (documentTitle as NSString).draw(
            with: rightRect,
            options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
            attributes: rightAttrs,
            context: nil
        )
    }

    override func drawFooterForPage(at pageIndex: Int, in footerRect: CGRect) {
        guard !suppressChrome else { return }
        let displayIndex = activeDisplayPage?.index ?? pageIndex
        let displayTotal = activeDisplayPage?.total ?? max(1, numberOfPages)
        let separatorY = footerRect.minY + 4
        let path = UIBezierPath()
        path.move(to: CGPoint(x: printableRect.minX, y: separatorY))
        path.addLine(to: CGPoint(x: printableRect.maxX, y: separatorY))
        UIColor(red: 0.90, green: 0.89, blue: 0.87, alpha: 1).setStroke()
        path.lineWidth = 0.6
        path.stroke()

        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 8.5, weight: .regular),
            .foregroundColor: UIColor(red: 0.52, green: 0.49, blue: 0.46, alpha: 1),
        ]
        let left = "Generated by Meeker · Grounded Research & Visual Studio" as NSString
        left.draw(at: CGPoint(x: printableRect.minX, y: separatorY + 6), withAttributes: attrs)

        let right = "Page \(displayIndex + 1) of \(max(1, displayTotal))" as NSString
        let size = right.size(withAttributes: attrs)
        right.draw(
            at: CGPoint(x: printableRect.maxX - size.width, y: separatorY + 6),
            withAttributes: attrs
        )
    }
}

extension ResearchPDFExporter {
    /// Presents Apple's native AirPrint sheet on iPhone/iPad or the native macOS Print Dialog on Mac Catalyst.
    @MainActor
    @discardableResult
    static func presentNativePrint(pdfURL: URL, title: String) -> Bool {
        guard UIPrintInteractionController.canPrint(pdfURL) else { return false }
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .general
        info.jobName = ApplePrintJobDescriptor(rawTitle: title).jobName
        controller.printInfo = info
        controller.printingItem = pdfURL
        controller.present(animated: true, completionHandler: nil)
        return true
    }
}
