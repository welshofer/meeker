import MeekerCore
import SwiftUI
import UIKit
import WebKit

private struct WhitePaperFigureDataFingerprint: Equatable {
    let count: Int
    let prefix: Data
    let suffix: Data

    init?(_ data: Data?) {
        guard let data, !data.isEmpty else { return nil }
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
        let safeSVG = Self.sanitizeSVGMarkup(svgMarkup)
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

    // MARK: - Local Defense-in-Depth SVG Sanitizer

    private static let dangerousElementPatterns: [NSRegularExpression] = [
        #"<script\b[^>]*>[\s\S]*?</script\s*>"#,
        #"<script\b[^>]*/?>"#,
        #"<foreignObject\b[^>]*>[\s\S]*?</foreignObject\s*>"#,
        #"<foreignObject\b[^>]*/?>"#,
        #"<iframe\b[^>]*>[\s\S]*?</iframe\s*>"#,
        #"<iframe\b[^>]*/?>"#,
        #"<object\b[^>]*>[\s\S]*?</object\s*>"#,
        #"<object\b[^>]*/?>"#,
        #"<embed\b[^>]*>[\s\S]*?</embed\s*>"#,
        #"<embed\b[^>]*/?>"#,
    ].compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }

    private static let eventHandlerRegex = try? NSRegularExpression(
        pattern: #"\s+on[a-z]+\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)"#,
        options: [.caseInsensitive]
    )

    private static let hrefAttrRegex = try? NSRegularExpression(
        pattern: #"\s+(?:xlink:)?href\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s>]+))"#,
        options: [.caseInsensitive]
    )

    private static let srcAttrRegex = try? NSRegularExpression(
        pattern: #"\s+src\s*=\s*(?:"[^"]*"|'[^']*'|[^\s>]+)"#,
        options: [.caseInsensitive]
    )

    private static let cssImportRegex = try? NSRegularExpression(
        pattern: #"@import\b[^;]*;?"#,
        options: [.caseInsensitive]
    )

    private static let externalCSSURLRegex = try? NSRegularExpression(
        pattern: #"url\(\s*['"]?(?!#)[^)]*\)"#,
        options: [.caseInsensitive]
    )

    private static let jsSchemeRegex = try? NSRegularExpression(
        pattern: #"(?:javascript|vbscript)\s*:"#,
        options: [.caseInsensitive]
    )

