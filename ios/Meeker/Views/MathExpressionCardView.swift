import MeekerCore
import SwiftUI
import UIKit
import WebKit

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
        config.websiteDataStore = .nonPersistent()

        let initialHeight = max(28, measuredHeight)
        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: initialHeight), configuration: config)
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
        context.coordinator.observe(webView: webView)

        loadIfNeeded(into: webView, coordinator: context.coordinator)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.measuredHeight = $measuredHeight
        loadIfNeeded(into: webView, coordinator: context.coordinator)
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.invalidateObservation()
        uiView.navigationDelegate = nil
    }

    private func loadIfNeeded(into webView: WKWebView, coordinator: Coordinator) {
        let key = "\(latex)\u{1F}\(rawMathML ?? "")\u{1F}\(isDark)\u{1F}\(Int((fontSizePt * 10).rounded()))\u{1F}\(centered)"
        guard coordinator.lastRenderedKey != key else { return }
        coordinator.lastRenderedKey = key
        coordinator.didFinishCurrentLoad = false
        coordinator.heightAdjustmentsForCurrentLoad = 0
        let html = MathMLRenderer.buildDisplayHTML(
            latex: latex,
            rawMathML: rawMathML,
            isDark: isDark,
            fontSizePt: Double(fontSizePt),
            displayMode: true,
            centered: centered
        )
        webView.loadHTMLString(html, baseURL: nil)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var measuredHeight: Binding<CGFloat>
        var lastRenderedKey: String?
        var didFinishCurrentLoad = false
        var heightAdjustmentsForCurrentLoad = 0
        private var contentSizeObservation: NSKeyValueObservation?
        private weak var observedWebView: WKWebView?

        init(measuredHeight: Binding<CGFloat>) {
            self.measuredHeight = measuredHeight
        }

        func observe(webView: WKWebView) {
            observedWebView = webView
            contentSizeObservation = webView.scrollView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.syncHeightIfNeeded()
                }
            }
        }

        func invalidateObservation() {
            contentSizeObservation?.invalidate()
            contentSizeObservation = nil
            observedWebView = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            didFinishCurrentLoad = true
            syncHeightIfNeeded()
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            let isInitialAboutBlank = navigationAction.navigationType == .other
                && (navigationAction.targetFrame?.isMainFrame ?? true)
                && (navigationAction.request.url == nil || navigationAction.request.url?.absoluteString == "about:blank")
            decisionHandler(isInitialAboutBlank ? .allow : .cancel)
        }

        private func syncHeightIfNeeded() {
            guard didFinishCurrentLoad, let webView = observedWebView, heightAdjustmentsForCurrentLoad < 2 else { return }
            let reported = webView.scrollView.contentSize.height
            let currentBoundsHeight = max(measuredHeight.wrappedValue, webView.bounds.height)
            guard reported.isFinite, reported > currentBoundsHeight + 2 else { return }
            let target = min(300, max(28, ceil(reported)))
            guard target > measuredHeight.wrappedValue + 2 else { return }
            heightAdjustmentsForCurrentLoad += 1
            measuredHeight.wrappedValue = target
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
        config.websiteDataStore = .nonPersistent()

        let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 320, height: max(28, measuredHeight)), configuration: config)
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
        context.coordinator.observe(webView: webView)

        loadIfNeeded(into: webView, coordinator: context.coordinator)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        context.coordinator.measuredHeight = $measuredHeight
        loadIfNeeded(into: webView, coordinator: context.coordinator)
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        coordinator.invalidateObservation()
        uiView.navigationDelegate = nil
    }

    private func loadIfNeeded(into webView: WKWebView, coordinator: Coordinator) {
        let widthBucket = Int((webView.bounds.width / 8).rounded())
        let key = "\(text)\u{1F}\(isDark)\u{1F}\(Int((fontSizePt * 10).rounded()))\u{1F}\(widthBucket)"
        guard coordinator.lastRenderedKey != key else { return }
        coordinator.lastRenderedKey = key
        coordinator.didFinishCurrentLoad = false
        coordinator.heightAdjustmentsForCurrentLoad = 0
        let html = MathMLRenderer.buildMixedProseHTML(text, isDark: isDark, fontSizePt: Double(fontSizePt))
        webView.loadHTMLString(html, baseURL: nil)
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var measuredHeight: Binding<CGFloat>
        var lastRenderedKey: String?
        var didFinishCurrentLoad = false
        var heightAdjustmentsForCurrentLoad = 0
        private var contentSizeObservation: NSKeyValueObservation?
        private weak var observedWebView: WKWebView?

        init(measuredHeight: Binding<CGFloat>) {
            self.measuredHeight = measuredHeight
        }

        func observe(webView: WKWebView) {
            observedWebView = webView
            contentSizeObservation = webView.scrollView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.syncHeightIfNeeded()
                }
            }
        }

        func invalidateObservation() {
            contentSizeObservation?.invalidate()
            contentSizeObservation = nil
            observedWebView = nil
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            didFinishCurrentLoad = true
            syncHeightIfNeeded()
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            let isInitialAboutBlank = navigationAction.navigationType == .other
                && (navigationAction.targetFrame?.isMainFrame ?? true)
                && (navigationAction.request.url == nil || navigationAction.request.url?.absoluteString == "about:blank")
            decisionHandler(isInitialAboutBlank ? .allow : .cancel)
        }

        private func syncHeightIfNeeded() {
            guard didFinishCurrentLoad, let webView = observedWebView, heightAdjustmentsForCurrentLoad < 2 else { return }
            let reported = webView.scrollView.contentSize.height
            let currentBoundsHeight = max(measuredHeight.wrappedValue, webView.bounds.height)
            guard reported.isFinite, reported > currentBoundsHeight + 2 else { return }
            let target = min(640, max(28, ceil(reported)))
            guard target > measuredHeight.wrappedValue + 2 else { return }
            heightAdjustmentsForCurrentLoad += 1
            measuredHeight.wrappedValue = target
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
    @State private var showSteps = true
    @State private var copiedLatex = false

    init(expression: LiveMathExpression) {
        self.expression = expression
        let initialResult = MathMLRenderer.estimatedHeight(for: expression.resultLatex, fontSizePt: 20)
        let initialProblem = MathMLRenderer.estimatedHeight(for: expression.problemLatex ?? "", fontSizePt: 16)
        _resultHeight = State(initialValue: CGFloat(initialResult))
        _problemHeight = State(initialValue: CGFloat(initialProblem))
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
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(expression.steps.enumerated()), id: \.element.id) { index, step in
                            MathStepRowView(
                                stepNumber: index + 1,
                                step: step,
                                isDark: colorScheme == .dark
                            )
                        }
                    }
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

