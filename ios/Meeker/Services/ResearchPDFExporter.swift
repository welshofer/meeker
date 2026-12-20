import Foundation
import MeekerCore
import UIKit
import WebKit

/// Multi-page vector PDF generator for Meeker Research Briefs & Publication White Papers.
/// Uses modern WebKit (`WKWebView` + `viewPrintFormatter()`) for full CSS Grid/Flexbox,
/// high-DPI Nano Banana images, and infinite-DPI inline `<svg>` charts across all 5 ReportStyles,
/// with clean fallback to `UIMarkupTextPrintFormatter`.
@MainActor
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

    static func exportPDF(for item: ActionItem, style: ReportStyle = .editorial) throws -> URL {
        let condensed = item.condensedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines)
        let detailed = item.detailedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (condensed?.isEmpty == false) || (detailed?.isEmpty == false) else {
            throw ExportError.emptyContent
        }

        let html = ResearchMarkdownHTMLConverter.buildPrintableHTML(
            title: item.title,
            condensed: condensed,
            detailed: detailed,
            sources: item.sources,
            style: style
        )
        return try writeRenderedPDF(html: html, documentTitle: item.title, headerLabel: "MEEKER RESEARCH BRIEF")
    }

    /// Renders a full publication White Paper PDF using modern WebKit print pagination so
    /// embedded Nano Banana PNG/JPEG figures, inline vector `<svg>` charts, cover hero artwork,
    /// KPI cards, and all 5 ReportStyle stylesheets print at publication fidelity.
    static func exportWhitePaperPDF(
        report: WhitePaperReport,
        assetsByFileName: [String: WhitePaperAssetPayload],
        style: ReportStyle
    ) async throws -> URL {
        guard !report.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExportError.emptyContent
        }
        let html = ResearchMarkdownHTMLConverter.buildWhitePaperPrintableHTML(
            report: report,
            assetsByFileName: assetsByFileName,
            style: style
        )
        let headerLabel = "MEEKER WHITE PAPER · \(style.badgeLabel)"
        let pdfData: Data
        do {
            pdfData = try await renderWebKitHTMLToPDFData(
                html: html,
                documentTitle: report.title,
                headerLabel: headerLabel
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            pdfData = try renderHTMLToPDFData(
                html: html,
                documentTitle: report.title,
                headerLabel: headerLabel
            )
        }
        return try writePDFData(pdfData, documentTitle: report.title)
    }

    static func writeBundleZip(data: Data, title: String) throws -> URL {
        guard !data.isEmpty else { throw ExportError.emptyContent }
        let pdfName = ResearchMarkdownHTMLConverter.suggestedPDFFilename(for: title)
        let stem = pdfName.hasSuffix(".pdf") ? String(pdfName.dropLast(4)) : pdfName
        return try TemporaryExport.write(data, filename: "\(stem)-whitepaper.zip")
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
    ) throws -> URL {
        let cleanedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedTranscript.isEmpty || !liveSummary.isEmpty || !ideasSummary.isEmpty else {
            throw ExportError.emptyContent
        }
        let content = MarkdownExporter.sessionPDFContent(
            title: title, transcript: cleanedTranscript, liveSummary: liveSummary, ideasSummary: ideasSummary,
            actionItems: actionItems, compaction: compaction, capturedAt: capturedAt
        )
        return try exportMarkdownPDF(
            kicker: "Meeker Voice Session",
            title: title.isEmpty ? "Meeker Voice Session" : title,
            subtitle: content.subtitle,
            markdownBody: content.body,
            style: style
        )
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
    ) throws -> URL {
        guard !markdownBody.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ExportError.emptyContent
        }
        let html = ResearchMarkdownHTMLConverter.buildDocumentPrintableHTML(
            kicker: kicker,
            title: title,
            subtitle: subtitle,
            summaryCalloutLabel: summaryLabel,
            summaryCalloutText: summaryText,
            markdownBody: markdownBody,
            sources: sources,
            style: style
        )
        return try writeRenderedPDF(html: html, documentTitle: title, headerLabel: kicker.uppercased())
    }

    static func exportWeeklyDigestPDF(
        sessions: [MeekerSession],
        actionItems: [ActionItem],
        referenceDate: Date = Date(),
        style: ReportStyle = .editorial
    ) throws -> URL {
        let digest = WeeklyDigestBuilder.build(
            sessions: sessions,
            actionItems: actionItems,
            referenceDate: referenceDate
        )
        return try exportMarkdownPDF(
            kicker: "Meeker Weekly Digest",
            title: "\(digest.title) (\(DateFormatting.ymdString(referenceDate)))",
            subtitle: digest.subtitle,
            summaryLabel: "WEEKLY OVERVIEW",
            summaryText: digest.executiveSummary,
            markdownBody: digest.markdownBody,
            sources: digest.sources.isEmpty ? nil : digest.sources,
            style: style
        )
    }

    /// Removes temporary files and share directories from the app's export cache and returns the count removed.
    @discardableResult
    static func clearExportCache() -> Int {
        let exportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-exports", isDirectory: true)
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

    static func cachedExportFileCount() -> Int {
        let exportDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-exports", isDirectory: true)
        return (try? FileManager.default.contentsOfDirectory(at: exportDir, includingPropertiesForKeys: nil).count) ?? 0
    }

    private static func writeRenderedPDF(html: String, documentTitle: String, headerLabel: String) throws -> URL {
        let pdfData = try renderHTMLToPDFData(html: html, documentTitle: documentTitle, headerLabel: headerLabel)
        return try writePDFData(pdfData, documentTitle: documentTitle)
    }

    private static func writePDFData(_ pdfData: Data, documentTitle: String) throws -> URL {
        let filename = ResearchMarkdownHTMLConverter.suggestedPDFFilename(for: documentTitle)
        return try TemporaryExport.write(pdfData, filename: filename)
    }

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
        // Brief settle so embedded base64 images and inline SVGs complete final layout pass.
        try await Task.sleep(for: .milliseconds(160))

        let formatter = webView.viewPrintFormatter()
        let renderer = MeekerResearchPrintPageRenderer(documentTitle: documentTitle, headerLabel: headerLabel)
        renderer.addPrintFormatter(formatter, startingAtPageAt: 0)
        renderer.setValue(NSValue(cgRect: paperRect), forKey: "paperRect")
        renderer.setValue(NSValue(cgRect: printableRect), forKey: "printableRect")

        renderer.prepare(forDrawingPages: NSRange(location: 0, length: renderer.numberOfPages))
        let pageCount = max(1, renderer.numberOfPages)

        let meta: [String: Any] = [
            kCGPDFContextCreator as String: "Meeker for iOS",
            kCGPDFContextTitle as String: documentTitle,
            kCGPDFContextAuthor as String: "Meeker White Paper Studio",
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

    init(documentTitle: String, headerLabel: String = "MEEKER RESEARCH BRIEF") {
        self.documentTitle = documentTitle
        self.headerLabel = headerLabel
        super.init()
        self.headerHeight = 24
        self.footerHeight = 28
    }

    override func drawHeaderForPage(at pageIndex: Int, in headerRect: CGRect) {
        guard pageIndex > 0 else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: UIFont.systemFont(ofSize: 8.5, weight: .semibold),
            .foregroundColor: UIColor(red: 0.48, green: 0.44, blue: 0.40, alpha: 1),
        ]
        let left = headerLabel as NSString
        left.draw(at: CGPoint(x: printableRect.minX, y: headerRect.minY + 6), withAttributes: attrs)

        let trimmedTitle = String(documentTitle.prefix(52)) as NSString
        let size = trimmedTitle.size(withAttributes: attrs)
        trimmedTitle.draw(
            at: CGPoint(x: printableRect.maxX - size.width, y: headerRect.minY + 6),
            withAttributes: attrs
        )
    }

    override func drawFooterForPage(at pageIndex: Int, in footerRect: CGRect) {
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

        let right = "Page \(pageIndex + 1) of \(max(1, numberOfPages))" as NSString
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