    private static func sanitizeSVGMarkup(_ raw: String) -> String {
        var result = raw
        for regex in dangerousElementPatterns {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        if let regex = eventHandlerRegex {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        if let regex = srcAttrRegex {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        if let regex = hrefAttrRegex {
            let ns = result as NSString
            let matches = regex.matches(in: result, range: NSRange(location: 0, length: ns.length))
            if !matches.isEmpty {
                var rebuilt = ""
                var cursor = 0
                for match in matches {
                    rebuilt += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
                    var value = ""
                    for idx in 1...3 {
                        let r = match.range(at: idx)
                        if r.location != NSNotFound {
                            value = ns.substring(with: r)
                            break
                        }
                    }
                    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    // Preserve internal SVG fragment references (e.g. gradients/clipPaths) only.
                    if trimmed.hasPrefix("#") && !trimmed.lowercased().contains("javascript:") {
                        rebuilt += ns.substring(with: match.range)
                    }
                    cursor = match.range.location + match.range.length
                }
                rebuilt += ns.substring(from: cursor)
                result = rebuilt
            }
        }
        if let regex = cssImportRegex {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        if let regex = externalCSSURLRegex {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "none")
        }
        if let regex = jsSchemeRegex {
            let range = NSRange(result.startIndex..<result.endIndex, in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "")
        }
        return result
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
        Button {
            onTap?()
        } label: {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    Label(figureTag, systemImage: asset.kind.iconName)
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(MeekerTheme.amber)
                    Spacer()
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
        .buttonStyle(.plain)
        .task(id: WhitePaperFigureDataFingerprint(payload?.data)) {
            guard let data = payload?.data, !data.isEmpty else {
                decodedImage = nil
                decodedSVG = nil
                decodeFailed = false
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
            placeholderBox(label: "Tap to load \(asset.title)")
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
    let asset: WhitePaperAsset
    let payload: WhitePaperAssetPayload?
    var onRegenerate: ((String?) async -> Void)? = nil

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var customDirection = ""
    @State private var showRegenerateBox = false
    @State private var isRegenerating = false
    @State private var shareFileURL: URL?
    @State private var decodedImage: UIImage?
    @State private var decodedSVG: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.white)

                        if payload != nil {
                            if asset.isSVG, let svg = decodedSVG {
                                SVGChartWebView(svgMarkup: svg)
                                    .aspectRatio(920.0 / 500.0, contentMode: .fit)
                                    .scaleEffect(scale)
                            } else if let img = decodedImage {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFit()
                                    .scaleEffect(scale)
                            } else {
                                ProgressView()
                                    .frame(height: 220)
                            }
                        } else {
                            ProgressView()
                                .frame(height: 220)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(Color.primary.opacity(0.1), lineWidth: 1)
                    )
                    .gesture(
                        MagnificationGesture()
                            .onChanged { value in
                                scale = max(1.0, min(3.5, lastScale * value))
                            }
                            .onEnded { _ in
                                lastScale = scale
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.snappy) {
                            scale = scale > 1.1 ? 1.0 : 2.0
                            lastScale = scale
                        }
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
                            }
                            .buttonStyle(.plain)
                        }

                        if onRegenerate != nil && !asset.isSVG {
                            Button {
                                withAnimation(.snappy) { showRegenerateBox.toggle() }
                            } label: {
                                Label(isRegenerating ? "Regenerating..." : "Regenerate Visual", systemImage: "wand.and.stars")
                                    .font(.caption.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 11)
                                    .background(MeekerTheme.amber, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                    .foregroundStyle(MeekerTheme.onAccent)
                            }
                            .buttonStyle(.plain)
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
                            }
                            .buttonStyle(.plain)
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
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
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
                guard let data = payload?.data, !data.isEmpty else {
                    decodedImage = nil
                    decodedSVG = nil
                    return
                }
                if asset.isSVG {
                    decodedImage = nil
                    decodedSVG = String(data: data, encoding: .utf8)
                } else {
                    decodedSVG = nil
                    let image = await DecodedImageCache.shared.image(
                        forKey: "wpfigfull::\(asset.id)::\(data.count)",
                        data: data,
                        maxPixelDimension: 2600
                    )
                    guard !Task.isCancelled else { return }
                    decodedImage = image
                }
            }
        }
    }

    private func writeTempShareAsset(payload: WhitePaperAssetPayload, fileName: String) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meeker-exports", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let rawBase = (fileName as NSString).lastPathComponent
        let cleaned = rawBase
            .replacingOccurrences(of: #"[^A-Za-z0-9._-]"#, with: "_", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let safeName: String
        if cleaned.isEmpty || cleaned == "." || cleaned == ".." {
            let mime = payload.mimeType.lowercased()
            let ext = mime.contains("svg") ? "svg"
                : (mime.contains("jpeg") || mime.contains("jpg")) ? "jpg"
                : "png"
            safeName = "figure.\(ext)"
        } else {
            safeName = cleaned
        }

        let url = dir.appendingPathComponent(safeName, isDirectory: false)
        let dirPath = dir.standardizedFileURL.path
        let dirPrefix = dirPath.hasSuffix("/") ? dirPath : dirPath + "/"
        guard url.standardizedFileURL.path.hasPrefix(dirPrefix) else {
            return nil
        }
        do {
            try payload.data.write(to: url, options: [.atomic])
            return url
        } catch {
            return nil
        }
    }
}
