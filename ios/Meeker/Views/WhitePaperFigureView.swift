import MeekerCore
import SwiftUI
import UIKit
import WebKit

private struct WhitePaperFigureDataFingerprint: Equatable {
    let count: Int
    let prefix: Data
    let suffix: Data

    init?(_ data: Data?) {
        guard let data else { return nil }
        self.count = data.count
        self.prefix = data.prefix(64)
        self.suffix = data.suffix(64)
    }
}

/// Shared ephemeral WebKit store & fixed origin so all offline SVG charts reuse ONE warm
/// WebContent XPC process instead of spawning a dedicated ~25-40 MB process per chart.
@MainActor
private enum SVGWebKitPool {
    static let nonPersistentStore: WKWebsiteDataStore = .nonPersistent()
    static let localBaseURL = URL(string: "https://svg.meeker.invalid/")!
}

/// Renders crisp vector SVG charts natively inside SwiftUI via a non-scrolling transparent WKWebView.
struct SVGChartWebView: UIViewRepresentable {
    let svgMarkup: String

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastLoadedMarkup: String?
        var lastHTML: String?

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction
        ) async -> WKNavigationActionPolicy {
            guard navigationAction.navigationType == .other,
                  navigationAction.targetFrame?.isMainFrame == true,
                  let url = navigationAction.request.url else {
                return .cancel
            }
            let allowed = url.absoluteString.lowercased() == "about:blank" || url == SVGWebKitPool.localBaseURL
            return allowed ? .allow : .cancel
        }

        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            if let html = lastHTML {
                webView.loadHTMLString(html, baseURL: SVGWebKitPool.localBaseURL)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = SVGWebKitPool.nonPersistentStore
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.isUserInteractionEnabled = false
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        guard context.coordinator.lastLoadedMarkup != svgMarkup else { return }
        context.coordinator.lastLoadedMarkup = svgMarkup
        let safeSVG = ResearchMarkdownHTMLConverter.sanitizeSVG(svgMarkup)
        let html = """
        <!DOCTYPE html>
        <html>
        <head>
          <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline';" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no" />
          <style>
            html, body { margin: 0; padding: 0; background: transparent; width: 100%; height: 100%; overflow: hidden; display: flex; align-items: center; justify-content: center; }
            svg { width: 100%; height: auto; max-height: 100%; display: block; }
          </style>
        </head>
        <body>\(safeSVG)</body>
        </html>
        """
        context.coordinator.lastHTML = html
        webView.loadHTMLString(html, baseURL: SVGWebKitPool.localBaseURL)
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: Coordinator) {
        uiView.navigationDelegate = nil
        uiView.stopLoading()
    }
}

/// Editorial figure frame displaying either a Google Nano Banana image (PNG/JPEG) or
/// a deterministic vector SVG data chart, with caption, source line, and tap-to-zoom trigger.
struct WhitePaperFigureView: View {
    let asset: WhitePaperAsset
    let payload: WhitePaperAssetPayload?
    var captionOverride: String? = nil
    var omitFigureNumber: Bool = false
    var isLoading: Bool = false
    var onTap: (() -> Void)? = nil

    @State private var decodedImage: UIImage?
    @State private var decodedSVG: String?
    @State private var decodeFailed = false

    private var figureTag: String {
        if !omitFigureNumber, let num = asset.figureNumber {
            return "FIGURE \(num) · \(asset.kind.displayName.uppercased())"
        }
        return asset.kind.displayName.uppercased()
    }

    private var modelBadge: String? {
        guard let m = asset.model, !m.isEmpty else { return nil }
        if m.contains("nano-banana-3") { return "Nano Banana 3" }
        if m.contains("nano-banana-2.1") { return "Nano Banana 2.1" }
        if m.contains("3-pro-image") { return "Nano Banana Pro" }
        if m.contains("3.1-flash-image") { return "Gemini Image" }
        if m.contains("svg") { return "Exact Vector SVG" }
        return m
    }

