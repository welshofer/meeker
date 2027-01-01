import MeekerCore
import SwiftUI
import UIKit
import WebKit

// MARK: - Presentation Model

struct NativeSlidesPresentation: Identifiable, Sendable, Hashable {
    let reportId: String
    let variant: SlidesVariant

    var id: String { "\(reportId)::\(variant.id)" }
}

private struct ActiveSlideTelemetry: Sendable, Equatable {
    var index: Int = 0
    var total: Int = 1
    var title: String = ""
    var speakerNotes: String = ""
    var bullets: [String] = []
}

// MARK: - Full-Screen Offline Native Slides Player & Rehearsal Coach Sheet

struct NativeSlidesPlayerSheet: View {
    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    let reportId: String
    let variant: SlidesVariant
    let onShareLink: (() -> Void)?

    @State private var loadState: LoadState = .loading
    @State private var reloadNonce: Int = 0
    @State private var activeSlide = ActiveSlideTelemetry()
    @State private var rehearsalElapsedSeconds: Int = 0
    @State private var isTimerRunning: Bool = false
    @State private var isExportingPPTX = false
    @State private var isExportingHandout = false
    @State private var isSyncingGoogle = false
    @State private var syncedGoogleURL: String?
    @State private var actionError: String?
    @State private var exportShareItem: IdentifiableShareURL?
    @State private var liveCoachContext: LiveSlidesContext?

    private struct IdentifiableShareURL: Identifiable {
        let id = UUID()
        let url: URL
    }

    private enum LoadState {
        case loading
        case ready(indexURL: URL, bundleDir: URL)
        case failed(String)
    }

    init(
        reportId: String,
        variant: SlidesVariant,
        onShareLink: (() -> Void)? = nil
    ) {
        self.reportId = reportId
        self.variant = variant
        self.onShareLink = onShareLink
    }

    private var effectiveGoogleSlidesURL: String? {
        if let synced = syncedGoogleURL?.trimmingCharacters(in: .whitespacesAndNewlines), !synced.isEmpty {
            return synced
        }
        let raw = variant.slidesUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }

