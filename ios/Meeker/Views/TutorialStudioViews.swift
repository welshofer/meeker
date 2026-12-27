import MeekerCore
import PDFKit
import SwiftUI
import UIKit
import WebKit

// MARK: - Presentation & Visual Identity

struct TutorialPlayerPresentation: Identifiable, Sendable, Hashable {
    let id: String
    let reportId: String
    let variant: TutorialVariant
}

enum TutorialStudioPalette {
    /// Signature AlexTutor academic teal (#176D73) & deep ink (#213743).
    static let teal = Color(red: 0.09, green: 0.43, blue: 0.45)
    static let ink = Color(red: 0.13, green: 0.22, blue: 0.26)
}

// MARK: - Dual-Mode Tutorial Reader (Interactive Tutor <-> Publication XeLaTeX PDF)

enum TutorialReaderMode: String, CaseIterable, Identifiable {
    case interactive
    case pdf

    var id: String { rawValue }

    var label: String {
        switch self {
        case .interactive: return "Interactive Tutor"
        case .pdf: return "Publication PDF"
        }
    }

    var iconName: String {
        switch self {
        case .interactive: return "graduationcap.fill"
        case .pdf: return "doc.richtext.fill"
        }
    }
}

struct TutorialReaderSheet: View {
    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    let reportId: String
    let variant: TutorialVariant
    let onShareLink: (() -> Void)?

    @State private var mode: TutorialReaderMode
    @State private var htmlURL: URL?
    @State private var htmlString: String?
    @State private var pdfURL: URL?
    @State private var isLoadingHTML = false
    @State private var isLoadingPDF = false
    @State private var isExportingDrive = false
    @State private var driveUrlString: String?
    @State private var errorMessage: String?
    @State private var shareFileURL: URL?
    @State private var currentPDFPage: Int = 1
    @State private var totalPDFPages: Int = 0

    init(
        reportId: String,
        variant: TutorialVariant,
        initialMode: TutorialReaderMode? = nil,
        onShareLink: (() -> Void)? = nil
    ) {
        self.reportId = reportId
        self.variant = variant
        self.onShareLink = onShareLink
        // Prefer Publication PDF first when a server-compiled XeLaTeX PDF exists, else Interactive Tutor
        let resolvedInitial: TutorialReaderMode = initialMode ?? (variant.hasCompiledPDF ? .pdf : .interactive)
        _mode = State(initialValue: resolvedInitial)
        _driveUrlString = State(initialValue: variant.driveUrl)
    }

