import MeekerCore
import SwiftUI
import UIKit
import WebKit

// MARK: - Presentation & Palette

struct KnowledgeMapPresentation: Identifiable, Sendable, Hashable {
    let reportId: String
    let variant: KnowledgeMapVariant

    var id: String { "\(reportId)::\(variant.id)" }
}

enum KnowledgeMapPalette {
    /// Deep sapphire-indigo accent distinct from Study Deck violet and Explainer emerald.
    static let accent = Color(red: 0.24, green: 0.23, blue: 0.72)
}

private struct KnowledgeMapSelectedNode: Equatable, Sendable {
    let nodeId: String
    let label: String
    let summary: String
    let clusterId: String
    let masteryStatus: String
}

private struct KnowledgeMapShareFile: Identifiable {
    let id = UUID()
    let url: URL
}

// MARK: - Full-Screen Offline Interactive Knowledge Map Sheet

struct KnowledgeMapReaderSheet: View {
    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?
    @Environment(\.dismiss) private var dismiss

    let reportId: String
    let variant: KnowledgeMapVariant
    let onShareLink: (() -> Void)?

    @State private var loadState: LoadState = .loading
    @State private var reloadNonce: Int = 0
    @State private var selectedNode: KnowledgeMapSelectedNode?
    @State private var isExporting = false
    @State private var shareFile: KnowledgeMapShareFile?
    @State private var exportError: String?

    private enum LoadState {
        case loading
        case ready(indexURL: URL, bundleDir: URL)
        case failed(String)
    }

    init(
        reportId: String,
        variant: KnowledgeMapVariant,
        onShareLink: (() -> Void)? = nil
    ) {
        self.reportId = reportId
        self.variant = variant
        self.onShareLink = onShareLink
    }