    private var formattedTimer: String {
        String(format: "%02d:%02d", rehearsalElapsedSeconds / 60, rehearsalElapsedSeconds % 60)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ZStack {
                    Color(red: 0.04, green: 0.05, blue: 0.07).ignoresSafeArea()

                    switch loadState {
                    case .loading:
                        VStack(spacing: 14) {
                            Image(systemName: "play.rectangle.on.rectangle.fill")
                                .font(.system(size: 32, weight: .semibold))
                                .foregroundStyle(MeekerTheme.amber)
                            Text("Loading Native Slide Deck…")
                                .font(.headline.weight(.semibold))
                                .foregroundStyle(.white)
                            Text(variant.title)
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.7))
                                .multilineTextAlignment(.center)
                                .lineLimit(2)
                                .padding(.horizontal, 24)
                            ProgressView().tint(MeekerTheme.amber)
                        }
                        .padding(24)

                    case .failed(let message):
                        VStack(spacing: 14) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.system(size: 32, weight: .semibold))
                                .foregroundStyle(MeekerTheme.coral)
                            Text("Could Not Open Slide Deck")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(.white)
                            Text(message)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.72))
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
                                    .background(MeekerTheme.amber, in: Capsule())
                                    .foregroundStyle(MeekerTheme.onAccent)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(24)

                    case .ready(let indexURL, let bundleDir):
                        NativeSlidesOfflineWebView(
                            indexURL: indexURL,
                            bundleDir: bundleDir,
                            onSlideChanged: { telemetry in
                                activeSlide = telemetry
                            },
                            onSecurityPolicyFailed: { msg in
                                loadState = .failed(msg)
                            }
                        )
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if let actionError, !actionError.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "exclamationmark.circle.fill")
                            .foregroundStyle(MeekerTheme.coral)
                        Text(actionError)
                            .font(.caption)
                            .foregroundStyle(.white)
                            .lineLimit(2)
                        Spacer()
                        Button("Dismiss") { self.actionError = nil }
                            .font(.caption.weight(.bold))
                            .foregroundStyle(MeekerTheme.amber)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Color(red: 0.14, green: 0.10, blue: 0.11))
                }

                // Bottom Rehearsal & Export Dock
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        // Elapsed Rehearsal Timer pill
                        Button {
                            MeekerHaptics.lightTap()
                            isTimerRunning.toggle()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: isTimerRunning ? "pause.circle.fill" : "timer")
                                Text(formattedTimer)
                                    .monospacedDigit()
                            }
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(
                                isTimerRunning ? MeekerTheme.amber.opacity(0.22) : Color.white.opacity(0.1),
                                in: Capsule()
                            )
                            .foregroundStyle(isTimerRunning ? MeekerTheme.amber : .white)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Reset Timer", systemImage: "arrow.counterclockwise") {
                                isTimerRunning = false
                                rehearsalElapsedSeconds = 0
                            }
                        }

                        // Rehearse with Live Coach CTA
                        Button {
                            MeekerHaptics.lightTap()
                            launchLiveRehearsalCoach()
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "waveform.and.mic")
                                Text("Rehearse Live")
                            }
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(MeekerTheme.amber, in: Capsule())
                            .foregroundStyle(MeekerTheme.onAccent)
                        }
                        .buttonStyle(.plain)

                        // Export PowerPoint (.pptx)
                        Button {
                            MeekerHaptics.lightTap()
                            exportPowerPoint()
                        } label: {
                            HStack(spacing: 5) {
                                if isExportingPPTX {
                                    ProgressView().controlSize(.mini).tint(.white)
                                } else {
                                    Image(systemName: "doc.badge.arrow.up")
                                }
                                Text("Export .pptx")
                            }
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.11), in: Capsule())
                            .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .disabled(isExportingPPTX)

                        // Export 2-Up Speaker Notes Handout PDF
                        Button {
                            MeekerHaptics.lightTap()
                            exportHandoutPDF()
                        } label: {
                            HStack(spacing: 5) {
                                if isExportingHandout {
                                    ProgressView().controlSize(.mini).tint(.white)
                                } else {
                                    Image(systemName: "doc.richtext")
                                }
                                Text("Handout PDF")
                            }
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(Color.white.opacity(0.11), in: Capsule())
                            .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .disabled(isExportingHandout)

                        // 1-Tap Sync to Google Slides / Open in Google Slides
                        if let gUrl = effectiveGoogleSlidesURL, let url = ExternalWebURL.validated(gUrl) {
                            Button {
                                MeekerHaptics.lightTap()
                                openURL(url)
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: "arrow.up.right.square")
                                    Text("Google Slides")
                                }
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .background(Color.white.opacity(0.11), in: Capsule())
                                .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button {
                                MeekerHaptics.lightTap()
                                syncToGoogleSlides()
                            } label: {
                                HStack(spacing: 5) {
                                    if isSyncingGoogle {
                                        ProgressView().controlSize(.mini).tint(.white)
                                    } else {
                                        Image(systemName: "icloud.and.arrow.up")
                                    }
                                    Text(isSyncingGoogle ? "Syncing…" : "Sync to Google Slides")
                                }
                                .font(.caption.weight(.bold))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .background(Color.white.opacity(0.11), in: Capsule())
                                .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                            .disabled(isSyncingGoogle)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }
                .background(Color(red: 0.08, green: 0.09, blue: 0.13))
            }
            .navigationTitle(variant.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarBackground(Color(red: 0.08, green: 0.09, blue: 0.13), for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                        .foregroundStyle(.white)
                }
                if let onShareLink {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button {
                            MeekerHaptics.lightTap()
                            onShareLink()
                        } label: {
                            Image(systemName: "square.and.arrow.up")
                                .foregroundStyle(.white)
                        }
                        .accessibilityLabel("Share Web Reader Link")
                    }
                }
            }
            .task(id: reloadNonce) {
                await loadDeckBundle()
            }
            .task(id: isTimerRunning) {
                guard isTimerRunning else { return }
                while !Task.isCancelled && isTimerRunning {
                    try? await Task.sleep(for: .seconds(1))
                    if !Task.isCancelled && isTimerRunning {
                        rehearsalElapsedSeconds += 1
                    }
                }
            }
            .sheet(item: $exportShareItem) { item in
                ShareSheetActivity(items: [item.url])
            }
            .fullScreenCover(item: $liveCoachContext) { ctx in
                if let appModel {
                    LiveCompanionSheet(model: appModel, slidesContext: ctx)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func loadDeckBundle() async {
        guard let appModel else {
            loadState = .failed("App context unavailable.")
            return
        }
        loadState = .loading
        do {
            let pair = try await appModel.ensureNativeSlidesHTMLCached(
                reportId: reportId,
                variantId: variant.id,
                forceRefresh: reloadNonce > 0
            )
            loadState = .ready(indexURL: pair.indexURL, bundleDir: pair.bundleDir)
        } catch {
            loadState = .failed(error.localizedDescription)
        }
    }

    private func launchLiveRehearsalCoach() {
        let total = max(activeSlide.total, variant.slideCount ?? 1)
        let slideTitle = activeSlide.title.isEmpty ? variant.title : activeSlide.title
        liveCoachContext = LiveSlidesContext(
            reportId: reportId,
            variantId: variant.id,
            deckTitle: variant.title,
            activeSlideIndex: activeSlide.index,
            totalSlides: total,
            slideTitle: slideTitle,
            slideBullets: activeSlide.bullets,
            speakerNotes: activeSlide.speakerNotes,
            narrativeArcName: variant.narrativeArcName
        )
    }

    private func exportPowerPoint() {
        guard let appModel, !isExportingPPTX else { return }
        isExportingPPTX = true
        actionError = nil
        Task {
            defer { isExportingPPTX = false }
            do {
                let url = try await appModel.exportNativeSlidesPPTXFile(
                    reportId: reportId,
                    variantId: variant.id,
                    title: variant.title
                )
                MeekerHaptics.actionApproved()
                exportShareItem = IdentifiableShareURL(url: url)
            } catch {
                MeekerHaptics.warning()
                actionError = "Could not export PowerPoint: \(error.localizedDescription)"
            }
        }
    }

    private func exportHandoutPDF() {
        guard let appModel, !isExportingHandout else { return }
        isExportingHandout = true
        actionError = nil
        Task {
            defer { isExportingHandout = false }
            do {
                let html = try await appModel.fetchNativeSlidesHandoutHTML(
                    reportId: reportId,
                    variantId: variant.id
                )
                let pdfURL = try await ResearchPDFExporter.exportRawHTMLToPDF(
                    html: html,
                    documentTitle: "\(variant.title) Handout",
                    headerLabel: "Meeker Slides Handout"
                )
                MeekerHaptics.actionApproved()
                exportShareItem = IdentifiableShareURL(url: pdfURL)
            } catch {
                MeekerHaptics.warning()
                actionError = "Could not create Handout PDF: \(error.localizedDescription)"
            }
        }
    }

    private func syncToGoogleSlides() {
        guard let appModel, !isSyncingGoogle else { return }
        isSyncingGoogle = true
        actionError = nil
        Task {
            defer { isSyncingGoogle = false }
            do {
                let url = try await appModel.syncNativeSlidesToGoogleSlides(
                    reportId: reportId,
                    variantId: variant.id
                )
                syncedGoogleURL = url
            } catch {
                MeekerHaptics.warning()
                actionError = error.localizedDescription
            }
        }
    }
}

// MARK: - Fail-Closed Offline WKWebView with Slide Telemetry Bridge

private final class NativeSlidesWeakScriptHandler: NSObject, WKScriptMessageHandler {
    weak var target: NativeSlidesOfflineWebView.Coordinator?

    init(target: NativeSlidesOfflineWebView.Coordinator) {
        self.target = target
    }

    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        target?.handleScriptMessage(message)
    }
}