    private var subtitleMeta: String {
        var bits: [String] = []
        if let learner = variant.learnerName?.trimmingCharacters(in: .whitespacesAndNewlines), !learner.isEmpty {
            bits.append("For \(learner)")
        }
        bits.append(variant.parsedSubject.shortName)
        if variant.problemCount > 0 {
            bits.append("\(variant.problemCount) \(variant.problemCount == 1 ? "problem" : "problems")")
        }
        if variant.plotCount > 0 {
            bits.append("\(variant.plotCount) \(variant.plotCount == 1 ? "graph" : "graphs")")
        }
        if let pages = variant.pageCount, pages > 0 {
            bits.append("\(pages)p PDF")
        }
        return bits.joined(separator: " · ")
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                topModeStrip

                Divider()

                ZStack {
                    switch mode {
                    case .interactive:
                        interactiveContent
                    case .pdf:
                        pdfContent
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle(variant.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        Task { await printTutorialPDF() }
                    } label: {
                        Image(systemName: "printer")
                    }
                    .disabled(isLoadingPDF)
                    .accessibilityLabel("Print Tutorial PDF")

                    Button {
                        Task { await shareTutorialPDF() }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(isLoadingPDF)
                    .accessibilityLabel("Share Tutorial PDF")

                    Menu {
                        if let existingDrive = driveUrlString, let url = URL(string: existingDrive) {
                            Button {
                                openURL(url)
                            } label: {
                                Label("Open in Google Drive", systemImage: "arrow.up.right.square")
                            }
                        } else {
                            Button {
                                Task { await exportToGoogleDrive() }
                            } label: {
                                Label(
                                    isExportingDrive ? "Saving to Drive…" : "Save PDF to Google Drive",
                                    systemImage: "icloud.and.arrow.up"
                                )
                            }
                            .disabled(isExportingDrive)
                        }

                        if let onShareLink {
                            Button {
                                onShareLink()
                            } label: {
                                Label("Share Web Link", systemImage: "link")
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("More tutorial actions")
                }
            }
            .sheet(item: Binding(
                get: { shareFileURL.map { IdentifiableURL(url: $0) } },
                set: { if $0 == nil { shareFileURL = nil } }
            )) { wrapped in
                PDFActivityShareSheet(url: wrapped.url)
                    .presentationDetents([.medium, .large])
            }
            .task(id: mode) {
                await ensureLoaded(for: mode)
            }
        }
    }

    private var topModeStrip: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Picker("View Mode", selection: $mode) {
                    ForEach(TutorialReaderMode.allCases) { item in
                        Label(item.label, systemImage: item.iconName).tag(item)
                    }
                }
                .pickerStyle(.segmented)
            }

            HStack(spacing: 8) {
                if variant.verifiedMath {
                    Label("Verified", systemImage: "checkmark.seal.fill")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(TutorialStudioPalette.teal)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(TutorialStudioPalette.teal.opacity(0.12), in: Capsule())
                }
                Text(subtitleMeta)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if mode == .pdf, totalPDFPages > 0 {
                    Text("Page \(currentPDFPage) / \(totalPDFPages)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(MeekerTheme.cardBackground)
    }

    @ViewBuilder
    private var interactiveContent: some View {
        if let htmlURL {
            TutorialInteractiveWebView(fileURL: htmlURL)
        } else if isLoadingHTML {
            ProgressView("Loading interactive tutorial…")
                .tint(TutorialStudioPalette.teal)
        } else if let errorMessage {
            errorStateView(message: errorMessage) {
                Task { await loadInteractiveHTML(force: true) }
            }
        } else {
            ProgressView("Preparing interactive tutorial…")
                .tint(TutorialStudioPalette.teal)
        }
    }

    @ViewBuilder
    private var pdfContent: some View {
        if let pdfURL {
            TutorialPDFKitView(
                url: pdfURL,
                currentPage: $currentPDFPage,
                totalPages: $totalPDFPages
            )
        } else if isLoadingPDF {
            VStack(spacing: 10) {
                ProgressView()
                    .tint(TutorialStudioPalette.teal)
                Text(variant.hasCompiledPDF ? "Loading publication PDF…" : "Rendering US Letter PDF…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        } else if let errorMessage {
            errorStateView(message: errorMessage) {
                Task { await loadOrRenderPDF(force: true) }
            }
        } else {
            ProgressView("Preparing PDF…")
                .tint(TutorialStudioPalette.teal)
        }
    }

    private func errorStateView(message: String, retry: @escaping () -> Void) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.largeTitle)
                .foregroundStyle(MeekerTheme.amber)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Button("Try Again", action: retry)
                .buttonStyle(.borderedProminent)
                .tint(TutorialStudioPalette.teal)
        }
    }

    private func ensureLoaded(for targetMode: TutorialReaderMode) async {
        errorMessage = nil
        switch targetMode {
        case .interactive:
            if htmlURL == nil {
                await loadInteractiveHTML(force: false)
            }
        case .pdf:
            if pdfURL == nil {
                await loadOrRenderPDF(force: false)
            }
        }
    }

    private func loadInteractiveHTML(force: Bool) async {
        guard let appModel, !isLoadingHTML else { return }
        isLoadingHTML = true
        defer { isLoadingHTML = false }
        do {
            let localURL = try await appModel.prepareLocalTutorialHTML(
                reportId: reportId,
                variant: variant,
                forceRefresh: force
            )
            htmlURL = localURL
            htmlString = try? String(contentsOf: localURL, encoding: .utf8)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadOrRenderPDF(force: Bool) async {
        guard let appModel, !isLoadingPDF else { return }
        isLoadingPDF = true
        defer { isLoadingPDF = false }
        do {
            if variant.hasCompiledPDF {
                let localPDF = try await appModel.prepareLocalTutorialPDF(
                    reportId: reportId,
                    variant: variant,
                    forceRefresh: force
                )
                pdfURL = localPDF
                return
            }
            // Graceful local US Letter vector PDF fallback when server XeLaTeX was unavailable
            let localHTML: URL
            if let existingHTML = htmlURL {
                localHTML = existingHTML
            } else {
                localHTML = try await appModel.prepareLocalTutorialHTML(
                    reportId: reportId,
                    variant: variant,
                    forceRefresh: false
                )
                htmlURL = localHTML
            }
            let rawHTML = try String(contentsOf: localHTML, encoding: .utf8)
            htmlString = rawHTML
            let exported = try await ResearchPDFExporter.exportRawHTMLToPDF(
                html: rawHTML,
                documentTitle: variant.title,
                headerLabel: "Meeker Tutorial Guide"
            )
            pdfURL = exported
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func resolvePDFURLForExport() async -> URL? {
        if let pdfURL { return pdfURL }
        await loadOrRenderPDF(force: false)
        return pdfURL
    }

    private func shareTutorialPDF() async {
        guard let url = await resolvePDFURLForExport() else {
            MeekerHaptics.warning()
            return
        }
        MeekerHaptics.lightTap()
        shareFileURL = url
    }

    private func printTutorialPDF() async {
        guard let url = await resolvePDFURLForExport(),
              let data = try? Data(contentsOf: url),
              UIPrintInteractionController.canPrint(data) else {
            MeekerHaptics.warning()
            return
        }
        let controller = UIPrintInteractionController.shared
        let info = UIPrintInfo(dictionary: nil)
        info.outputType = .general
        info.jobName = variant.title
        controller.printInfo = info
        controller.printingItem = data
        controller.present(animated: true)
    }

    private func exportToGoogleDrive() async {
        guard let appModel, !isExportingDrive else { return }
        isExportingDrive = true
        defer { isExportingDrive = false }
        do {
            let link = try await appModel.exportTutorialToGoogleDrive(
                reportId: reportId,
                variantId: variant.id
            )
            driveUrlString = link
            MeekerHaptics.actionApproved()
        } catch {
            MeekerHaptics.warning()
            appModel.showToast("Drive export failed: \(error.localizedDescription)")
        }
    }
}

// MARK: - Native PDFKit View (Publication XeLaTeX PDF)

private struct TutorialPDFKitView: UIViewRepresentable {
    let url: URL
    @Binding var currentPage: Int
    @Binding var totalPages: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(currentPage: $currentPage, totalPages: $totalPages)
    }

    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.displaysPageBreaks = true
        view.pageBreakMargins = UIEdgeInsets(top: 10, left: 10, bottom: 10, right: 10)
        view.backgroundColor = UIColor.secondarySystemBackground
        context.coordinator.observe(view)
        loadDocument(into: view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if uiView.document?.documentURL != url {
            loadDocument(into: uiView, coordinator: context.coordinator)
        }
    }

    private func loadDocument(into view: PDFView, coordinator: Coordinator) {
        if let doc = PDFDocument(url: url) {
            view.document = doc
            let count = doc.pageCount
            DispatchQueue.main.async {
                coordinator.totalPages.wrappedValue = count
                coordinator.currentPage.wrappedValue = count > 0 ? 1 : 0
            }
        }
    }

    final class Coordinator: NSObject {
        let currentPage: Binding<Int>
        let totalPages: Binding<Int>
        private var observer: NSObjectProtocol?

        init(currentPage: Binding<Int>, totalPages: Binding<Int>) {
            self.currentPage = currentPage
            self.totalPages = totalPages
        }

        func observe(_ pdfView: PDFView) {
            observer = NotificationCenter.default.addObserver(
                forName: .PDFViewPageChanged,
                object: pdfView,
                queue: .main
            ) { [weak pdfView, currentPage] _ in
                guard let pdfView,
                      let page = pdfView.currentPage,
                      let doc = pdfView.document else { return }
                let idx = doc.index(for: page)
                if idx != NSNotFound {
                    currentPage.wrappedValue = idx + 1
                }
            }
        }

        deinit {
            if let observer {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }
}

// MARK: - Hardened Offline Interactive WKWebView (MathML Core + Vector SVG + Coaching Toggles)

private struct TutorialInteractiveWebView: UIViewRepresentable {
    let fileURL: URL

    func makeCoordinator() -> Coordinator {
        Coordinator(allowedFileURL: fileURL)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.loadFileURL(fileURL, allowingReadAccessTo: fileURL.deletingLastPathComponent())
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        if context.coordinator.allowedFileURL != fileURL {
            context.coordinator.allowedFileURL = fileURL
            uiView.loadFileURL(fileURL, allowingReadAccessTo: fileURL.deletingLastPathComponent())
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var allowedFileURL: URL

        init(allowedFileURL: URL) {
            self.allowedFileURL = allowedFileURL
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            guard let target = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            if target.isFileURL,
               target.standardizedFileURL.path == allowedFileURL.standardizedFileURL.path {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
        }
    }
}