    private var theme: VisualThemePreset {
        let style = ReportStyle(rawValue: variant.style) ?? .editorial
        return VisualThemePreset.resolve(variant.visualThemeId, fallbackStyle: style)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                Color(meekerHex: theme.canvasBgHex).ignoresSafeArea()

                switch loadState {
                case .loading:
                    VStack(spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(KnowledgeMapPalette.accent.opacity(0.16))
                                .frame(width: 68, height: 68)
                            Image(systemName: "point.3.connected.trianglepath.dotted")
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(KnowledgeMapPalette.accent)
                        }
                        Text("Loading Knowledge Map…")
                            .font(.headline.weight(.semibold))
                        Text(variant.title)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .padding(.horizontal, 24)
                        ProgressView()
                            .padding(.top, 4)
                    }
                    .padding(24)

                case .failed(let message):
                    VStack(spacing: 14) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 32, weight: .semibold))
                            .foregroundStyle(MeekerTheme.coral)
                        Text("Could Not Open Knowledge Map")
                            .font(.headline.weight(.bold))
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 24)
                        Button {
                            MeekerHaptics.lightTap()
                            reloadNonce += 1
                        } label: {
                            Label("Retry", systemImage: "arrow.clockwise")
                                .font(.subheadline.weight(.bold))
                                .padding(.horizontal, 20)
                                .padding(.vertical, 9)
                                .background(KnowledgeMapPalette.accent, in: Capsule())
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(24)

                case .ready(let indexURL, let bundleDir):
                    ZStack(alignment: .bottom) {
                        KnowledgeMapOfflineWebView(
                            indexURL: indexURL,
                            bundleDir: bundleDir,
                            onNodeSelected: { node in
                                withAnimation(.snappy(duration: 0.2)) {
                                    selectedNode = node
                                }
                            },
                            onLoadFailed: { msg in
                                selectedNode = nil
                                loadState = .failed(msg)
                            }
                        )
                        .ignoresSafeArea(edges: .bottom)

                        if let node = selectedNode, !node.label.isEmpty {
                            selectedNodeActionBar(node)
                                .padding(.horizontal, 14)
                                .padding(.bottom, 12)
                                .transition(.move(edge: .bottom).combined(with: .opacity))
                        }
                    }
                }
            }
            .navigationTitle(variant.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            Task { await exportVectorPDF(includeMastery: false) }
                        } label: {
                            Label("Export Vector PDF", systemImage: "doc.richtext")
                        }
                        Button {
                            Task { await exportVectorPDF(includeMastery: true) }
                        } label: {
                            Label("Export Mastery Heatmap PDF", systemImage: "flame")
                        }
                        Button {
                            Task { await exportRawSVG(includeMastery: false) }
                        } label: {
                            Label("Export Raw SVG", systemImage: "square.and.arrow.down")
                        }
                        if let onShareLink {
                            Divider()
                            Button {
                                MeekerHaptics.lightTap()
                                onShareLink()
                            } label: {
                                Label("Share Web Link", systemImage: "link")
                            }
                        }
                    } label: {
                        if isExporting {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                    .disabled(isExporting)
                    .accessibilityLabel("Export or share Knowledge Map")
                }
            }
            .alert("Export Error", isPresented: Binding(
                get: { exportError != nil },
                set: { if !$0 { exportError = nil } }
            )) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(exportError ?? "")
            }
            .sheet(item: $shareFile) { wrapped in
                PDFActivityShareSheet(url: wrapped.url)
                    .presentationDetents([.medium, .large])
            }
            .task(id: "\(reportId)|\(variant.id)|\(reloadNonce)") {
                await prepareKnowledgeMapBundle()
            }
        }
    }

    @ViewBuilder
    private func selectedNodeActionBar(_ node: KnowledgeMapSelectedNode) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(node.label)
                        .font(.caption.weight(.bold))
                        .lineLimit(1)
                    if node.masteryStatus != "unreviewed" {
                        Text(node.masteryStatus.uppercased())
                            .font(.system(size: 9, weight: .heavy))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(masteryColor(node.masteryStatus).opacity(0.18), in: Capsule())
                            .foregroundStyle(masteryColor(node.masteryStatus))
                    }
                }
                if !node.summary.isEmpty {
                    Text(node.summary)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            Menu {
                Button {
                    drillNodeWithTutorial(node)
                } label: {
                    Label("Generate Tutorial Drill", systemImage: "graduationcap.fill")
                }
                Button {
                    drillNodeWithStudyDeck(node)
                } label: {
                    Label("Generate Flashcards", systemImage: "rectangle.on.rectangle.angled")
                }
                Button {
                    drillNodeWithPracticeExam(node)
                } label: {
                    Label("Quiz This Concept", systemImage: "checklist.checked")
                }
            } label: {
                Label("Drill Branch", systemImage: "bolt.fill")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(KnowledgeMapPalette.accent, in: Capsule())
                    .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(KnowledgeMapPalette.accent.opacity(0.28), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
    }

    private func masteryColor(_ status: String) -> Color {
        switch status {
        case "mastered": return MeekerTheme.sheetsGreen
        case "revisit": return MeekerTheme.amber
        case "stuck": return MeekerTheme.coral
        default: return KnowledgeMapPalette.accent
        }
    }

    private func drillNodeWithTutorial(_ node: KnowledgeMapSelectedNode) {
        guard let appModel else { return }
        MeekerHaptics.actionApproved()
        let focus = "Focused branch drill on concept \"\(node.label)\": \(node.summary)"
        dismiss()
        Task { @MainActor in
            await appModel.generateTutorial(
                for: reportId,
                subject: .auto,
                coachingMode: appModel.preferences.defaultTutorialCoachingMode,
                instructions: focus,
                forceRegenerate: true
            )
        }
    }

    private func drillNodeWithStudyDeck(_ node: KnowledgeMapSelectedNode) {
        guard let appModel else { return }
        MeekerHaptics.actionApproved()
        let focus = "Focused flashcards drilling concept \"\(node.label)\" and its prerequisites: \(node.summary)"
        dismiss()
        Task { @MainActor in
            _ = await appModel.generateStudyDeck(
                for: reportId,
                subject: .auto,
                cardCount: 12,
                visualThemeId: variant.visualThemeId,
                instructions: focus,
                protocolStandard: nil,
                force: true
            )
        }
    }

    private func drillNodeWithPracticeExam(_ node: KnowledgeMapSelectedNode) {
        guard let appModel else { return }
        MeekerHaptics.actionApproved()
        let focus = StudioChainPromptBuilder.knowledgeMapNodeToExamInstructions(
            nodeLabel: node.label,
            summary: node.summary,
            masteryStatus: node.masteryStatus
        )
        dismiss()
        Task { @MainActor in
            _ = await appModel.generatePracticeExam(
                for: reportId,
                mode: .quiz,
                subject: .auto,
                questionCount: 8,
                visualThemeId: variant.visualThemeId,
                instructions: focus,
                force: true
            )
        }
    }

    private func exportRawSVG(includeMastery: Bool) async {
        guard let appModel else { return }
        isExporting = true
        defer { isExporting = false }
        do {
            let svgData = try await appModel.downloadKnowledgeMapSVG(
                reportId: reportId,
                variantId: variant.id,
                includeMastery: includeMastery
            )
            let safeName = variant.title
                .replacingOccurrences(of: "[^A-Za-z0-9_-]+", with: "-", options: .regularExpression)
                .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
            let fileName = "\(safeName.isEmpty ? "knowledge-map" : safeName).svg"
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(fileName)
            try svgData.write(to: url, options: .atomic)
            shareFile = KnowledgeMapShareFile(url: url)
        } catch {
            exportError = error.localizedDescription
        }
    }

    private func exportVectorPDF(includeMastery: Bool) async {
        guard let appModel else { return }
        isExporting = true
        defer { isExporting = false }
        do {
            let svgData = try await appModel.downloadKnowledgeMapSVG(
                reportId: reportId,
                variantId: variant.id,
                includeMastery: includeMastery
            )
            let svgString = String(decoding: svgData, as: UTF8.self)
            let html = """
            <!doctype html><html><head><meta charset="utf-8"><style>
            @page { size: landscape; margin: 12mm; }
            body { margin: 0; padding: 0; background: #ffffff; display: flex; justify-content: center; align-items: center; }
            svg { width: 100%; height: auto; max-height: 94vh; display: block; }
            </style></head><body>\(svgString)</body></html>
            """
            let pdfURL = try await ResearchPDFExporter.exportRawHTMLToPDF(
                html: html,
                documentTitle: variant.title,
                headerLabel: includeMastery ? "Knowledge Map · Mastery Heatmap" : "Knowledge Map"
            )
            shareFile = KnowledgeMapShareFile(url: pdfURL)
        } catch {
            exportError = error.localizedDescription
        }
    }

    private func prepareKnowledgeMapBundle() async {
        selectedNode = nil
        loadState = .loading
        let reportId = reportId
        let variantId = variant.id
        let cache = ParallaxStoryCache.shared
        let bundleDir = cache.knowledgeMapDirectory(reportId: reportId, variantId: variantId)
        guard let appModel else {
            let cachedURL = await Task.detached(priority: .userInitiated) {
                cache.cachedKnowledgeMapHTMLURL(reportId: reportId, variantId: variantId)
            }.value
            guard !Task.isCancelled else { return }
            if let cachedURL {
                loadState = .ready(indexURL: cachedURL, bundleDir: bundleDir)
            } else {
                loadState = .failed("App model unavailable.")
            }
            return
        }
        do {
            let htmlData = try await appModel.downloadKnowledgeMapHTML(
                reportId: reportId,
                variantId: variantId
            )
            guard !Task.isCancelled else { return }
            let localURL = try await Task.detached(priority: .userInitiated) {
                try cache.writeKnowledgeMapHTML(
                    reportId: reportId,
                    variantId: variantId,
                    data: htmlData
                )
            }.value
            guard !Task.isCancelled else { return }
            loadState = .ready(indexURL: localURL, bundleDir: bundleDir)
        } catch {
            guard !Task.isCancelled else { return }
            let cachedURL = await Task.detached(priority: .userInitiated) {
                cache.cachedKnowledgeMapHTMLURL(reportId: reportId, variantId: variantId)
            }.value
            guard !Task.isCancelled else { return }
            if let cachedURL {
                loadState = .ready(indexURL: cachedURL, bundleDir: bundleDir)
                return
            }
            let msg = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            loadState = .failed(msg.isEmpty ? "Could not download Knowledge Map." : msg)
        }
    }
}

// MARK: - Fail-Closed Offline WKWebView + Node Selection Bridge

private final class KnowledgeMapWeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: KnowledgeMapOfflineWebCoordinator?

    init(target: KnowledgeMapOfflineWebCoordinator) {
        self.target = target
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        target?.handleScriptMessage(message)
    }
}

