import MeekerCore
import SwiftUI
import UIKit
import WebKit

// MARK: - Presentation & Palette

struct InteractiveExplainerPresentation: Identifiable, Sendable, Hashable {
    let reportId: String
    let variant: InteractiveExplainerVariant

    var id: String { "\(reportId)::\(variant.id)" }
}

enum InteractiveExplainerPalette {
    /// Luminous emerald-teal accent distinct from Tutorial teal and Study Deck indigo.
    static let accent = Color(red: 0.06, green: 0.54, blue: 0.44)
}

// MARK: - Full-Screen Offline Interactive Explainer Reader Sheet

struct InteractiveExplainerReaderSheet: View {
    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?
    @Environment(\.dismiss) private var dismiss

    let reportId: String
    let variant: InteractiveExplainerVariant
    let onShare: (() -> Void)?

    @State private var loadState: LoadState = .loading
    @State private var reloadNonce: Int = 0
    @State private var showingRefineSheet = false
    @State private var refinePrompt = ""

    private enum LoadState {
        case loading
        case ready(indexURL: URL, bundleDir: URL)
        case failed(String)
    }

    init(
        reportId: String,
        variant: InteractiveExplainerVariant,
        onShare: (() -> Void)? = nil
    ) {
        self.reportId = reportId
        self.variant = variant
        self.onShare = onShare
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
                                .fill(InteractiveExplainerPalette.accent.opacity(0.16))
                                .frame(width: 68, height: 68)
                            Image(systemName: "slider.horizontal.below.square.and.square.filled")
                                .font(.system(size: 28, weight: .semibold))
                                .foregroundStyle(InteractiveExplainerPalette.accent)
                        }
                        Text("Loading Interactive Explainer…")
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
                        Text("Could Not Open Interactive Explainer")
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
                                .background(InteractiveExplainerPalette.accent, in: Capsule())
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(24)

                case .ready(let indexURL, let bundleDir):
                    InteractiveExplainerOfflineWebView(
                        indexURL: indexURL,
                        bundleDir: bundleDir,
                        onLoadFailed: { msg in
                            loadState = .failed(msg)
                        }
                    )
                    .ignoresSafeArea(edges: .bottom)
                }
            }
            .navigationTitle(variant.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        MeekerHaptics.lightTap()
                        showingRefineSheet = true
                    } label: {
                        Image(systemName: "wand.and.stars")
                    }
                    .accessibilityLabel("Refine Interactive Explainer")

                    if let onShare {
                        Button {
                            MeekerHaptics.lightTap()
                            onShare()
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                        }
                        .accessibilityLabel("Share Interactive Explainer")
                    }
                }
            }
            .sheet(isPresented: $showingRefineSheet) {
                NavigationStack {
                    Form {
                        Section("Refine Model & Levers") {
                            TextField(
                                "e.g. Add a tax-rate slider, compare a downturn scenario, or add a waterfall chart",
                                text: $refinePrompt,
                                axis: .vertical
                            )
                            .lineLimit(3...6)
                        }
                        Section {
                            Text("Builds a refined version alongside this explainer so earlier versions remain in Studio.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .navigationTitle("Refine Explainer")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Cancel") { showingRefineSheet = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Refine") {
                                let trimmed = refinePrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                                guard !trimmed.isEmpty, let appModel else { return }
                                showingRefineSheet = false
                                dismiss()
                                Task { @MainActor in
                                    _ = await appModel.generateInteractiveExplainer(
                                        for: reportId,
                                        domain: variant.parsedDomain,
                                        visualThemeId: variant.visualThemeId,
                                        instructions: trimmed,
                                        sourceVariantId: variant.id,
                                        force: true
                                    )
                                }
                            }
                            .disabled(refinePrompt.trimmingCharacters(in: .whitespacesAndNewlines).count < 3)
                        }
                    }
                }
                .presentationDetents([.medium])
            }
            .task(id: "\(reportId)|\(variant.id)|\(reloadNonce)") {
                await prepareExplainerBundle()
            }
        }
    }

    private func prepareExplainerBundle() async {
        loadState = .loading
        let reportId = reportId
        let variantId = variant.id
        let cache = ParallaxStoryCache.shared
        let bundleDir = cache.explainerDirectory(reportId: reportId, variantId: variantId)
        if reloadNonce == 0 {
            let cachedURL = await Task.detached(priority: .userInitiated) {
                cache.cachedExplainerHTMLURL(reportId: reportId, variantId: variantId)
            }.value
            guard !Task.isCancelled else { return }
            if let cachedURL {
                loadState = .ready(indexURL: cachedURL, bundleDir: bundleDir)
                return
            }
        }
        guard let appModel else {
            loadState = .failed("App model unavailable.")
            return
        }
        do {
            let htmlData = try await appModel.downloadInteractiveExplainerHTML(
                reportId: reportId,
                variantId: variantId
            )
            guard !Task.isCancelled else { return }
            let localURL = try await Task.detached(priority: .userInitiated) {
                try cache.writeExplainerHTML(
                    reportId: reportId,
                    variantId: variantId,
                    data: htmlData
                )
            }.value
            guard !Task.isCancelled else { return }
            loadState = .ready(indexURL: localURL, bundleDir: bundleDir)
        } catch {
            guard !Task.isCancelled else { return }
            let msg = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            loadState = .failed(msg.isEmpty ? "Could not download Interactive Explainer." : msg)
        }
    }
}

// MARK: - Fail-Closed Offline WKWebView (SEC-2)

@MainActor
private final class ExplainerOfflineWebCoordinator: NSObject, WKNavigationDelegate {
    private static var cachedOfflineRuleList: WKContentRuleList?
    private var recoveryState = OfflineWebViewRecoveryState()
    var loadedIndexURL: URL? { recoveryState.loadedIndexURL }
    var allowedReadRoot: URL?
    private var activeNavigation: WKNavigation?
    private var pendingTask: Task<Void, Never>?
    private var onLoadFailed: ((String) -> Void)?

    deinit {
        pendingTask?.cancel()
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
                self.onLoadFailed?(
                    "Could not initialize the offline security sandbox for this explainer."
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
        onLoadFailed = nil
        webView.navigationDelegate = nil
        webView.stopLoading()
        webView.configuration.userContentController.removeAllContentRuleLists()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let url = recoveryState.loadedIndexURL,
              let root = allowedReadRoot,
              !recoveryState.isTerminallyFailed(for: url) else { return }

        switch recoveryState.recordProcessTermination(for: url) {
        case .retry:
            startLoad(indexURL: url, bundleDir: root, in: webView)
        case .exhausted:
            pendingTask?.cancel()
            pendingTask = nil
            activeNavigation = nil
            webView.stopLoading()
            onLoadFailed?(
                "The interactive explainer viewer crashed repeatedly and could not recover. Tap Retry to reload."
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
            fallbackMessage: "Could not load this interactive explainer."
        ) {
        case .ignore:
            return
        case .surfaceError(let message):
            pendingTask?.cancel()
            pendingTask = nil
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

private struct InteractiveExplainerOfflineWebView: UIViewRepresentable {
    let indexURL: URL
    let bundleDir: URL
    let onLoadFailed: (String) -> Void

    func makeCoordinator() -> ExplainerOfflineWebCoordinator {
        ExplainerOfflineWebCoordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.websiteDataStore = .nonPersistent()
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
        context.coordinator.loadIfNeeded(
            indexURL: indexURL,
            bundleDir: bundleDir,
            in: webView,
            onLoadFailed: onLoadFailed
        )
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: ExplainerOfflineWebCoordinator) {
        coordinator.teardown(webView: uiView)
    }
}
