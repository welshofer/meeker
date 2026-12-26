import MeekerCore
import SwiftUI
import UIKit
import WebKit

/// Shared ephemeral WebKit data store so all offline MathML views reuse one warm WebContent process
/// instead of spawning a separate XPC process per equation row (which causes blank/throttled renders on push).
@MainActor
private enum MathWebKitPool {
    static let nonPersistentStore: WKWebsiteDataStore = .nonPersistent()
    /// Non-routable local origin so WebKit's site-isolation shares one warm WebContent process
    /// across all offline MathML views instead of spawning a new XPC process per `baseURL: nil` load.
    static let localBaseURL = URL(string: "https://math.meeker.invalid/")!

    static func isAllowedInitialNavigation(_ action: WKNavigationAction) -> Bool {
        guard action.navigationType == .other, (action.targetFrame?.isMainFrame ?? true) else {
            return false
        }
        guard let url = action.request.url else { return true }
        return url.absoluteString == "about:blank" || url == localBaseURL
    }
}

/// WKWebView subclass that notifies its coordinator when layout width changes so DOM height
/// re-measures cleanly without ever canceling or reloading the HTML document.
private final class MathSizingWKWebView: WKWebView {
    var onLayoutWidthChanged: ((CGFloat) -> Void)?
    private var lastReportedWidth: CGFloat = 0

    override func layoutSubviews() {
        super.layoutSubviews()
        let w = bounds.width
        if w > 1, abs(w - lastReportedWidth) >= 2 {
            lastReportedWidth = w
            onLayoutWidthChanged?(w)
        }
    }
}

/// Renders a single mathematical expression natively via WebKit MathML Core with zero JavaScript,
/// strict offline CSP (`default-src 'none'`), and tight intrinsic height sizing without layout feedback loops.
struct MathMLWebView: UIViewRepresentable {
    let latex: String
    var rawMathML: String? = nil
    let isDark: Bool
    var fontSizePt: CGFloat = 20
    var centered: Bool = true
    @Binding var measuredHeight: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator(measuredHeight: $measuredHeight)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = MathWebKitPool.nonPersistentStore

        let initialHeight = max(28, measuredHeight)
        let webView = MathSizingWKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: initialHeight), configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = true
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.alwaysBounceVertical = false
        webView.scrollView.bouncesZoom = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.navigationDelegate = context.coordinator
        let coordinator = context.coordinator
        webView.onLayoutWidthChanged = { [weak webView, weak coordinator] _ in
            guard let webView, let coordinator, coordinator.hasFinishedLoading else { return }
            coordinator.measureExactStageHeight(in: webView)
        }

        loadIfNeeded(into: webView, coordinator: context.coordinator)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.measuredHeight = $measuredHeight
        loadIfNeeded(into: webView, coordinator: context.coordinator)
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        (uiView as? MathSizingWKWebView)?.onLayoutWidthChanged = nil
        uiView.navigationDelegate = nil
        uiView.stopLoading()
    }

    private func loadIfNeeded(into webView: WKWebView, coordinator: Coordinator) {
        let key = "\(latex)\u{1F}\(rawMathML ?? "")\u{1F}\(isDark)\u{1F}\(Int((fontSizePt * 10).rounded()))\u{1F}\(centered)"
        guard coordinator.lastRenderedKey != key else { return }
        coordinator.lastRenderedKey = key
        coordinator.hasFinishedLoading = false
        let html = MathMLRenderer.buildDisplayHTML(
            latex: latex,
            rawMathML: rawMathML,
            isDark: isDark,
            fontSizePt: Double(fontSizePt),
            displayMode: true,
            centered: centered
        )
        coordinator.lastHTML = html
        webView.loadHTMLString(html, baseURL: MathWebKitPool.localBaseURL)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var measuredHeight: Binding<CGFloat>
        var lastRenderedKey: String?
        var lastHTML: String?
        var hasFinishedLoading = false

        init(measuredHeight: Binding<CGFloat>) {
            self.measuredHeight = measuredHeight
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            hasFinishedLoading = true
            measureExactStageHeight(in: webView)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            if let html = lastHTML {
                hasFinishedLoading = false
                webView.loadHTMLString(html, baseURL: MathWebKitPool.localBaseURL)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            decisionHandler(MathWebKitPool.isAllowedInitialNavigation(navigationAction) ? .allow : .cancel)
        }

        func measureExactStageHeight(in webView: WKWebView) {
            // Host-side isolated `.defaultClient` layout probe works even with `allowsContentJavaScript = false`
            // and measures exact DOM height immune to WebKit's ~95pt `scrollView.contentSize` viewport floor.
            let script = "Math.ceil(((document.querySelector('.math-stage') || document.body).getBoundingClientRect().height) || 0)"
            webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
                guard let self, case let .success(value) = result, let raw = value as? NSNumber else { return }
                let h = CGFloat(raw.doubleValue)
                guard h.isFinite, h >= 14 else { return }
                let target = min(300, max(24, ceil(h) + 2))
                if abs(target - self.measuredHeight.wrappedValue) >= 1 {
                    self.measuredHeight.wrappedValue = target
                }
            }
        }
    }
}