private struct NativeSlidesOfflineWebView: UIViewRepresentable {
    let indexURL: URL
    let bundleDir: URL
    let onSlideChanged: (ActiveSlideTelemetry) -> Void
    let onSecurityPolicyFailed: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            bundleDir: bundleDir,
            onSlideChanged: onSlideChanged,
            onSecurityPolicyFailed: onSecurityPolicyFailed
        )
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        let ucc = WKUserContentController()
        ucc.add(NativeSlidesWeakScriptHandler(target: context.coordinator), name: "meekerSlideChanged")
        config.userContentController = ucc

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.isInspectable = false

        context.coordinator.installOfflineRuleAndLoad(webView: webView, indexURL: indexURL, bundleDir: bundleDir)
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        context.coordinator.onSlideChanged = onSlideChanged
        context.coordinator.onSecurityPolicyFailed = onSecurityPolicyFailed
        if context.coordinator.loadedURL != indexURL {
            context.coordinator.installOfflineRuleAndLoad(webView: uiView, indexURL: indexURL, bundleDir: bundleDir)
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.teardown(webView: uiView)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private static var cachedOfflineRuleList: WKContentRuleList?
        var bundleDir: URL
        var onSlideChanged: ((ActiveSlideTelemetry) -> Void)?
        var onSecurityPolicyFailed: ((String) -> Void)?
        var loadedURL: URL?
        private var pendingLoadTask: Task<Void, Never>?

        init(
            bundleDir: URL,
            onSlideChanged: @escaping (ActiveSlideTelemetry) -> Void,
            onSecurityPolicyFailed: @escaping (String) -> Void
        ) {
            self.bundleDir = bundleDir
            self.onSlideChanged = onSlideChanged
            self.onSecurityPolicyFailed = onSecurityPolicyFailed
        }

        deinit {
            pendingLoadTask?.cancel()
        }

        func teardown(webView: WKWebView) {
            pendingLoadTask?.cancel()
            pendingLoadTask = nil
            onSlideChanged = nil
            onSecurityPolicyFailed = nil
            loadedURL = nil
            webView.stopLoading()
            webView.navigationDelegate = nil
            webView.configuration.userContentController.removeScriptMessageHandler(forName: "meekerSlideChanged")
            webView.configuration.userContentController.removeAllContentRuleLists()
        }

        func installOfflineRuleAndLoad(webView: WKWebView, indexURL: URL, bundleDir: URL) {
            self.bundleDir = bundleDir
            loadedURL = indexURL
            pendingLoadTask?.cancel()

            if let cached = Self.cachedOfflineRuleList {
                webView.configuration.userContentController.removeAllContentRuleLists()
                webView.configuration.userContentController.add(cached)
                webView.loadFileURL(indexURL, allowingReadAccessTo: bundleDir)
                return
            }

            pendingLoadTask = Task { @MainActor [weak self, weak webView] in
                let ruleList = await Self.compileOfflineRuleList()
                guard !Task.isCancelled,
                      let self,
                      let webView,
                      self.loadedURL == indexURL else { return }
                guard let ruleList else {
                    self.loadedURL = nil
                    self.onSecurityPolicyFailed?("Could not enforce offline slide security policy.")
                    return
                }
                Self.cachedOfflineRuleList = ruleList
                webView.configuration.userContentController.removeAllContentRuleLists()
                webView.configuration.userContentController.add(ruleList)
                webView.loadFileURL(indexURL, allowingReadAccessTo: bundleDir)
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

        func handleScriptMessage(_ message: WKScriptMessage) {
            guard message.name == "meekerSlideChanged",
                  let dict = message.body as? [String: Any] else { return }
            let idx = (dict["index"] as? Int) ?? 0
            let total = (dict["total"] as? Int) ?? 1
            let title = (dict["title"] as? String) ?? ""
            let notes = (dict["speakerNotes"] as? String) ?? ""
            let bullets = (dict["bullets"] as? [String]) ?? []
            onSlideChanged?(ActiveSlideTelemetry(index: idx, total: total, title: title, speakerNotes: notes, bullets: bullets))
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            guard let url = loadedURL else { return }
            loadedURL = nil
            installOfflineRuleAndLoad(webView: webView, indexURL: url, bundleDir: bundleDir)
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
            if ParallaxStoryWebPolicy.isAllowedFileNavigation(url: url, bundleRoot: bundleDir) {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
        }
    }
}

private struct ShareSheetActivity: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