private struct MathStepRowView: View {
    let stepNumber: Int
    let step: LiveMathStep
    let isDark: Bool

    @State private var stepHeight: CGFloat

    init(stepNumber: Int, step: LiveMathStep, isDark: Bool) {
        self.stepNumber = stepNumber
        self.step = step
        self.isDark = isDark
        _stepHeight = State(initialValue: CGFloat(MathMLRenderer.estimatedHeight(for: step.latex, fontSizePt: 16)))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            if !step.explanation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    Text("\(stepNumber).")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(MeekerTheme.amber)
                    Text(step.explanation)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !step.latex.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !(step.mathML?.isEmpty ?? true) {
                MathMLWebView(
                    latex: step.latex,
                    rawMathML: step.mathML,
                    isDark: isDark,
                    fontSizePt: 16,
                    centered: false,
                    measuredHeight: $stepHeight
                )
                .frame(height: stepHeight)
                .padding(.leading, 14)
            }
        }
    }
}

/// Interactive image card rendered inline in Live Companion when Meeker plots a mathematical graph,
/// transforms a live camera scene (e.g. manga, cartoon, black & white), or generates a voice-prompted visual.
struct LiveImageCardView: View {
    let generatedImage: LiveGeneratedImage

    @State private var decodedImage: UIImage?
    @State private var showingFullScreen = false
    @State private var savedToPhotos = false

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
        .onAppear {
            if decodedImage == nil, let data = generatedImage.decodedImageData {
                decodedImage = UIImage(data: data)
            }
        }
        .sheet(isPresented: $showingFullScreen) {
            if let uiImage = decodedImage {
                NavigationStack {
                    ZStack {
                        Color.black.ignoresSafeArea()
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFit()
                            .padding()
                    }
                    .navigationTitle(generatedImage.title)
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarLeading) {
                            Button("Done") { showingFullScreen = false }
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            ShareLink(
                                item: Image(uiImage: uiImage),
                                preview: SharePreview(generatedImage.title, image: Image(uiImage: uiImage))
                            )
                        }
                    }
                }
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