/// Drop-in text view that uses native SwiftUI `Text` for normal prose and automatically upgrades
/// to zero-JS WebKit MathML Core whenever the string contains renderable `$...$`, `$$...$$`,
/// `\(...\)`, or `\[...\]` mathematical expressions.
struct MathAwareText: View {
    let text: String
    var font: Font = .body
    var fontSizePt: CGFloat = 17
    var lineSpacing: CGFloat = 3
    var lineLimit: Int? = nil

    var body: some View {
        if MathMLRenderer.containsRenderableMath(text) {
            LiveMathProseTurnView(text: text, fontSizePt: fontSizePt)
        } else {
            Text(text)
                .font(font)
                .lineSpacing(lineSpacing)
                .lineLimit(lineLimit)
                .textSelection(.enabled)
        }
    }
}

/// Renders natural-language prose containing `$...$`, `$$...$$`, `\(...\)`, or `\[...\]`
/// seamlessly as native WebKit MathML Core so raw dollar wrappers and carets never appear on screen.
struct LiveMathProseTurnView: View {
    let text: String
    var fontSizePt: CGFloat = 17

    @Environment(\.colorScheme) private var colorScheme
    @State private var measuredHeight: CGFloat

    init(text: String, fontSizePt: CGFloat = 17) {
        self.text = text
        self.fontSizePt = fontSizePt
        _measuredHeight = State(initialValue: CGFloat(MathMLRenderer.estimatedProseHeight(for: text, widthPt: 300, fontSizePt: Double(fontSizePt))))
    }

    var body: some View {
        MathProseWebView(
            text: text,
            isDark: colorScheme == .dark,
            fontSizePt: fontSizePt,
            measuredHeight: $measuredHeight
        )
        .frame(height: measuredHeight)
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("live.math.prose")
        .accessibilityLabel(MathMLRenderer.accessibleSummary(for: text))
    }
}

private struct MathProseWebView: UIViewRepresentable {
    let text: String
    let isDark: Bool
    var fontSizePt: CGFloat = 17
    @Binding var measuredHeight: CGFloat

    func makeCoordinator() -> Coordinator {
        Coordinator(measuredHeight: $measuredHeight)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = MathWebKitPool.nonPersistentStore

        let webView = MathSizingWKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: max(28, measuredHeight)), configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.alwaysBounceVertical = false
        webView.scrollView.bouncesZoom = false
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.navigationDelegate = context.coordinator
        let coordinator = context.coordinator
        webView.onLayoutWidthChanged = { [weak webView, weak coordinator] _ in
            guard let webView, let coordinator, coordinator.hasFinishedLoading else { return }
            coordinator.measureExactProseHeight(in: webView)
        }