@MainActor
private final class KnowledgeMapOfflineWebCoordinator: NSObject, WKNavigationDelegate {
    private static var cachedOfflineRuleList: WKContentRuleList?
    private var recoveryState = OfflineWebViewRecoveryState()
    var loadedIndexURL: URL? { recoveryState.loadedIndexURL }
    var allowedReadRoot: URL?
    private var activeNavigation: WKNavigation?
    var onNodeSelected: ((KnowledgeMapSelectedNode?) -> Void)?
    private var pendingTask: Task<Void, Never>?
    private var onLoadFailed: ((String) -> Void)?

    deinit {
        pendingTask?.cancel()
    }

    func handleScriptMessage(_ message: WKScriptMessage) {
        guard let url = recoveryState.loadedIndexURL,
              !recoveryState.isTerminallyFailed(for: url),
              message.name == "meekerKnowledgeNodeSelected",
              let dict = message.body as? [String: Any] else { return }
        let nodeId = (dict["nodeId"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if nodeId.isEmpty {
            onNodeSelected?(nil)
            return
        }
        let node = KnowledgeMapSelectedNode(
            nodeId: nodeId,
            label: dict["label"] as? String ?? "",
            summary: dict["summary"] as? String ?? "",
            clusterId: dict["clusterId"] as? String ?? "",
            masteryStatus: dict["masteryStatus"] as? String ?? "unreviewed"
        )
        onNodeSelected?(node)
    }

    func loadIfNeeded(
        indexURL: URL,
        bundleDir: URL,
        in webView: WKWebView,
        onLoadFailed: @escaping (String) -> Void
    ) {
        guard !recoveryState.isTerminallyFailed(for: indexURL) else { return }
        self.allowedReadRoot = bundleDir
        self.onLoadFailed = onLoadFailed
        guard recoveryState.beginLoad(for: indexURL) else { return }
        startLoad(indexURL: indexURL, bundleDir: bundleDir, in: webView)
    }

    private func startLoad(indexURL: URL, bundleDir: URL, in webView: WKWebView) {
        pendingTask?.cancel()
        pendingTask = nil
        activeNavigation = nil

        if let cached = Self.cachedOfflineRuleList {
            webView.configuration.userContentController.removeAllContentRuleLists()
            webView.configuration.userContentController.add(cached)
            activeNavigation = webView.loadFileURL(indexURL, allowingReadAccessTo: bundleDir)
            return
        }

        pendingTask = Task { @MainActor [weak self, weak webView] in
            let ruleList = await Self.compileOfflineRuleList()
            guard !Task.isCancelled,
                  let self,
                  let webView,
                  self.recoveryState.loadedIndexURL == indexURL,
                  !self.recoveryState.isTerminallyFailed(for: indexURL) else { return }
            self.pendingTask = nil
            guard let ruleList else {
                self.recoveryState.markTerminallyFailed(for: indexURL)
                self.activeNavigation = nil
                self.onNodeSelected?(nil)
                self.onLoadFailed?(
                    "Could not initialize the offline security sandbox for this knowledge map."
                )
                return
            }
            Self.cachedOfflineRuleList = ruleList
            webView.configuration.userContentController.removeAllContentRuleLists()
            webView.configuration.userContentController.add(ruleList)
            self.activeNavigation = webView.loadFileURL(indexURL, allowingReadAccessTo: bundleDir)
        }
    }

    private static func compileOfflineRuleList() async -> WKContentRuleList? {
        guard let store = WKContentRuleListStore.default() else { return nil }
        return await withCheckedContinuation { continuation in
            store.compileContentRuleList(
                forIdentifier: ParallaxStoryWebPolicy.offlineContentRuleListIdentifier,
                encodedContentRuleList: ParallaxStoryWebPolicy.offlineContentRuleListJSON
            ) { ruleList, _ in
                continuation.resume(returning: ruleList)
            }
        }
    }

    func teardown(webView: WKWebView) {
        pendingTask?.cancel()
        pendingTask = nil
        activeNavigation = nil
        allowedReadRoot = nil
        recoveryState.reset()
        onNodeSelected = nil
        onLoadFailed = nil
        webView.navigationDelegate = nil
        webView.stopLoading()
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "meekerKnowledgeNodeSelected")
        webView.configuration.userContentController.removeAllContentRuleLists()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let url = recoveryState.loadedIndexURL,
              let root = allowedReadRoot,
              !recoveryState.isTerminallyFailed(for: url) else { return }

        switch recoveryState.recordProcessTermination(for: url) {
        case .retry:
            onNodeSelected?(nil)
            startLoad(indexURL: url, bundleDir: root, in: webView)
        case .exhausted:
            pendingTask?.cancel()
            pendingTask = nil
            activeNavigation = nil
            webView.stopLoading()
            onNodeSelected?(nil)
            onLoadFailed?(
                "The knowledge map viewer crashed repeatedly and could not recover. Tap Retry to reload."
            )
        case .ignored:
            break
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let navigation, let activeNavigation, navigation === activeNavigation else { return }
        self.activeNavigation = nil
        if let url = recoveryState.loadedIndexURL {
            recoveryState.recordDidFinish(for: url)
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        handleNavigationFailure(navigation, error: error)
    }

    func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: any Error
    ) {
        handleNavigationFailure(navigation, error: error)
    }

    private func handleNavigationFailure(_ navigation: WKNavigation?, error: any Error) {
        let isActiveNavigation: Bool
        if let navigation, let activeNavigation, navigation === activeNavigation {
            isActiveNavigation = true
            self.activeNavigation = nil
        } else {
            isActiveNavigation = false
        }
        guard let url = recoveryState.loadedIndexURL else { return }
        switch recoveryState.recordNavigationFailure(
            for: url,
            error: error,
            isActiveNavigation: isActiveNavigation,
            fallbackMessage: "Could not load this knowledge map."
        ) {
        case .ignore:
            return
        case .surfaceError(let message):
            pendingTask?.cancel()
            pendingTask = nil
            onNodeSelected?(nil)
            onLoadFailed?(message)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        guard let url = navigationAction.request.url else {
            decisionHandler(.cancel)
            return
        }
        if let root = allowedReadRoot, ParallaxStoryWebPolicy.isAllowedFileNavigation(url: url, bundleRoot: root) {
            decisionHandler(.allow)
            return
        }
        decisionHandler(.cancel)
    }
}

private struct KnowledgeMapOfflineWebView: UIViewRepresentable {
    let indexURL: URL
    let bundleDir: URL
    let onNodeSelected: (KnowledgeMapSelectedNode?) -> Void
    let onLoadFailed: (String) -> Void

    func makeCoordinator() -> KnowledgeMapOfflineWebCoordinator {
        let c = KnowledgeMapOfflineWebCoordinator()
        c.onNodeSelected = onNodeSelected
        return c
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.websiteDataStore = .nonPersistent()
        config.userContentController.add(
            KnowledgeMapWeakScriptHandler(target: context.coordinator),
            name: "meekerKnowledgeNodeSelected"
        )
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.contentInsetAdjustmentBehavior = .automatic
        webView.isInspectable = false
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.onNodeSelected = onNodeSelected
        context.coordinator.loadIfNeeded(
            indexURL: indexURL,
            bundleDir: bundleDir,
            in: webView,
            onLoadFailed: onLoadFailed
        )
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: KnowledgeMapOfflineWebCoordinator) {
        coordinator.teardown(webView: uiView)
    }
}