    var body: some View {
        Group {
            if let onTap {
                Button(action: onTap) {
                    cardContent
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityHint("Double-tap to inspect full screen")
            } else {
                cardContent
                    .accessibilityElement(children: .combine)
            }
        }
        .task(id: WhitePaperFigureDataFingerprint(payload?.data)) {
            guard let data = payload?.data else {
                decodedImage = nil
                decodedSVG = nil
                decodeFailed = false
                return
            }
            guard !data.isEmpty else {
                decodedImage = nil
                decodedSVG = nil
                decodeFailed = true
                return
            }
            decodeFailed = false
            if asset.isSVG {
                decodedImage = nil
                let svg = String(data: data, encoding: .utf8)
                if let svg, svg.contains("<svg") {
                    decodedSVG = svg
                } else {
                    decodedSVG = nil
                    decodeFailed = true
                }
            } else {
                decodedSVG = nil
                let image = await DecodedImageCache.shared.image(
                    forKey: "wpfig::\(asset.id)::\(data.count)",
                    data: data,
                    maxPixelDimension: 1800
                )
                guard !Task.isCancelled else { return }
                decodedImage = image
                decodeFailed = (image == nil)
            }
        }
    }

    private var cardContent: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Label(figureTag, systemImage: asset.kind.iconName)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(MeekerTheme.amber)
                Spacer()
                if let qa = asset.qa {
                    VisualQaPillBadge(qa: qa, compact: true)
                }
                if let badge = modelBadge {
                    Text(badge)
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                        .foregroundStyle(.secondary)
                }
                if onTap != nil {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
            }

            visualContent
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                )

            VStack(alignment: .leading, spacing: 3) {
                let cleanCaption = ResearchMarkdownHTMLConverter.sanitizeFigureCaption(
                    captionOverride ?? asset.caption,
                    sourceNote: asset.sourceNote
                )
                Text(cleanCaption.isEmpty ? asset.title : cleanCaption)
                    .font(.caption)
                    .foregroundStyle(.primary.opacity(0.85))
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)

                if let src = asset.sourceNote, !src.isEmpty {
                    Text(src)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    @ViewBuilder
    private var visualContent: some View {
        if payload != nil {
            if asset.isSVG, let svg = decodedSVG {
                SVGChartWebView(svgMarkup: svg)
                    .aspectRatio(920.0 / 520.0, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .background(Color.white)
            } else if let uiImage = decodedImage {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
            } else if decodeFailed {
                placeholderBox(label: "Could not decode visual")
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, minHeight: 160)
                    .background(Color.primary.opacity(0.04))
            }
        } else if isLoading {
            HStack(spacing: 8) {
                ProgressView()
                Text("Loading \(asset.kind.displayName.lowercased())...")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, minHeight: 160)
            .background(Color.primary.opacity(0.04))
        } else {
            placeholderBox(label: onTap != nil ? "Tap to load \(asset.title)" : "Visual unavailable for \(asset.title)")
        }
    }

    private func placeholderBox(label: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: asset.kind.iconName)
                .font(.title2)
                .foregroundStyle(.secondary)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, minHeight: 150)
        .background(Color.primary.opacity(0.04))
    }
}