        loadIfNeeded(into: webView, coordinator: context.coordinator)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.measuredHeight = $measuredHeight
        loadIfNeeded(into: webView, coordinator: context.coordinator)
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        (uiView as? MathSizingWKWebView)?.onLayoutWidthChanged = nil
        uiView.navigationDelegate = nil
        uiView.stopLoading()
    }

    private func loadIfNeeded(into webView: WKWebView, coordinator: Coordinator) {
        let key = "\(text)\u{1F}\(isDark)\u{1F}\(Int((fontSizePt * 10).rounded()))"
        guard coordinator.lastRenderedKey != key else { return }
        coordinator.lastRenderedKey = key
        coordinator.hasFinishedLoading = false
        let html = MathMLRenderer.buildMixedProseHTML(text, isDark: isDark, fontSizePt: Double(fontSizePt))
        coordinator.lastHTML = html
        webView.loadHTMLString(html, baseURL: MathWebKitPool.localBaseURL)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var measuredHeight: Binding<CGFloat>
        var lastRenderedKey: String?
        var lastHTML: String?
        var hasFinishedLoading = false

        init(measuredHeight: Binding<CGFloat>) {
            self.measuredHeight = measuredHeight
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            hasFinishedLoading = true
            measureExactProseHeight(in: webView)
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            if let html = lastHTML {
                hasFinishedLoading = false
                webView.loadHTMLString(html, baseURL: MathWebKitPool.localBaseURL)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            decisionHandler(MathWebKitPool.isAllowedInitialNavigation(navigationAction) ? .allow : .cancel)
        }

        func measureExactProseHeight(in webView: WKWebView) {
            let script = "Math.ceil(((document.querySelector('.math-prose') || document.body).getBoundingClientRect().height) || 0)"
            webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
                guard let self, case let .success(value) = result, let raw = value as? NSNumber else { return }
                let h = CGFloat(raw.doubleValue)
                guard h.isFinite, h >= 14 else { return }
                let target = min(4000, max(24, ceil(h) + 4))
                if abs(target - self.measuredHeight.wrappedValue) >= 1 {
                    self.measuredHeight.wrappedValue = target
                }
            }
        }
    }
}

/// Interactive native MathML card displayed inline in Live Companion's output box
/// when Meeker solves a math problem from the camera or voice.
/// Uses tight vertical rhythm so Problem, expanded line-by-line Steps, and Result fit compactly together.
struct MathExpressionCardView: View {
    let expression: LiveMathExpression

    @Environment(\.colorScheme) private var colorScheme
    @State private var resultHeight: CGFloat
    @State private var problemHeight: CGFloat
    @State private var stepsHeight: CGFloat
    @State private var showSteps = true
    @State private var copiedLatex = false

    init(expression: LiveMathExpression) {
        self.expression = expression
        let initialResult = MathMLRenderer.estimatedHeight(for: expression.resultLatex, fontSizePt: 20)
        let initialProblem = MathMLRenderer.estimatedHeight(for: expression.problemLatex ?? "", fontSizePt: 16)
        let initialSteps = expression.steps.reduce(0.0) { total, step in
            total + 20.0 + MathMLRenderer.estimatedHeight(for: step.latex, fontSizePt: 16)
        }
        _resultHeight = State(initialValue: CGFloat(initialResult))
        _problemHeight = State(initialValue: CGFloat(initialProblem))
        _stepsHeight = State(initialValue: CGFloat(max(36, initialSteps)))
    }

    private var shouldShowSeparateProblem: Bool {
        guard let rawProblem = expression.problemLatex?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawProblem.isEmpty else {
            return false
        }
        let compactProblem = rawProblem.replacingOccurrences(of: " ", with: "")
        let compactResult = expression.resultLatex.replacingOccurrences(of: " ", with: "")
        return !compactResult.contains(compactProblem)
    }

