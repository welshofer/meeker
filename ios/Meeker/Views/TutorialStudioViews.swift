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

    @State private var activeVariant: TutorialVariant
    @State private var mode: TutorialReaderMode
    @State private var htmlURL: URL?
    @State private var htmlString: String?
    @State private var pdfURL: URL?
    @State private var pdfReloadToken: Int = 0
    @State private var htmlReloadToken: Int = 0
    @State private var isLoadingHTML = false
    @State private var isLoadingPDF = false
    @State private var isRetypesetting = false
    @State private var isExportingDrive = false
    @State private var driveUrlString: String?
    @State private var errorMessage: String?
    @State private var shareFileURL: URL?
    @State private var showRetypesetSheet = false
    @State private var draftCoachingMode: TutorialCoachingMode
    @State private var draftLearnerName: String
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
        _activeVariant = State(initialValue: variant)
        // Prefer Publication PDF first when a server-compiled XeLaTeX PDF exists, else Interactive Tutor
        let resolvedInitial: TutorialReaderMode = initialMode ?? (variant.hasCompiledPDF ? .pdf : .interactive)
        _mode = State(initialValue: resolvedInitial)
        _driveUrlString = State(initialValue: variant.driveUrl)
        _draftCoachingMode = State(initialValue: TutorialCoachingMode(rawValue: variant.coachingMode) ?? .tutor)
        _draftLearnerName = State(initialValue: variant.learnerName ?? "")
    }

    private var subtitleMeta: String {
        var bits: [String] = []
        if let learner = activeVariant.learnerName?.trimmingCharacters(in: .whitespacesAndNewlines), !learner.isEmpty {
            bits.append("For \(learner)")
        }
        bits.append(activeVariant.parsedSubject.shortName)
        if activeVariant.problemCount > 0 {
            bits.append("\(activeVariant.problemCount) \(activeVariant.problemCount == 1 ? "problem" : "problems")")
        }
        if activeVariant.plotCount > 0 {
            bits.append("\(activeVariant.plotCount) \(activeVariant.plotCount == 1 ? "graph" : "graphs")")
        }
        if let pages = activeVariant.pageCount, pages > 0 {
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
            .navigationTitle(activeVariant.title)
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
                    .disabled(isLoadingPDF || isRetypesetting)
                    .accessibilityLabel("Print Tutorial PDF")

                    Button {
                        Task { await shareTutorialPDF() }
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                    }
                    .disabled(isLoadingPDF || isRetypesetting)
                    .accessibilityLabel("Share Tutorial PDF")

                    Menu {
                        if activeVariant.jsonAssetId != nil {
                            Button {
                                Task { await retypesetTutorial(coachingMode: nil, learnerName: nil) }
                            } label: {
                                Label(
                                    isRetypesetting ? "Re-typesetting…" : "Re-typeset PDF (Latest Layout)",
                                    systemImage: "arrow.triangle.2.circlepath.doc.on.clipboard"
                                )
                            }
                            .disabled(isRetypesetting)

                            Button {
                                draftCoachingMode = TutorialCoachingMode(rawValue: activeVariant.coachingMode) ?? .tutor
                                draftLearnerName = activeVariant.learnerName ?? ""
                                showRetypesetSheet = true
                            } label: {
                                Label("Switch Mode / Learner Name…", systemImage: "slider.horizontal.3")
                            }
                            .disabled(isRetypesetting)

                            Divider()
                        }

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
                            .disabled(isExportingDrive || isRetypesetting)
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
            .overlay {
                if isRetypesetting {
                    VStack(spacing: 12) {
                        ProgressView()
                            .tint(TutorialStudioPalette.teal)
                            .scaleEffect(1.15)
                        Text("Re-typesetting Publication PDF…")
                            .font(.subheadline.weight(.semibold))
                        Text("Compiling XeLaTeX from verified solutions (~3s)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(22)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.14), radius: 18, y: 6)
                }
            }
            .sheet(isPresented: $showRetypesetSheet) {
                retypesetOptionsSheet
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

    private var retypesetOptionsSheet: some View {
        NavigationStack {
            Form {
                Section("Coaching Mode") {
                    Picker("Mode", selection: $draftCoachingMode) {
                        ForEach(TutorialCoachingMode.allCases) { item in
                            Label(item.displayName, systemImage: item.iconName).tag(item)
                        }
                    }
                    .pickerStyle(.inline)
                    Text(draftCoachingMode.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("Learner Name (Optional)") {
                    TextField("e.g. Alexander (leave blank for generic)", text: $draftLearnerName)
                        .textInputAutocapitalization(.words)
                        .autocorrectionDisabled()
                }

                Section {
                    Button {
                        showRetypesetSheet = false
                        Task {
                            await retypesetTutorial(
                                coachingMode: draftCoachingMode,
                                learnerName: draftLearnerName
                            )
                        }
                    } label: {
                        HStack {
                            Spacer()
                            Label("Re-typeset PDF (~3s)", systemImage: "sparkles")
                                .font(.headline)
                            Spacer()
                        }
                    }
                    .tint(TutorialStudioPalette.teal)
                } footer: {
                    Text("Recompiles the publication PDF and interactive guide directly from your verified solutions without re-running AI authoring.")
                }
            }
            .navigationTitle("Re-typeset Tutorial")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { showRetypesetSheet = false }
                }
            }
        }
        .presentationDetents([.medium])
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
                if activeVariant.verifiedMath {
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
            TutorialInteractiveWebView(fileURL: htmlURL, reloadToken: htmlReloadToken)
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
                reloadToken: pdfReloadToken,
                currentPage: $currentPDFPage,
                totalPages: $totalPDFPages
            )
        } else if isLoadingPDF {
            VStack(spacing: 10) {
                ProgressView()
                    .tint(TutorialStudioPalette.teal)
                Text(activeVariant.hasCompiledPDF ? "Loading publication PDF…" : "Rendering US Letter PDF…")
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
                variant: activeVariant,
                forceRefresh: force
            )
            htmlURL = localURL
            htmlString = try? String(contentsOf: localURL, encoding: .utf8)
            htmlReloadToken &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func loadOrRenderPDF(force: Bool) async {
        guard let appModel, !isLoadingPDF else { return }
        isLoadingPDF = true
        defer { isLoadingPDF = false }
        do {
            if activeVariant.hasCompiledPDF {
                let localPDF = try await appModel.prepareLocalTutorialPDF(
                    reportId: reportId,
                    variant: activeVariant,
                    forceRefresh: force
                )
                pdfURL = localPDF
                pdfReloadToken &+= 1
                return
            }
            // Graceful local US Letter vector PDF fallback when server XeLaTeX was unavailable
            let localHTML: URL
            if let existingHTML = htmlURL, !force {
                localHTML = existingHTML
            } else {
                localHTML = try await appModel.prepareLocalTutorialHTML(
                    reportId: reportId,
                    variant: activeVariant,
                    forceRefresh: force
                )
                htmlURL = localHTML
                htmlReloadToken &+= 1
            }
            let rawHTML = try String(contentsOf: localHTML, encoding: .utf8)
            htmlString = rawHTML
            let exported = try await ResearchPDFExporter.exportRawHTMLToPDF(
                html: rawHTML,
                documentTitle: activeVariant.title,
                headerLabel: "Meeker Tutorial Guide"
            )
            pdfURL = exported
            pdfReloadToken &+= 1
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func retypesetTutorial(
        coachingMode: TutorialCoachingMode?,
        learnerName: String?
    ) async {
        guard let appModel, !isRetypesetting else { return }
        isRetypesetting = true
        errorMessage = nil
        defer { isRetypesetting = false }
        do {
            let updated = try await appModel.retypesetTutorial(
                reportId: reportId,
                variantId: activeVariant.id,
                learnerName: learnerName,
                coachingMode: coachingMode
            )
            activeVariant = updated
            driveUrlString = updated.driveUrl
            MeekerHaptics.actionApproved()
            // Force-refresh whichever view is visible right now, and invalidate the other so it reloads fresh on switch
            if mode == .pdf {
                htmlURL = nil
                htmlString = nil
                await loadOrRenderPDF(force: true)
            } else {
                pdfURL = nil
                await loadInteractiveHTML(force: true)
            }
        } catch {
            MeekerHaptics.warning()
            appModel.showToast("Re-typeset failed: \(error.localizedDescription)")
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
        info.jobName = activeVariant.title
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
                variantId: activeVariant.id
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
    let reloadToken: Int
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
        context.coordinator.lastLoadedURL = url
        context.coordinator.lastReloadToken = reloadToken
        loadDocument(into: view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ uiView: PDFView, context: Context) {
        if context.coordinator.lastLoadedURL != url || context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.lastLoadedURL = url
            context.coordinator.lastReloadToken = reloadToken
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
        var lastLoadedURL: URL?
        var lastReloadToken: Int = -1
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
    let reloadToken: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(allowedFileURL: fileURL, lastReloadToken: reloadToken)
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
        if context.coordinator.allowedFileURL != fileURL || context.coordinator.lastReloadToken != reloadToken {
            context.coordinator.allowedFileURL = fileURL
            context.coordinator.lastReloadToken = reloadToken
            uiView.loadFileURL(fileURL, allowingReadAccessTo: fileURL.deletingLastPathComponent())
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var allowedFileURL: URL
        var lastReloadToken: Int

        init(allowedFileURL: URL, lastReloadToken: Int) {
            self.allowedFileURL = allowedFileURL
            self.lastReloadToken = lastReloadToken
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