/// Full-screen interactive figure lightbox with pinch-to-zoom, share, and 1-tap Nano Banana regeneration.
struct WhitePaperFigureLightboxSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let asset: WhitePaperAsset
    let payload: WhitePaperAssetPayload?
    var isLoading: Bool = false
    var onRegenerate: ((String?) async -> Void)? = nil

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var viewportSize: CGSize = .zero
    @State private var customDirection = ""
    @State private var showRegenerateBox = false
    @State private var isRegenerating = false
    @State private var shareFileURL: URL?
    @State private var decodedImage: UIImage?
    @State private var decodedSVG: String?
    @State private var decodeFailed = false

    private var hasRenderedVisual: Bool {
        !decodeFailed && ((asset.isSVG && decodedSVG != nil) || (!asset.isSVG && decodedImage != nil))
    }

    private var showsUnavailableState: Bool {
        decodeFailed || (payload == nil && !isLoading && !isRegenerating)
    }

    private var visualAspectRatio: Double? {
        if asset.isSVG { return 920.0 / 500.0 }
        guard let img = decodedImage, img.size.width > 0, img.size.height > 0 else { return nil }
        return Double(img.size.width / img.size.height)
    }

    private func boundedOffset(_ proposed: CGSize, for targetScale: CGFloat) -> CGSize {
        let clamped = FigureZoomPolicy.clampedOffset(
            width: Double(proposed.width),
            height: Double(proposed.height),
            scale: Double(targetScale),
            containerWidth: Double(viewportSize.width),
            containerHeight: Double(viewportSize.height),
            aspectRatio: visualAspectRatio
        )
        return CGSize(width: clamped.width, height: clamped.height)
    }

    private func applyScale(_ target: Double) {
        guard hasRenderedVisual else { return }
        let clamped = CGFloat(FigureZoomPolicy.clampedScale(target))
        let nextOffset = FigureZoomPolicy.canReset(scale: Double(clamped))
            ? boundedOffset(offset, for: clamped)
            : .zero
        withAnimation(reduceMotion ? nil : .snappy) {
            scale = clamped
            lastScale = clamped
            offset = nextOffset
            lastOffset = nextOffset
        }
    }

    @ViewBuilder
    private var figureCanvas: some View {
        let baseCanvas = ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.white)

            if payload != nil {
                if asset.isSVG, let svg = decodedSVG {
                    SVGChartWebView(svgMarkup: svg)
                        .aspectRatio(920.0 / 500.0, contentMode: .fit)
                        .scaleEffect(scale)
                        .offset(offset)
                } else if let img = decodedImage {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFit()
                        .scaleEffect(scale)
                        .offset(offset)
                } else if decodeFailed {
                    unavailableVisualView(
                        title: "Could not display visual",
                        message: "Try regenerating this artwork or sharing the raw asset."
                    )
                } else {
                    ProgressView()
                        .frame(height: 220)
                }
            } else if isLoading || isRegenerating {
                ProgressView()
                    .frame(height: 220)
            } else {
                unavailableVisualView(
                    title: "Visual not loaded",
                    message: "This figure is currently unavailable. Try regenerating or returning to the report."
                )
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.1), lineWidth: 1)
        )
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

        let magnification = MagnificationGesture()
            .onChanged { value in
                guard hasRenderedVisual else { return }
                let nextScale = CGFloat(FigureZoomPolicy.clampedScale(Double(lastScale * value)))
                scale = nextScale
                offset = boundedOffset(offset, for: nextScale)
            }
            .onEnded { _ in
                guard hasRenderedVisual else { return }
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

        // Gate pan gesture in place via `isEnabled` (single structural view identity) so crossing
        // 1.05x never tears down SVGChartWebView or cancels an active MagnificationGesture, while
        // keeping vertical ScrollView scrolling unimpeded at 1.0x.
        let canPan = hasRenderedVisual && FigureZoomPolicy.canReset(scale: Double(scale))
        baseCanvas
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
            .simultaneousGesture(magnification, isEnabled: hasRenderedVisual)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    figureCanvas
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isImage)
                    .accessibilityLabel(
                        showsUnavailableState
                            ? "\(asset.title). \(decodeFailed ? "Could not display visual." : "Visual not loaded.")"
                            : asset.title
                    )
                    .accessibilityValue(
                        hasRenderedVisual ? FigureZoomPolicy.accessibilityZoomLabel(for: Double(scale)) : ""
                    )
                    .accessibilityAction(named: "Zoom In") {
                        applyScale(FigureZoomPolicy.steppedScale(from: Double(scale), delta: FigureZoomPolicy.stepDelta))
                    }
                    .accessibilityAction(named: "Zoom Out") {
                        applyScale(FigureZoomPolicy.steppedScale(from: Double(scale), delta: -FigureZoomPolicy.stepDelta))
                    }
                    .accessibilityAction(named: "Reset Zoom") {
                        applyScale(FigureZoomPolicy.minScale)
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text(asset.title)
                            .font(.headline)
                        Text(asset.caption)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        if let src = asset.sourceNote, !src.isEmpty {
                            Text(src)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if let qa = asset.qa {
                        VisualQaRubricCard(title: "PaperViz Critic QA", qa: qa, compact: true)
                    }

                    HStack(spacing: 10) {
                        if let payload {
                            Button {
                                if let url = writeTempShareAsset(payload: payload, fileName: asset.fileName) {
                                    shareFileURL = url
                                }
                            } label: {
                                Label("Share Asset", systemImage: "square.and.arrow.up")
                                    .font(.caption.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .higTouchTarget(minWidth: nil)
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.highlight)
                        }

                        if onRegenerate != nil && !asset.isSVG {
                            let highlightPolish = asset.qa?.needsPolish == true
                            Button {
                                withAnimation(reduceMotion ? nil : .snappy) { showRegenerateBox.toggle() }
                            } label: {
                                Label(
                                    isRegenerating
                                        ? "Polishing with PaperViz..."
                                        : (highlightPolish ? "Re-polish Visual (PaperViz)" : "Polish / Redraw Visual"),
                                    systemImage: "wand.and.stars"
                                )
                                    .font(.caption.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(highlightPolish ? Color.orange : MeekerTheme.amber, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .foregroundStyle(highlightPolish ? .white : MeekerTheme.onAccent)
                                    .higTouchTarget(minWidth: nil)
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.highlight)
                            .disabled(isRegenerating)
                        }
                    }

                    if showRegenerateBox, let onRegenerate {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Optional art direction for Nano Banana:")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            TextField("e.g. cleaner labels, isometric blueprint, warmer lighting...", text: $customDirection, axis: .vertical)
                                .lineLimit(2...4)
                                .meekerPaste()
                                .padding(10)
                                .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 10))
                            Button {
                                isRegenerating = true
                                Task {
                                    await onRegenerate(customDirection.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : customDirection)
                                    isRegenerating = false
                                    showRegenerateBox = false
                                    customDirection = ""
                                }
                            } label: {
                                HStack {
                                    if isRegenerating { ProgressView().tint(MeekerTheme.onAccent) }
                                    Text(isRegenerating ? "Generating new artwork..." : "Run Regeneration")
                                        .font(.subheadline.weight(.bold))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(MeekerTheme.amber, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .foregroundStyle(MeekerTheme.onAccent)
                                .higTouchTarget(minWidth: nil)
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.highlight)
                            .disabled(isRegenerating)
                        }
                        .padding(14)
                        .background(MeekerTheme.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                }
                .padding(16)
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle(asset.figureNumber.map { "Figure \($0)" } ?? asset.kind.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if hasRenderedVisual && FigureZoomPolicy.canReset(scale: Double(scale)) {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Reset Zoom") {
                            applyScale(FigureZoomPolicy.minScale)
                        }
                        .keyboardShortcut("0", modifiers: .command)
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
            .sheet(isPresented: Binding(
                get: { shareFileURL != nil },
                set: { if !$0 { shareFileURL = nil } }
            )) {
                if let url = shareFileURL {
                    PDFActivityShareSheet(url: url)
                }
            }
            .task(id: WhitePaperFigureDataFingerprint(payload?.data)) {
                scale = CGFloat(FigureZoomPolicy.minScale)
                lastScale = CGFloat(FigureZoomPolicy.minScale)
                offset = .zero
                lastOffset = .zero
                guard let data = payload?.data else {
                    decodedImage = nil
                    decodedSVG = nil
                    decodeFailed = false
                    return
                }
                guard !data.isEmpty else {
                    decodedImage = nil
                    decodedSVG = nil
                    decodeFailed = true
                    return
                }
                decodeFailed = false
                if asset.isSVG {
                    decodedImage = nil
                    if let svg = String(data: data, encoding: .utf8), svg.contains("<svg") {
                        decodedSVG = svg
                    } else {
                        decodedSVG = nil
                        decodeFailed = true
                    }
                } else {
                    decodedSVG = nil
                    let image = await DecodedImageCache.shared.image(
                        forKey: "wpfigfull::\(asset.id)::\(data.count)",
                        data: data,
                        maxPixelDimension: 2600
                    )
                    guard !Task.isCancelled else { return }
                    decodedImage = image
                    decodeFailed = (image == nil)
                }
            }
        }
    }

    private func unavailableVisualView(title: String, message: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle")
                .font(.title2)
                .foregroundStyle(MeekerTheme.coral)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
            Text(message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(20)
        .frame(maxWidth: .infinity, minHeight: 220)
    }

    private func writeTempShareAsset(payload: WhitePaperAssetPayload, fileName: String) -> URL? {
        let mime = payload.mimeType.lowercased()
        let fallbackExt = mime.contains("svg") ? "svg"
            : (mime.contains("jpeg") || mime.contains("jpg")) ? "jpg"
            : "png"

        let rawBase = (fileName as NSString).lastPathComponent
        let cleaned = rawBase
            .replacingOccurrences(of: #"[^A-Za-z0-9._-]"#, with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let safeName: String
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            safeName = "figure.\(fallbackExt)"
        } else {
            let ext = (cleaned as NSString).pathExtension
            if ext.isEmpty || ext.utf8.count >= 32 {
                safeName = "\(cleaned).\(fallbackExt)"
            } else {
                safeName = cleaned
            }
        }
        return try? TemporaryExport.write(payload.data, filename: safeName)
    }
}