    private var copyableText: String {
        let latex = expression.resultLatex.trimmingCharacters(in: .whitespacesAndNewlines)
        if !latex.isEmpty { return latex }
        return expression.resultMathML?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private var voiceOverSummary: String {
        let spoken = MathMLRenderer.accessibleSummary(for: expression.resultLatex)
        if spoken.isEmpty { return expression.title }
        return "\(expression.title): \(spoken)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "function")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MeekerTheme.amber)
                    .accessibilityHidden(true)

                Text(expression.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                Spacer(minLength: 4)

                if !copyableText.isEmpty {
                    Button(action: copyLatex) {
                        Label(copiedLatex ? "Copied" : "Copy LaTeX", systemImage: copiedLatex ? "checkmark" : "doc.on.doc")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(copiedLatex ? MeekerTheme.sage : Color.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(MeekerTheme.field, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(copiedLatex ? "LaTeX copied" : "Copy LaTeX expression")
                }
            }

            if shouldShowSeparateProblem, let problemLatex = expression.problemLatex {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Problem")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .textCase(.uppercase)

                    MathMLWebView(
                        latex: problemLatex,
                        rawMathML: expression.problemMathML,
                        isDark: colorScheme == .dark,
                        fontSizePt: 16,
                        centered: false,
                        measuredHeight: $problemHeight
                    )
                    .frame(height: problemHeight)
                }
            }

            if !expression.steps.isEmpty {
                Divider().padding(.vertical, 1)
                Button {
                    withAnimation(.snappy(duration: 0.22)) {
                        showSteps.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(showSteps ? "Hide steps" : "Show steps (\(expression.steps.count))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MeekerTheme.amber)
                        Image(systemName: showSteps ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(MeekerTheme.amber)
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                    .padding(.vertical, 1)
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("live.math.stepsToggle")

                if showSteps {
                    // Render all derivation steps in ONE shared MathDocumentWebView instead of N separate WKWebViews.
                    MathDocumentWebView(
                        html: MathMLRenderer.buildStepsHTML(
                            expression.steps,
                            isDark: colorScheme == .dark,
                            fontSizePt: 16
                        ),
                        scrollable: false,
                        measuredHeight: $stepsHeight
                    )
                    .frame(height: stepsHeight)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                if !expression.steps.isEmpty {
                    Text("Result")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(MeekerTheme.amber)
                        .textCase(.uppercase)
                        .padding(.top, 2)
                }

                MathMLWebView(
                    latex: expression.resultLatex,
                    rawMathML: expression.resultMathML,
                    isDark: colorScheme == .dark,
                    fontSizePt: 20,
                    centered: true,
                    measuredHeight: $resultHeight
                )
                .frame(height: resultHeight)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(MeekerTheme.field, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(voiceOverSummary)
            }

            if let note = expression.note?.trimmingCharacters(in: .whitespacesAndNewlines), !note.isEmpty {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 1)
            }
        }
        .padding(11)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("live.math.card")
    }

    private func copyLatex() {
        UIPasteboard.general.string = copyableText
        MeekerHaptics.lightTap()
        copiedLatex = true
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            copiedLatex = false
        }
    }
}

/// Interactive image card rendered inline in Live Companion when Meeker plots a mathematical graph,
/// transforms a live camera scene (e.g. manga, cartoon, black & white), or generates a voice-prompted visual.
struct LiveImageCardView: View {
    let generatedImage: LiveGeneratedImage

    @State private var decodedImage: UIImage?
    @State private var decodeAttempted = false
    @State private var showingFullScreen = false
    @State private var savedToPhotos = false

    private var imageCacheKey: String {
        "liveimg::\(generatedImage.id)::\(generatedImage.imageBase64.count)"
    }

    init(generatedImage: LiveGeneratedImage) {
        self.generatedImage = generatedImage
        let key = "liveimg::\(generatedImage.id)::\(generatedImage.imageBase64.count)"
        // O(1) memory-cache lookup only — never Base64-decode or allocate UIImage(data:) inside init/body.
        let cached = DecodedImageCache.shared.cachedImage(forKey: key)
        _decodedImage = State(initialValue: cached)
        _decodeAttempted = State(initialValue: cached != nil)
    }

    private var iconName: String {
        switch generatedImage.mode {
        case "graph": return "chart.xyaxis.line"
        case "camera_remix": return "wand.and.stars"
        default: return "photo.badge.sparkles"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: iconName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MeekerTheme.amber)
                    .accessibilityHidden(true)

                Text(generatedImage.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                Spacer(minLength: 4)

                if let uiImage = decodedImage {
                    Button(action: { saveToPhotos(uiImage) }) {
                        Label(savedToPhotos ? "Saved" : "Save", systemImage: savedToPhotos ? "checkmark" : "square.and.arrow.down")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(savedToPhotos ? MeekerTheme.sage : Color.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(MeekerTheme.field, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(savedToPhotos ? "Saved to Photos" : "Save image to Photos")

                    ShareLink(
                        item: Image(uiImage: uiImage),
                        preview: SharePreview(generatedImage.title, image: Image(uiImage: uiImage))
                    ) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(6)
                            .background(MeekerTheme.field, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Share generated image")
                }
            }

            if let uiImage = decodedImage {
                Button {
                    showingFullScreen = true
                } label: {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 320)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("View \(generatedImage.title) full screen")
            } else if !decodeAttempted {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "exclamationmark.triangle")
                        .foregroundStyle(.secondary)
                    Text("Unable to decode image.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 12)
            }

            if let caption = generatedImage.caption?.trimmingCharacters(in: .whitespacesAndNewlines), !caption.isEmpty {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(11)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("live.image.card")
        .task(id: imageCacheKey) {
            if let cached = DecodedImageCache.shared.cachedImage(forKey: imageCacheKey) {
                decodedImage = cached
                decodeAttempted = true
                return
            }
            let img = await DecodedImageCache.shared.image(
                forKey: imageCacheKey,
                base64: generatedImage.imageBase64,
                maxPixelDimension: 1600
            )
            guard !Task.isCancelled else { return }
            decodedImage = img
            decodeAttempted = true
        }
        .sheet(isPresented: $showingFullScreen) {
            if let uiImage = decodedImage {
                ZoomableVisualLightboxView(
                    uiImage: uiImage,
                    title: generatedImage.title,
                    caption: generatedImage.caption,
                    onDone: { showingFullScreen = false }
                )
            }
        }
    }

    private func saveToPhotos(_ image: UIImage) {
        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
        MeekerHaptics.actionApproved()
        savedToPhotos = true
        Task {
            try? await Task.sleep(for: .seconds(2.2))
            savedToPhotos = false
        }
    }
}

/// Standalone centered native MathML block used in Memory Notes, Key Takeaways, and Transcripts
/// for `$$...$$` / `\[...\]` display equations.
struct MathDisplayBlockView: View {
    let latex: String
    var fontSizePt: CGFloat = 19

    @Environment(\.colorScheme) private var colorScheme
    @State private var measuredHeight: CGFloat

    init(latex: String, fontSizePt: CGFloat = 19) {
        self.latex = latex
        self.fontSizePt = fontSizePt
        _measuredHeight = State(initialValue: CGFloat(MathMLRenderer.estimatedHeight(for: latex, fontSizePt: Double(fontSizePt))))
    }

    var body: some View {
        MathMLWebView(
            latex: latex,
            isDark: colorScheme == .dark,
            fontSizePt: fontSizePt,
            centered: true,
            measuredHeight: $measuredHeight
        )
        .frame(height: measuredHeight)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(MeekerTheme.field, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityIdentifier("memory.math.block")
        .accessibilityLabel(MathMLRenderer.accessibleSummary(for: latex))
    }
}

/// Loads and displays a saved Live Companion visual (graph, camera remix, or generated image)
/// inside Memory, preserving Save, Share, and full-screen zoom actions.
struct SavedSessionVisualCardView: View {
    let model: MeekerAppModel
    let sessionId: String
    let visual: SessionSavedVisual

    @State private var loadedImage: UIImage?
    @State private var isLoading = true
    @State private var showingFullScreen = false
    @State private var savedToPhotos = false

    private var iconName: String {
        switch visual.mode {
        case "graph": return "chart.xyaxis.line"
        case "camera_remix": return "wand.and.stars"
        default: return "photo.badge.sparkles"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: iconName)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MeekerTheme.amber)
                    .accessibilityHidden(true)

                Text(MathMLRenderer.prettyPlainText(for: visual.title))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)

                Spacer(minLength: 4)

                if let uiImage = loadedImage {
                    Button {
                        UIImageWriteToSavedPhotosAlbum(uiImage, nil, nil, nil)
                        MeekerHaptics.actionApproved()
                        savedToPhotos = true
                        Task {
                            try? await Task.sleep(for: .seconds(2.2))
                            savedToPhotos = false
                        }
                    } label: {
                        Label(savedToPhotos ? "Saved" : "Save", systemImage: savedToPhotos ? "checkmark" : "square.and.arrow.down")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(savedToPhotos ? MeekerTheme.sage : Color.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(MeekerTheme.field, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(savedToPhotos ? "Saved to Photos" : "Save image to Photos")

                    ShareLink(
                        item: Image(uiImage: uiImage),
                        preview: SharePreview(visual.title, image: Image(uiImage: uiImage))
                    ) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(6)
                            .background(MeekerTheme.field, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Share saved visual")
                }
            }

            if let uiImage = loadedImage {
                Button {
                    showingFullScreen = true
                } label: {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: 320)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("View \(MathMLRenderer.prettyPlainText(for: visual.title)) full screen")
            } else if isLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading saved visual…")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 72)
                .background(MeekerTheme.field, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                    Text("Visual unavailable offline.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 10)
            }

            if let caption = visual.caption?.trimmingCharacters(in: .whitespacesAndNewlines), !caption.isEmpty {
                MathAwareText(text: caption, font: .caption, fontSizePt: 13)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(11)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("memory.visual.card")
        .task(id: visual.assetId) {
            isLoading = true
            loadedImage = await model.loadSessionVisualImage(sessionId: sessionId, assetId: visual.assetId)
            isLoading = false
        }
        .sheet(isPresented: $showingFullScreen) {
            if let uiImage = loadedImage {
                ZoomableVisualLightboxView(
                    uiImage: uiImage,
                    title: MathMLRenderer.prettyPlainText(for: visual.title),
                    caption: visual.caption.map { MathMLRenderer.prettyPlainText(for: $0) },
                    onDone: { showingFullScreen = false }
                )
            }
        }
    }
}

/// Interactive single-identity pinch/pan/double-tap visual lightbox shared by Live and Memory visual cards.
private struct ZoomableVisualLightboxView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let uiImage: UIImage
    let title: String
    let caption: String?
    let onDone: () -> Void

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var viewportSize: CGSize = .zero

    private var imageAspectRatio: Double? {
        guard uiImage.size.width > 0, uiImage.size.height > 0 else { return nil }
        return Double(uiImage.size.width / uiImage.size.height)
    }

    private var accessibilityDescription: String {
        let trimmedCaption = caption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmedCaption.isEmpty { return title }
        return "\(title). \(trimmedCaption)"
    }

    private func boundedOffset(_ proposed: CGSize, for targetScale: CGFloat) -> CGSize {
        let clamped = FigureZoomPolicy.clampedOffset(
            width: Double(proposed.width),
            height: Double(proposed.height),
            scale: Double(targetScale),
            containerWidth: Double(viewportSize.width),
            containerHeight: Double(viewportSize.height),
            aspectRatio: imageAspectRatio
        )
        return CGSize(width: clamped.width, height: clamped.height)
    }

    private func applyScale(_ target: Double) {
        let clamped = FigureZoomPolicy.clampedScale(target)
        let effective = FigureZoomPolicy.canReset(scale: clamped) ? clamped : FigureZoomPolicy.minScale
        let cgScale = CGFloat(effective)
        let nextOffset = FigureZoomPolicy.canReset(scale: effective)
            ? boundedOffset(offset, for: cgScale)
            : .zero
        withAnimation(reduceMotion ? nil : .snappy) {
            scale = cgScale
            lastScale = cgScale
            offset = nextOffset
            lastOffset = nextOffset
        }
    }

    var body: some View {
        let magnification = MagnificationGesture()
            .onChanged { value in
                let nextScale = CGFloat(FigureZoomPolicy.clampedScale(Double(lastScale * value)))
                scale = nextScale
                offset = boundedOffset(offset, for: nextScale)
            }
            .onEnded { _ in
                if !FigureZoomPolicy.canReset(scale: Double(scale)) {
                    let minScale = CGFloat(FigureZoomPolicy.minScale)
                    withAnimation(reduceMotion ? nil : .snappy) {
                        scale = minScale
                        offset = .zero
                    }
                    lastScale = minScale
                    lastOffset = .zero
                } else {
                    lastScale = scale
                    let bounded = boundedOffset(offset, for: scale)
                    withAnimation(reduceMotion ? nil : .snappy) {
                        offset = bounded
                    }
                    lastOffset = bounded
                }
            }
        let canPan = FigureZoomPolicy.canReset(scale: Double(scale))

        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .clipped()
                    .contentShape(Rectangle())
                    .onGeometryChange(for: CGSize.self) { proxy in
                        proxy.size
                    } action: { _, newSize in
                        viewportSize = newSize
                        let bounded = boundedOffset(offset, for: scale)
                        offset = bounded
                        lastOffset = bounded
                    }
                    .onTapGesture(count: 2) {
                        applyScale(FigureZoomPolicy.toggledDoubleTapScale(from: Double(scale)))
                    }
                    .gesture(
                        DragGesture(minimumDistance: 4)
                            .onChanged { value in
                                let proposed = CGSize(
                                    width: lastOffset.width + value.translation.width,
                                    height: lastOffset.height + value.translation.height
                                )
                                offset = boundedOffset(proposed, for: scale)
                            }
                            .onEnded { _ in
                                let bounded = boundedOffset(offset, for: scale)
                                offset = bounded
                                lastOffset = bounded
                            },
                        isEnabled: canPan
                    )
                    .simultaneousGesture(magnification)
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isImage)
                    .accessibilityLabel(accessibilityDescription)
                    .accessibilityValue(FigureZoomPolicy.accessibilityZoomLabel(for: Double(scale)))
                    .accessibilityAction(named: "Zoom In") {
                        applyScale(FigureZoomPolicy.steppedScale(from: Double(scale), delta: FigureZoomPolicy.stepDelta))
                    }
                    .accessibilityAction(named: "Zoom Out") {
                        applyScale(FigureZoomPolicy.steppedScale(from: Double(scale), delta: -FigureZoomPolicy.stepDelta))
                    }
                    .accessibilityAction(named: "Reset Zoom") {
                        applyScale(FigureZoomPolicy.minScale)
                    }
            }
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done", action: onDone)
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if canPan {
                        Button("Reset") {
                            applyScale(FigureZoomPolicy.minScale)
                        }
                        .accessibilityLabel("Reset zoom")
                    }
                    ShareLink(
                        item: Image(uiImage: uiImage),
                        preview: SharePreview(title, image: Image(uiImage: uiImage))
                    )
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// Single-WebView offline MathML document host used for Notes, Key Takeaways, and full Transcripts
/// so multi-equation documents render in ~25ms inside one warm WebKit surface with zero blank flashes.
struct MathDocumentWebView: UIViewRepresentable {
    let html: String
    let scrollable: Bool
    var measuredHeight: Binding<CGFloat>? = nil

    func makeCoordinator() -> Coordinator {
        Coordinator(measuredHeight: measuredHeight)
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = MathWebKitPool.nonPersistentStore

        let initialHeight = max(32, measuredHeight?.wrappedValue ?? 320)
        let webView = MathSizingWKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: initialHeight), configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = scrollable
        webView.scrollView.showsVerticalScrollIndicator = scrollable
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.scrollView.alwaysBounceVertical = scrollable
        webView.scrollView.bouncesZoom = false
        webView.scrollView.contentInsetAdjustmentBehavior = scrollable ? .automatic : .never
        webView.navigationDelegate = context.coordinator
        if !scrollable {
            let coordinator = context.coordinator
            webView.onLayoutWidthChanged = { [weak webView, weak coordinator] _ in
                guard let webView, let coordinator, coordinator.hasFinishedLoading else { return }
                coordinator.measureExactDocHeight(in: webView)
            }
        }

        loadIfNeeded(into: webView, coordinator: context.coordinator)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.measuredHeight = measuredHeight
        webView.scrollView.isScrollEnabled = scrollable
        loadIfNeeded(into: webView, coordinator: context.coordinator)
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        (uiView as? MathSizingWKWebView)?.onLayoutWidthChanged = nil
        uiView.navigationDelegate = nil
        uiView.stopLoading()
    }

    private func loadIfNeeded(into webView: WKWebView, coordinator: Coordinator) {
        guard coordinator.lastHTML != html else { return }
        coordinator.lastHTML = html
        coordinator.hasFinishedLoading = false
        webView.loadHTMLString(html, baseURL: MathWebKitPool.localBaseURL)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var measuredHeight: Binding<CGFloat>?
        var lastHTML: String?
        var hasFinishedLoading = false

        init(measuredHeight: Binding<CGFloat>?) {
            self.measuredHeight = measuredHeight
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            hasFinishedLoading = true
            if measuredHeight != nil {
                measureExactDocHeight(in: webView)
            }
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            if let html = lastHTML {
                hasFinishedLoading = false
                webView.loadHTMLString(html, baseURL: MathWebKitPool.localBaseURL)
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            decisionHandler(MathWebKitPool.isAllowedInitialNavigation(navigationAction) ? .allow : .cancel)
        }

        func measureExactDocHeight(in webView: WKWebView) {
            guard measuredHeight != nil else { return }
            let script = "Math.ceil(((document.querySelector('.math-doc') || document.body).getBoundingClientRect().height) || 0)"
            webView.evaluateJavaScript(script, in: nil, in: .defaultClient) { [weak self] result in
                guard let self, let binding = self.measuredHeight,
                      case let .success(value) = result, let raw = value as? NSNumber else { return }
                let h = CGFloat(raw.doubleValue)
                guard h.isFinite, h >= 14 else { return }
                let target = min(6000, max(24, ceil(h) + 4))
                if abs(target - binding.wrappedValue) >= 1 {
                    binding.wrappedValue = target
                }
            }
        }
    }
}

/// Renders a complete Memory conversation transcript chronologically — speaker turns,
/// inline `$...$` equations, standalone `$$...$$` display math blocks, and imported source scans.
/// Uses a single native scrollable MathML WebView when math is present so even huge transcripts render instantly.
struct MemoryTranscriptContentView: View {
    let transcript: String
    var wordCount: Int? = nil

    @Environment(\.colorScheme) private var colorScheme

    private var entries: [MemoryTranscriptEntry] {
        MathMLRenderer.parseTranscriptEntries(transcript)
    }

    var body: some View {
        if MathMLRenderer.containsRenderableMath(transcript) {
            MathDocumentWebView(
                html: MathMLRenderer.buildTranscriptHTML(
                    transcript,
                    wordCount: wordCount,
                    isDark: colorScheme == .dark,
                    fontSizePt: 16,
                    pagePaddingPx: 16
                ),
                scrollable: true
            )
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("memory.transcript.mathdoc")
            .accessibilityLabel(MathMLRenderer.prettyPlainText(for: transcript))
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let wordCount {
                        Text("\(wordCount) words")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    ForEach(entries) { entry in
                        switch entry.role {
                        case .user:
                            VStack(alignment: .leading, spacing: 3) {
                                Text(entry.speakerLabel ?? "You")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .textCase(.uppercase)
                                Text(entry.text)
                                    .font(.headline)
                                    .textSelection(.enabled)
                            }
                        case .assistant:
                            VStack(alignment: .leading, spacing: 4) {
                                Text(entry.speakerLabel ?? "Meeker")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(MeekerTheme.amber)
                                    .textCase(.uppercase)
                                Text(entry.text)
                                    .font(.body)
                                    .lineSpacing(4)
                                    .textSelection(.enabled)
                            }
                        case .displayMath:
                            MathDisplayBlockView(latex: entry.text, fontSizePt: 19)
                        case .note:
                            Text(entry.text)
                                .font(.body)
                                .lineSpacing(4)
                                .textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            }
        }
    }
}

/// Full-screen Notes reader in Memory: uses a single native scrollable MathML WebView when math is present
/// (instant render, zero clipping) and native SwiftUI `MarkdownOutlineView` for plain text notes.
struct MemoryNotesContentView: View {
    let markdown: String
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if MathMLRenderer.containsRenderableMath(markdown) {
            MathDocumentWebView(
                html: MathMLRenderer.buildMarkdownOutlineHTML(
                    markdown,
                    isDark: colorScheme == .dark,
                    fontSizePt: 16,
                    pagePaddingPx: 16
                ),
                scrollable: true
            )
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("memory.notes.mathdoc")
            .accessibilityLabel(MathMLRenderer.prettyPlainText(for: markdown))
        } else {
            ScrollView {
                MarkdownOutlineView(markdown: markdown)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
            }
        }
    }
}
