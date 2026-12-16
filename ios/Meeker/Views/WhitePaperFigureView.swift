import MeekerCore
import SwiftUI
import UIKit
import WebKit

/// Renders crisp vector SVG charts natively inside SwiftUI via a non-scrolling transparent WKWebView.
struct SVGChartWebView: UIViewRepresentable {
    let svgMarkup: String

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.bounces = false
        webView.isUserInteractionEnabled = false
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        let html = """
        <!DOCTYPE html>
        <html>
        <head>
          <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no" />
          <style>
            html, body { margin: 0; padding: 0; background: transparent; width: 100%; height: 100%; overflow: hidden; display: flex; align-items: center; justify-content: center; }
            svg { width: 100%; height: auto; max-height: 100%; display: block; }
          </style>
        </head>
        <body>\(svgMarkup)</body>
        </html>
        """
        webView.loadHTMLString(html, baseURL: nil)
    }
}

/// Editorial figure frame displaying either a Google Nano Banana image (PNG/JPEG) or
/// a deterministic vector SVG data chart, with caption, source line, and tap-to-zoom trigger.
struct WhitePaperFigureView: View {
    let asset: WhitePaperAsset
    let payload: WhitePaperAssetPayload?
    var captionOverride: String? = nil
    var isLoading: Bool = false
    var onTap: (() -> Void)? = nil

    private var figureTag: String {
        if let num = asset.figureNumber {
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
                            .font(.system(size: 10, weight: .semibold))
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
    }

    @ViewBuilder
    private var visualContent: some View {
        if let payload {
            if asset.isSVG, let svg = String(data: payload.data, encoding: .utf8), svg.contains("<svg") {
                SVGChartWebView(svgMarkup: svg)
                    .aspectRatio(920.0 / 520.0, contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .background(Color.white)
            } else if let uiImage = UIImage(data: payload.data) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
            } else {
                placeholderBox(label: "Could not decode visual")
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

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color.white)

                        if let payload {
                            if asset.isSVG, let svg = String(data: payload.data, encoding: .utf8) {
                                SVGChartWebView(svgMarkup: svg)
                                    .aspectRatio(920.0 / 500.0, contentMode: .fit)
                                    .scaleEffect(scale)
                            } else if let img = UIImage(data: payload.data) {
                                Image(uiImage: img)
                                    .resizable()
                                    .scaledToFit()
                                    .scaleEffect(scale)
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
                                    .foregroundStyle(.white)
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
                                    if isRegenerating { ProgressView().tint(.white) }
                                    Text(isRegenerating ? "Generating new artwork..." : "Run Regeneration")
                                        .font(.subheadline.weight(.bold))
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(MeekerTheme.amber, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .foregroundStyle(.white)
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
        }
    }

    private func writeTempShareAsset(payload: WhitePaperAssetPayload, fileName: String) -> URL? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meeker-exports", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(fileName)
        do {
            try payload.data.write(to: url, options: [.atomic])
            return url
        } catch {
            return nil
        }
    }
}
