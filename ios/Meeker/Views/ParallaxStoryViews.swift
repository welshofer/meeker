#if canImport(CoreMotion) && !targetEnvironment(macCatalyst)
import CoreMotion
#endif
import MeekerCore
import SwiftUI
import UIKit
import WebKit

// MARK: - Compact Theme Swatches

private struct ParallaxThemePaletteDot: View {
    let theme: VisualThemePreset
    var size: CGFloat = 11

    var body: some View {
        ZStack {
            Circle()
                .fill(Color(meekerHex: theme.canvasBgHex))
            Circle()
                .fill(Color(meekerHex: theme.accentHex))
                .padding(size * 0.22)
        }
        .frame(width: size, height: size)
        .overlay(
            Circle()
                .stroke(
                    theme.isDark ? Color.white.opacity(0.35) : Color.black.opacity(0.22),
                    lineWidth: 0.9
                )
        )
    }
}

private struct ParallaxThemeTriSwatch: View {
    let theme: VisualThemePreset
    var dotSize: CGFloat = 8

    var body: some View {
        HStack(spacing: -dotSize * 0.28) {
            Circle()
                .fill(Color(meekerHex: theme.canvasBgHex))
                .frame(width: dotSize, height: dotSize)
                .overlay(Circle().stroke(Color.primary.opacity(0.22), lineWidth: 0.6))
            Circle()
                .fill(Color(meekerHex: theme.accentHex))
                .frame(width: dotSize, height: dotSize)
                .overlay(Circle().stroke(Color.white.opacity(0.65), lineWidth: 0.6))
            Circle()
                .fill(Color(meekerHex: theme.secondaryHex))
                .frame(width: dotSize, height: dotSize)
                .overlay(Circle().stroke(Color.white.opacity(0.65), lineWidth: 0.6))
        }
    }
}

// MARK: - Lightweight Flat Snapshot (Zero Release Stack Bloat)

private struct ParallaxStoryCardSnapshot: Sendable {
    let reportId: String
    let reportTitle: String
    let reportStyle: ReportStyle
    let isRunning: Bool
    let isFailed: Bool
    let hasStory: Bool
    let statusRaw: String?
    let progress: Int
    let stageText: String
    let errorText: String?
    let runningTheme: VisualThemePreset
    let selectedThemeId: String
    let selectedTheme: VisualThemePreset
    let variants: [ParallaxStoryVariant]
    let defaultActiveVariantId: String?
    let fallbackThumbnailAssetId: String?
    let fallbackSceneCount: Int
    let fallbackLayerCount: Int

    @inline(never)
    static func from(report: WhitePaperReport, selectedThemeId: String) -> ParallaxStoryCardSnapshot {
        let variants = report.parallaxStoryVariants ?? []
        let statusRaw = report.parallaxStoryStatus
        let isRunning = report.isParallaxStoryRunning
        let isFailed = statusRaw == WhitePaperParallaxStoryStatus.failed.rawValue
        let hasStory = report.hasParallaxStory
        let resolvedSelected = VisualThemePreset.resolve(selectedThemeId, fallbackStyle: report.style)
        let runningTheme = VisualThemePreset.resolve(
            report.parallaxStoryThemeId ?? selectedThemeId,
            fallbackStyle: report.style
        )
        let clampedProgress = max(4, min(99, report.parallaxStoryProgress ?? 12))
        let stageText = Self.resolveStageText(
            rawStage: report.parallaxStoryStage,
            statusRaw: statusRaw
        )
        let errorText: String? = {
            let trimmed = report.parallaxStoryError?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let trimmed, !trimmed.isEmpty {
                return trimmed
            }
            return isFailed ? "Could not finish rendering 2.5D Parallax Story." : nil
        }()

        return ParallaxStoryCardSnapshot(
            reportId: report.id,
            reportTitle: report.parallaxStoryTitle ?? report.title,
            reportStyle: report.style,
            isRunning: isRunning,
            isFailed: isFailed,
            hasStory: hasStory,
            statusRaw: statusRaw,
            progress: clampedProgress,
            stageText: stageText,
            errorText: errorText,
            runningTheme: runningTheme,
            selectedThemeId: resolvedSelected.id,
            selectedTheme: resolvedSelected,
            variants: variants,
            defaultActiveVariantId: report.activeParallaxStoryVariant?.id,
            fallbackThumbnailAssetId: report.parallaxStoryThumbnailAssetId,
            fallbackSceneCount: max(1, report.parallaxStorySceneCount ?? 4),
            fallbackLayerCount: max(3, report.parallaxStoryLayerCount ?? 12)
        )
    }

    private static func resolveStageText(rawStage: String?, statusRaw: String?) -> String {
        if let trimmed = rawStage?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty {
            return trimmed
        }
        switch statusRaw {
        case WhitePaperParallaxStoryStatus.planning.rawValue:
            return "Storyboarding 3-plane depth chapters..."
        case WhitePaperParallaxStoryStatus.rendering.rawValue:
            return "Rendering Vertex 4K RGBA depth planes..."
        default:
            return "Queueing 2.5D Parallax Story..."
        }
    }

    static func theme(for variant: ParallaxStoryVariant, fallbackStyle: ReportStyle) -> VisualThemePreset {
        let style = ReportStyle(rawValue: variant.style) ?? fallbackStyle
        return VisualThemePreset.resolve(variant.visualThemeId, fallbackStyle: style)
    }

    static func thumbnailAssetId(
        for variant: ParallaxStoryVariant,
        fallback: String? = nil
    ) -> String? {
        if let thumb = variant.thumbnailAssetId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !thumb.isEmpty {
            return thumb
        }
        if let firstScene = variant.scenes.first?.sceneAssetId.trimmingCharacters(in: .whitespacesAndNewlines),
           !firstScene.isEmpty {
            return firstScene
        }
        if let fallback = fallback?.trimmingCharacters(in: .whitespacesAndNewlines),
           !fallback.isEmpty {
            return fallback
        }
        return nil
    }

    static func scenePlaneBadge(sceneCount: Int, layerCount: Int) -> String {
        let scenes = max(1, sceneCount)
        let planes = max(scenes, layerCount)
        let sceneWord = scenes == 1 ? "Scene" : "Scenes"
        let planeWord = planes == 1 ? "Plane" : "Planes"
        return "\(scenes) \(sceneWord) · \(planes) \(planeWord)"
    }
}

// MARK: - 1. Parallax Story Studio Card

struct ParallaxStoryStudioCard: View {
    nonisolated static let parallaxAccent = Color(red: 0.44, green: 0.30, blue: 0.86)

    let report: WhitePaperReport
    let selectedThemeId: String
    let onOpenThemePicker: () -> Void
    let onGenerate: (_ themeId: String, _ forceRegenerate: Bool) -> Void
    let onOpenStory: (_ variant: ParallaxStoryVariant) -> Void
    let onShareStory: () -> Void
    let loadThumbnail: (_ assetId: String) async -> UIImage?

    @State private var selectedVariantId: String?
    @State private var previousVariantIds: [String] = []

    init(
        report: WhitePaperReport,
        selectedThemeId: String,
        onOpenThemePicker: @escaping () -> Void,
        onGenerate: @escaping (_ themeId: String, _ forceRegenerate: Bool) -> Void,
        onOpenStory: @escaping (_ variant: ParallaxStoryVariant) -> Void,
        onShareStory: @escaping () -> Void,
        loadThumbnail: @escaping (_ assetId: String) async -> UIImage? = { _ in nil }
    ) {
        self.report = report
        self.selectedThemeId = selectedThemeId
        self.onOpenThemePicker = onOpenThemePicker
        self.onGenerate = onGenerate
        self.onOpenStory = onOpenStory
        self.onShareStory = onShareStory
        self.loadThumbnail = loadThumbnail
    }

    private var accent: Color { Self.parallaxAccent }

    private var currentVariantIds: [String] {
        (report.parallaxStoryVariants ?? []).map(\.id)
    }

    private func resolveActiveVariant(in snapshot: ParallaxStoryCardSnapshot) -> ParallaxStoryVariant? {
        if let selectedVariantId,
           let matched = snapshot.variants.first(where: { $0.id == selectedVariantId }) {
            return matched
        }
        if let defaultId = snapshot.defaultActiveVariantId,
           let matched = snapshot.variants.first(where: { $0.id == defaultId }) {
            return matched
        }
        return snapshot.variants.last ?? snapshot.variants.first
    }

    var body: some View {
        let snapshot = ParallaxStoryCardSnapshot.from(report: report, selectedThemeId: selectedThemeId)
        let activeVariant = resolveActiveVariant(in: snapshot)

        VStack(alignment: .leading, spacing: 11) {
            ParallaxStoryHeaderView(
                variantCount: snapshot.variants.count,
                isRunning: snapshot.isRunning,
                progress: snapshot.progress,
                accent: accent
            )

            if snapshot.isRunning {
                ParallaxStoryProgressBanner(
                    statusRaw: snapshot.statusRaw,
                    progress: snapshot.progress,
                    stageText: snapshot.stageText,
                    theme: snapshot.runningTheme,
                    accent: accent
                )
            }

            if snapshot.isFailed && !snapshot.isRunning, let err = snapshot.errorText {
                ParallaxStoryErrorBanner(
                    message: err,
                    accent: accent,
                    onRetry: {
                        MeekerHaptics.lightTap()
                        onGenerate(snapshot.selectedThemeId, true)
                    }
                )
            }

            if snapshot.hasStory, let active = activeVariant {
                ParallaxStoryFeaturedPreviewCard(
                    variant: active,
                    reportStyle: snapshot.reportStyle,
                    fallbackThumbAssetId: snapshot.fallbackThumbnailAssetId,
                    accent: accent,
                    loadThumbnail: loadThumbnail,
                    onOpen: {
                        MeekerHaptics.lightTap()
                        onOpenStory(active)
                    },
                    onShare: {
                        MeekerHaptics.lightTap()
                        onShareStory()
                    }
                )

                if snapshot.variants.count > 1 {
                    ParallaxStoryVariantGalleryStrip(
                        variants: snapshot.variants,
                        activeVariantId: active.id,
                        reportStyle: snapshot.reportStyle,
                        accent: accent,
                        loadThumbnail: loadThumbnail,
                        onSelectAndOpen: { chosen in
                            MeekerHaptics.lightTap()
                            selectedVariantId = chosen.id
                            onOpenStory(chosen)
                        }
                    )
                }

                ParallaxStoryReadyFooterBar(
                    selectedTheme: snapshot.selectedTheme,
                    hasMatchingThemeVariant: snapshot.variants.contains { $0.visualThemeId == snapshot.selectedTheme.id },
                    isDisabled: snapshot.isRunning,
                    accent: accent,
                    onOpenThemePicker: onOpenThemePicker,
                    onRender: {
                        MeekerHaptics.lightTap()
                        onGenerate(snapshot.selectedThemeId, true)
                    }
                )
            } else if snapshot.hasStory {
                ParallaxStorySyncingFallbackRow(
                    sceneCount: snapshot.fallbackSceneCount,
                    layerCount: snapshot.fallbackLayerCount,
                    accent: accent,
                    onShare: {
                        MeekerHaptics.lightTap()
                        onShareStory()
                    }
                )
            } else if !snapshot.isRunning {
                ParallaxStoryCreatePanel(
                    selectedTheme: snapshot.selectedTheme,
                    accent: accent,
                    onOpenThemePicker: onOpenThemePicker,
                    onCreate: {
                        MeekerHaptics.lightTap()
                        onGenerate(snapshot.selectedThemeId, false)
                    }
                )
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(
                    accent.opacity(snapshot.hasStory || snapshot.isRunning ? 0.36 : 0.20),
                    lineWidth: 1
                )
        )
        .onAppear {
            previousVariantIds = currentVariantIds
            if selectedVariantId == nil {
                selectedVariantId = snapshot.defaultActiveVariantId ?? snapshot.variants.last?.id
            }
        }
        .onChange(of: currentVariantIds) { _, newIds in
            if let newest = newIds.last,
               newIds.count > previousVariantIds.count,
               !previousVariantIds.contains(newest) {
                selectedVariantId = newest
            } else if let selected = selectedVariantId, !newIds.contains(selected) {
                selectedVariantId = newIds.last
            }
            previousVariantIds = newIds
        }
    }
}

// MARK: - Studio Card Subviews

private struct ParallaxStoryHeaderView: View {
    let variantCount: Int
    let isRunning: Bool
    let progress: Int
    let accent: Color

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "square.3.layers.3d.top.filled")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(accent)
                .frame(width: 28, height: 28)
                .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 5) {
                    Text("2.5D Parallax Story")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.86)

                    if isRunning {
                        HStack(spacing: 4) {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(accent)
                            Text("\(progress)%")
                                .font(.caption2.weight(.bold).monospacedDigit())
                        }
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.16), in: Capsule())
                        .foregroundStyle(accent)
                    } else {
                        Text("Vertex 4K RGBA")
                            .font(.caption2.weight(.bold))
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(accent.opacity(0.15), in: Capsule())
                            .foregroundStyle(accent)

                        if variantCount > 1 {
                            Text("\(variantCount)")
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .padding(.horizontal, 5.5)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.07), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Text("Scroll & tilt-driven 3-plane depth chapters")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 2)
        }
    }
}

private struct ParallaxStoryProgressBanner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let statusRaw: String?
    let progress: Int
    let stageText: String
    let theme: VisualThemePreset
    let accent: Color

    private static let stages: [(String, String)] = [
        ("Queue", WhitePaperParallaxStoryStatus.queued.rawValue),
        ("Storyboard", WhitePaperParallaxStoryStatus.planning.rawValue),
        ("4K Planes", WhitePaperParallaxStoryStatus.rendering.rawValue),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                PillBadge(
                    "Vertex 4K RGBA",
                    systemImage: "square.3.layers.3d.top.filled",
                    color: accent
                )
                PillBadge(
                    theme.shortName,
                    systemImage: "paintpalette.fill",
                    color: Color(meekerHex: theme.accentHex)
                )
                Spacer(minLength: 4)
                Text("\(progress)%")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(accent)
            }

            ProgressView(value: Double(progress), total: 100)
                .tint(accent)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: progress)

            Text(stageText)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(Self.stages, id: \.0) { label, key in
                        let isActive = statusRaw == key
                        Text(label)
                            .font(.caption2.weight(isActive ? .bold : .medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(isActive ? accent : Color.primary.opacity(0.06), in: Capsule())
                            .foregroundStyle(isActive ? .white : .secondary)
                    }
                }
            }

            Text("Running in the cloud — safe to leave.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(10)
        .background(accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(accent.opacity(0.22), lineWidth: 1)
        )
    }
}

private struct ParallaxStoryErrorBanner: View {
    let message: String
    let accent: Color
    let onRetry: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(MeekerTheme.coral)

            Text(message)
                .font(.caption2.weight(.medium))
                .foregroundStyle(MeekerTheme.coral)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            Button(action: onRetry) {
                Label("Retry", systemImage: "arrow.clockwise")
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(accent, in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Retry 2.5D Parallax Story generation")
        }
        .padding(9)
        .background(MeekerTheme.coral.opacity(0.09), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(MeekerTheme.coral.opacity(0.28), lineWidth: 1)
        )
    }
}

private struct ParallaxStoryFeaturedPreviewCard: View {
    let variant: ParallaxStoryVariant
    let reportStyle: ReportStyle
    let fallbackThumbAssetId: String?
    let accent: Color
    let loadThumbnail: (_ assetId: String) async -> UIImage?
    let onOpen: () -> Void
    let onShare: () -> Void

    @State private var thumbnailImage: UIImage?
    @State private var isLoadingThumb = false
    @State private var showQaSheet = false

    private var theme: VisualThemePreset {
        ParallaxStoryCardSnapshot.theme(for: variant, fallbackStyle: reportStyle)
    }

    private var thumbAssetId: String? {
        ParallaxStoryCardSnapshot.thumbnailAssetId(for: variant, fallback: fallbackThumbAssetId)
    }

    private var badgeText: String {
        ParallaxStoryCardSnapshot.scenePlaneBadge(
            sceneCount: variant.sceneCount,
            layerCount: variant.layerCount
        )
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Button(action: onOpen) {
                ZStack {
                    ParallaxStoryCoverSurface(
                        image: thumbnailImage,
                        theme: theme,
                        isLoading: isLoadingThumb
                    )
                }
                .frame(maxWidth: .infinity)
                .frame(height: 196)
                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(alignment: .topLeading) {
                    topBadges
                }
                .overlay(alignment: .bottomLeading) {
                    bottomOverlay
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(Color(meekerHex: theme.accentHex).opacity(0.45), lineWidth: 1.1)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open 2.5D Story: \(variant.title), \(badgeText), \(theme.name)")

            Button(action: onShare) {
                Image(systemName: "square.and.arrow.up")
                    .font(.system(size: 12.5, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(Color.black.opacity(0.54), in: Circle())
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(0.26), lineWidth: 0.9)
                    )
            }
            .buttonStyle(.plain)
            .padding(9)
            .accessibilityLabel("Share Web Link")
            .accessibilityHint("Copies or shares the interactive 2.5D Parallax Story web link")
        }
        .task(id: "\(variant.id)|\(thumbAssetId ?? "")") {
            guard let assetId = thumbAssetId else {
                thumbnailImage = nil
                return
            }
            isLoadingThumb = true
            defer { isLoadingThumb = false }
            thumbnailImage = await loadThumbnail(assetId)
        }
        .sheet(isPresented: $showQaSheet) {
            if let qa = variant.qa {
                VisualQaInspectorSheet(
                    title: variant.title,
                    subtitle: "\(theme.name) · \(badgeText) 2.5D Parallax Story QA",
                    qa: qa
                )
            }
        }
    }

    private var topBadges: some View {
        HStack(spacing: 5) {
            HStack(spacing: 4) {
                ParallaxThemeTriSwatch(theme: theme, dotSize: 7.5)
                Text(theme.shortName)
                    .font(.caption2.weight(.bold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .background(.ultraThinMaterial, in: Capsule())
            .foregroundStyle(.primary)

            HStack(spacing: 3.5) {
                Image(systemName: "square.3.layers.3d")
                    .font(.caption2.weight(.bold))
                Text(badgeText)
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .lineLimit(1)
            }
            .padding(.horizontal, 7.5)
            .padding(.vertical, 4.5)
            .background(accent.opacity(0.86), in: Capsule())
            .foregroundStyle(.white)

            if let qa = variant.qa {
                Button {
                    MeekerHaptics.lightTap()
                    showQaSheet = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: qa.needsPolish ? "wand.and.stars" : "checkmark.seal.fill")
                            .font(.caption2.weight(.bold))
                        Text("QA \(qa.score)")
                            .font(.caption2.weight(.bold).monospacedDigit())
                    }
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 4.5)
                    .background((qa.needsPolish ? Color.orange : MeekerTheme.sage).opacity(0.9), in: Capsule())
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Inspect PaperViz quality score \(qa.score)")
            }
        }
        .padding(.top, 9)
        .padding(.leading, 9)
        .padding(.trailing, 48)
    }

    private var bottomOverlay: some View {
        VStack(alignment: .leading, spacing: 7) {
            VStack(alignment: .leading, spacing: 2) {
                Text(variant.title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                if let sub = variant.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !sub.isEmpty {
                    Text(sub)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.82))
                        .lineLimit(1)
                }
            }

            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: "square.3.layers.3d.top.filled")
                        .font(.caption2.weight(.bold))
                    Text("Open 2.5D Story")
                        .font(.caption.weight(.bold))
                    Image(systemName: "arrow.up.right")
                        .font(.caption2.weight(.bold))
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(accent, in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color.white.opacity(0.30), lineWidth: 0.9)
                )
                .foregroundStyle(.white)
                .shadow(color: Color.black.opacity(0.28), radius: 6, y: 2)

                Spacer(minLength: 4)
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ParallaxStoryCoverSurface: View {
    let image: UIImage?
    let theme: VisualThemePreset
    let isLoading: Bool

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                LinearGradient(
                    colors: [
                        Color(meekerHex: theme.darkBgHex),
                        Color(meekerHex: theme.canvasBgHex).opacity(theme.isDark ? 0.96 : 0.72),
                        Color(meekerHex: theme.accentHex).opacity(0.60),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(.white.opacity(0.85))
                } else {
                    Image(systemName: "square.3.layers.3d.top.filled")
                        .font(.system(size: 38, weight: .light))
                        .foregroundStyle(.white.opacity(0.22))
                        .offset(y: -12)
                }
            }

            LinearGradient(
                colors: [
                    Color.black.opacity(0.36),
                    Color.black.opacity(0.10),
                    Color.black.opacity(0.80),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

private struct ParallaxStoryVariantGalleryStrip: View {
    let variants: [ParallaxStoryVariant]
    let activeVariantId: String
    let reportStyle: ReportStyle
    let accent: Color
    let loadThumbnail: (_ assetId: String) async -> UIImage?
    let onSelectAndOpen: (ParallaxStoryVariant) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Label("STORY VARIANTS (\(variants.count))", systemImage: "square.3.layers.3d")
                    .font(.caption2.weight(.bold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Tap any theme to open")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 9) {
                    ForEach(variants) { variant in
                        ParallaxStoryVariantTile(
                            variant: variant,
                            reportStyle: reportStyle,
                            isSelected: variant.id == activeVariantId,
                            accent: accent,
                            loadThumbnail: loadThumbnail,
                            onTap: { onSelectAndOpen(variant) }
                        )
                    }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 1)
            }
        }
    }
}

private struct ParallaxStoryVariantTile: View {
    let variant: ParallaxStoryVariant
    let reportStyle: ReportStyle
    let isSelected: Bool
    let accent: Color
    let loadThumbnail: (_ assetId: String) async -> UIImage?
    let onTap: () -> Void

    @State private var thumb: UIImage?

    private var theme: VisualThemePreset {
        ParallaxStoryCardSnapshot.theme(for: variant, fallbackStyle: reportStyle)
    }

    private var thumbAssetId: String? {
        ParallaxStoryCardSnapshot.thumbnailAssetId(for: variant)
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 4) {
                ZStack {
                    if let thumb {
                        Image(uiImage: thumb)
                            .resizable()
                            .scaledToFill()
                    } else {
                        LinearGradient(
                            colors: [
                                Color(meekerHex: theme.darkBgHex),
                                Color(meekerHex: theme.accentHex).opacity(0.68),
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                        Image(systemName: "square.3.layers.3d.top.filled")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.82))
                    }
                }
                .frame(width: 112, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white, accent)
                            .padding(4)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    Text("\(max(1, variant.sceneCount))×\(max(1, variant.layerCount))")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(Color.black.opacity(0.68), in: Capsule())
                        .foregroundStyle(.white)
                        .padding(4)
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(
                            isSelected ? accent : Color.primary.opacity(0.14),
                            lineWidth: isSelected ? 2.2 : 0.9
                        )
                )

                HStack(spacing: 4) {
                    ParallaxThemePaletteDot(theme: theme, size: 8)
                    Text(theme.shortName)
                        .font(.caption2.weight(isSelected ? .bold : .semibold))
                        .foregroundStyle(isSelected ? .primary : .secondary)
                        .lineLimit(1)
                }
                .frame(width: 112, alignment: .leading)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Launch \(theme.name) 2.5D Parallax Story")
        .task(id: "\(variant.id)|\(thumbAssetId ?? "")") {
            guard let assetId = thumbAssetId else {
                thumb = nil
                return
            }
            thumb = await loadThumbnail(assetId)
        }
    }
}

private struct ParallaxStoryReadyFooterBar: View {
    let selectedTheme: VisualThemePreset
    let hasMatchingThemeVariant: Bool
    let isDisabled: Bool
    let accent: Color
    let onOpenThemePicker: () -> Void
    let onRender: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            VisualThemeSwatchChip(
                theme: selectedTheme,
                labelPrefix: "Theme",
                compact: true,
                action: onOpenThemePicker
            )

            Spacer(minLength: 4)

            Button(action: onRender) {
                HStack(spacing: 5) {
                    Image(systemName: hasMatchingThemeVariant ? "arrow.clockwise" : "square.3.layers.3d.top.filled")
                        .font(.caption2.weight(.bold))
                    Text(hasMatchingThemeVariant ? "Re-Render" : "Render in Theme")
                        .font(.caption.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.84)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7.5)
                .background(accent.opacity(0.14), in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(accent.opacity(0.32), lineWidth: 1)
                )
                .foregroundStyle(accent)
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
            .opacity(isDisabled ? 0.55 : 1.0)
            .accessibilityLabel(
                hasMatchingThemeVariant
                    ? "Re-Render 2.5D Parallax Story in \(selectedTheme.name)"
                    : "Render 2.5D Parallax Story in \(selectedTheme.name)"
            )
        }
    }
}

private struct ParallaxStorySyncingFallbackRow: View {
    let sceneCount: Int
    let layerCount: Int
    let accent: Color
    let onShare: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .tint(accent)
            Text("Syncing \(ParallaxStoryCardSnapshot.scenePlaneBadge(sceneCount: sceneCount, layerCount: layerCount))...")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
            Spacer()
            Button(action: onShare) {
                Label("Share", systemImage: "square.and.arrow.up")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accent)
            }
            .buttonStyle(.plain)
        }
        .padding(.vertical, 6)
    }
}

private struct ParallaxStoryCreatePanel: View {
    let selectedTheme: VisualThemePreset
    let accent: Color
    let onOpenThemePicker: () -> Void
    let onCreate: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VisualThemeSwatchChip(
                theme: selectedTheme,
                labelPrefix: "Theme",
                compact: false,
                action: onOpenThemePicker
            )

            Button(action: onCreate) {
                HStack(spacing: 7) {
                    ParallaxThemePaletteDot(theme: selectedTheme, size: 12)
                    Image(systemName: "square.3.layers.3d.top.filled")
                        .font(.caption.weight(.bold))
                    Text("Create 2.5D Parallax Story")
                        .lineLimit(1)
                        .minimumScaleFactor(0.84)
                }
                .font(.caption.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Create 2.5D Parallax Story in \(selectedTheme.name)")
        }
    }
}

// MARK: - 2. Fullscreen Parallax Story Player Sheet

private enum ParallaxStoryBundleState: Equatable {
    case loading
    case ready(indexURL: URL, bundleDir: URL)
    case failed(String)
}

struct ParallaxStoryPlayerSheet: View {
    let reportId: String
    let variant: ParallaxStoryVariant
    let prepareBundle: () async throws -> (indexURL: URL, bundleDir: URL)
    let onShare: (() -> Void)?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var bundleState: ParallaxStoryBundleState = .loading
    @State private var reloadNonce: Int = 0
    @State private var gyroEnabled: Bool = true
    @State private var hasInitializedGyro: Bool = false
    @State private var recenterNonce: Int = 0
    @State private var isMotionAvailable: Bool = false
    @State private var statusFeedback: String?
    @State private var statusFeedbackTask: Task<Void, Never>?

    private var effectiveGyroEnabled: Bool {
        AppleMotionPolicy.effectiveParallaxGyroEnabled(userEnabled: gyroEnabled, reduceMotion: reduceMotion)
    }

    init(
        reportId: String,
        variant: ParallaxStoryVariant,
        prepareBundle: @escaping () async throws -> (indexURL: URL, bundleDir: URL),
        onShare: (() -> Void)? = nil
    ) {
        self.reportId = reportId
        self.variant = variant
        self.prepareBundle = prepareBundle
        self.onShare = onShare
    }

    private var theme: VisualThemePreset {
        let style = ReportStyle(rawValue: variant.style) ?? .editorial
        return VisualThemePreset.resolve(variant.visualThemeId, fallbackStyle: style)
    }

    private var loadTaskKey: String {
        "\(reportId)|\(variant.id)|\(reloadNonce)"
    }

    private var isBundleReady: Bool {
        if case .ready = bundleState { return true }
        return false
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            switch bundleState {
            case .loading:
                ParallaxStoryLoadingView(variant: variant, theme: theme)
            case .failed(let message):
                ParallaxStoryLoadErrorView(
                    message: message,
                    onRetry: {
                        MeekerHaptics.lightTap()
                        reloadNonce += 1
                    },
                    onClose: { dismiss() }
                )
            case .ready(let indexURL, let bundleDir):
                ParallaxStoryWebView(
                    indexURL: indexURL,
                    bundleDir: bundleDir,
                    gyroEnabled: effectiveGyroEnabled && scenePhase == .active,
                    recenterNonce: recenterNonce,
                    onMotionAvailabilityResolved: { available in
                        isMotionAvailable = available
                        if !available && gyroEnabled {
                            gyroEnabled = false
                        }
                    },
                    onSecurityPolicyFailed: { message in
                        bundleState = .failed(message)
                    }
                )
                .ignoresSafeArea()
            }

            ParallaxStoryPlayerChromeOverlay(
                isReady: isBundleReady,
                gyroEnabled: effectiveGyroEnabled,
                isMotionAvailable: isMotionAvailable,
                statusFeedback: statusFeedback,
                onToggleGyro: toggleGyro,
                onRecenterTilt: recenterTilt,
                onShare: onShare,
                onClose: {
                    MeekerHaptics.lightTap()
                    dismiss()
                }
            )
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if !hasInitializedGyro {
                hasInitializedGyro = true
                gyroEnabled = AppleMotionPolicy.initialParallaxGyroEnabled(reduceMotion: reduceMotion)
            }
        }
        .onChange(of: reduceMotion) { _, isReduced in
            if isReduced {
                gyroEnabled = false
                recenterNonce += 1
            }
        }
        .onDisappear {
            statusFeedbackTask?.cancel()
            statusFeedbackTask = nil
        }
        .task(id: loadTaskKey) {
            await loadStoryBundle()
        }
    }

    private func loadStoryBundle() async {
        bundleState = .loading
        do {
            let result = try await prepareBundle()
            guard !Task.isCancelled else { return }
            bundleState = .ready(indexURL: result.indexURL, bundleDir: result.bundleDir)
        } catch {
            guard !Task.isCancelled else { return }
            let message = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
            bundleState = .failed(message.isEmpty ? "Could not load 2.5D Parallax Story bundle." : message)
        }
    }

    private func toggleGyro() {
        MeekerHaptics.lightTap()
        if reduceMotion {
            gyroEnabled = false
            recenterNonce += 1
            showTransientFeedback("Tilt off while Reduce Motion is on")
            return
        }
        guard isMotionAvailable else {
            showTransientFeedback("Gyroscope unavailable on this device")
            return
        }
        gyroEnabled.toggle()
        if !gyroEnabled {
            recenterNonce += 1
        }
        showTransientFeedback(gyroEnabled ? "Gyro Tilt On" : "Gyro Tilt Off")
    }

    private func recenterTilt() {
        MeekerHaptics.lightTap()
        recenterNonce += 1
        showTransientFeedback("Tilt Recentered")
    }

    private func showTransientFeedback(_ text: String) {
        statusFeedbackTask?.cancel()
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
            statusFeedback = text
        }
        statusFeedbackTask = Task {
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled else { return }
            if statusFeedback == text {
                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
                    statusFeedback = nil
                }
            }
        }
    }
}

// MARK: - Player Sheet Subviews

private struct ParallaxStoryLoadingView: View {
    let variant: ParallaxStoryVariant
    let theme: VisualThemePreset

    private var themeAccent: Color { Color(meekerHex: theme.accentHex) }

    private var summaryText: String {
        ParallaxStoryCardSnapshot.scenePlaneBadge(
            sceneCount: variant.sceneCount,
            layerCount: variant.layerCount
        )
    }

    var body: some View {
        VStack(spacing: 16) {
            ZStack {
                Circle()
                    .fill(themeAccent.opacity(0.16))
                    .frame(width: 72, height: 72)
                Image(systemName: "square.3.layers.3d.top.filled")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(themeAccent)
            }

            VStack(spacing: 6) {
                Text("Preparing 2.5D Depth Layers...")
                    .font(.headline.weight(.semibold))
                    .foregroundStyle(.white)

                Text(variant.title)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.78))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .padding(.horizontal, 28)

                HStack(spacing: 6) {
                    ParallaxThemePaletteDot(theme: theme, size: 9)
                    Text("\(theme.shortName) · \(summaryText)")
                        .font(.caption.weight(.semibold).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.68))
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.10), in: Capsule())
            }

            ProgressView()
                .controlSize(.regular)
                .tint(.white)
                .padding(.top, 4)
        }
        .padding(24)
    }
}

private struct ParallaxStoryLoadErrorView: View {
    let message: String
    let onRetry: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(MeekerTheme.coral)

            VStack(spacing: 6) {
                Text("Could Not Open Story")
                    .font(.headline.weight(.bold))
                    .foregroundStyle(.white)

                Text(message)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.75))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Button(action: onClose) {
                    Text("Close")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(Color.white.opacity(0.14), in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button(action: onRetry) {
                    Label("Retry", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.bold))
                        .padding(.horizontal, 22)
                        .padding(.vertical, 10)
                        .background(ParallaxStoryStudioCard.parallaxAccent, in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(22)
        .frame(maxWidth: 320)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 1)
        )
        .padding(24)
    }
}

private struct ParallaxStoryPlayerChromeOverlay: View {
    let isReady: Bool
    let gyroEnabled: Bool
    let isMotionAvailable: Bool
    let statusFeedback: String?
    let onToggleGyro: () -> Void
    let onRecenterTilt: () -> Void
    let onShare: (() -> Void)?
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            HStack(spacing: 4) {
                Spacer(minLength: 16)

                if isReady && gyroEnabled && isMotionAvailable {
                    Button(action: onRecenterTilt) {
                        Image(systemName: "scope")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(Color.black.opacity(0.46), in: Circle())
                            .overlay(
                                Circle()
                                    .stroke(Color.white.opacity(0.24), lineWidth: 0.9)
                            )
                            .higTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel("Recenter Tilt")
                    .accessibilityHint("Calibrates current holding angle as center")
                }

                if isReady {
                    Button(action: onToggleGyro) {
                        HStack(spacing: 4.5) {
                            Image(systemName: "gyroscope")
                                .font(.system(size: 13, weight: .bold))
                            Text(gyroEnabled ? "Tilt" : "Off")
                                .font(.caption2.weight(.bold))
                        }
                        .padding(.horizontal, 10)
                        .frame(height: 34)
                        .background(
                            gyroEnabled
                                ? MeekerTheme.amber.opacity(0.88)
                                : Color.black.opacity(0.46),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .stroke(
                                    gyroEnabled
                                        ? MeekerTheme.warmGold.opacity(0.90)
                                        : Color.white.opacity(0.22),
                                    lineWidth: 1
                                )
                        )
                        .foregroundStyle(.white)
                        .higTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel("Gyroscope tilt")
                    .accessibilityValue(gyroEnabled ? "On" : "Off")
                    .accessibilityAddTraits(gyroEnabled ? .isSelected : [])
                }

                if let onShare {
                    Button(action: {
                        MeekerHaptics.lightTap()
                        onShare()
                    }) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 13.5, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(Color.black.opacity(0.46), in: Circle())
                            .overlay(
                                Circle()
                                    .stroke(Color.white.opacity(0.24), lineWidth: 0.9)
                            )
                            .higTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel("Share 2.5D Story")
                }

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 34, height: 34)
                        .background(Color.black.opacity(0.54), in: Circle())
                        .overlay(
                            Circle()
                                .stroke(Color.white.opacity(0.28), lineWidth: 0.9)
                        )
                        .higTouchTarget()
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .keyboardShortcut(.cancelAction)
                .accessibilityLabel("Close 2.5D Story")
            }

            if let statusFeedback {
                Text(statusFeedback)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.68), in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(Color.white.opacity(0.18), lineWidth: 0.8)
                    )
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
            }

            Spacer(minLength: 0)
        }
        .padding(.top, 8)
        .padding(.trailing, 14)
        .padding(.leading, 14)
    }
}

// MARK: - 3. Offline WKWebView + Native 60 Hz CoreMotion Gyroscope Bridge

/// Thread-safe wrapper around `CMMotionManager` so `deinit` and `dismantleUIView` can both stop
/// device motion updates cleanly without Swift 6 actor-isolation warnings or sensor leaks.
private final class ParallaxMotionSensorBox: @unchecked Sendable {
    #if canImport(CoreMotion) && !targetEnvironment(macCatalyst)
    private let lock = NSLock()
    private let manager = CMMotionManager()
    private let queue: OperationQueue = {
        let q = OperationQueue()
        q.name = "com.meeker.parallax.motion"
        q.maxConcurrentOperationCount = 1
        q.qualityOfService = .userInteractive
        return q
    }()

    var isAvailable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return manager.isDeviceMotionAvailable
    }

    func start(
        interval: TimeInterval = 1.0 / 60.0,
        onSample: @escaping @Sendable (_ roll: Double, _ pitch: Double) -> Void
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard manager.isDeviceMotionAvailable else { return }
        if manager.isDeviceMotionActive { return }
        manager.deviceMotionUpdateInterval = interval
        manager.startDeviceMotionUpdates(to: queue) { motion, _ in
            guard let motion else { return }
            onSample(motion.attitude.roll, motion.attitude.pitch)
        }
    }

    func stop() {
        lock.lock()
        defer { lock.unlock() }
        if manager.isDeviceMotionActive {
            manager.stopDeviceMotionUpdates()
        }
        queue.cancelAllOperations()
    }

    deinit {
        stop()
    }
    #else
    var isAvailable: Bool { false }
    func start(interval: TimeInterval = 1.0 / 60.0, onSample: @escaping @Sendable (_ roll: Double, _ pitch: Double) -> Void) {}
    func stop() {}
    #endif
}

@MainActor
private final class ParallaxMotionCoordinator: NSObject, WKNavigationDelegate {
    private nonisolated let sensor = ParallaxMotionSensorBox()
    private static let posixLocale = Locale(identifier: "en_US_POSIX")
    private static let maxTiltRadians: Double = 0.42
    private static let lowPassAlpha: Double = 0.18
    private static let minJSInterval: CFTimeInterval = 1.0 / 50.0
    private static let deadbandEpsilon: Double = 0.002

    weak var webView: WKWebView?
    var loadedIndexURL: URL?
    var allowedReadRoot: URL?
    var lastRecenterNonce: Int = 0

    private var isPageLoaded = false
    private var gyroEnabled = false
    private var neutralX: Double?
    private var neutralY: Double?
    private var smoothedX: Double = 0
    private var smoothedY: Double = 0
    private var lastSentX: Double = 0
    private var lastSentY: Double = 0
    private var lastJSTimestamp: CFTimeInterval = 0
    private var isEvaluatingJS = false
    private var pendingBundleLoadTask: Task<Void, Never>?
    private var onSecurityPolicyFailed: ((String) -> Void)?
    private static var cachedOfflineRuleList: WKContentRuleList?

    var isMotionAvailable: Bool {
        sensor.isAvailable
    }

    deinit {
        pendingBundleLoadTask?.cancel()
        sensor.stop()
    }

    func loadBundleIfNeeded(
        indexURL: URL,
        bundleDir: URL,
        in webView: WKWebView,
        onSecurityPolicyFailed: @escaping (String) -> Void
    ) {
        self.webView = webView
        self.allowedReadRoot = bundleDir
        self.onSecurityPolicyFailed = onSecurityPolicyFailed
        guard loadedIndexURL != indexURL else { return }
        loadedIndexURL = indexURL
        isPageLoaded = false
        pendingBundleLoadTask?.cancel()
        loadWithOfflineRules(indexURL: indexURL, bundleDir: bundleDir, in: webView)
    }

    private func loadWithOfflineRules(indexURL: URL, bundleDir: URL, in webView: WKWebView) {
        if let cached = Self.cachedOfflineRuleList {
            webView.configuration.userContentController.removeAllContentRuleLists()
            webView.configuration.userContentController.add(cached)
            webView.loadFileURL(indexURL, allowingReadAccessTo: bundleDir)
            return
        }
        pendingBundleLoadTask = Task { @MainActor [weak self, weak webView] in
            let ruleList = await Self.compileOfflineRuleList()
            guard !Task.isCancelled,
                  let self,
                  let webView,
                  self.loadedIndexURL == indexURL else { return }
            guard let ruleList else {
                // Fail closed: never execute untrusted offline story HTML/JS without egress rules.
                self.loadedIndexURL = nil
                self.onSecurityPolicyFailed?(
                    "Could not initialize the offline security sandbox for this story. Tap Retry to try again."
                )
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

    func setGyroEnabled(_ enabled: Bool) {
        let effective = enabled && sensor.isAvailable
        guard effective != gyroEnabled else { return }
        gyroEnabled = effective
        if effective {
            resetNeutralReference()
            startMotionUpdates()
        } else {
            sensor.stop()
            resetNeutralReference()
            injectTiltToWebView(x: 0, y: 0, force: true)
        }
    }

    func recenterTilt() {
        resetNeutralReference()
        injectTiltToWebView(x: 0, y: 0, force: true)
    }

    func teardown(webView: WKWebView) {
        pendingBundleLoadTask?.cancel()
        pendingBundleLoadTask = nil
        gyroEnabled = false
        isPageLoaded = false
        sensor.stop()
        webView.configuration.userContentController.removeAllContentRuleLists()
        webView.navigationDelegate = nil
        webView.stopLoading()
        self.webView = nil
    }

    private func resetNeutralReference() {
        neutralX = nil
        neutralY = nil
        smoothedX = 0
        smoothedY = 0
        lastSentX = 0
        lastSentY = 0
    }

    private func startMotionUpdates() {
        sensor.start(interval: 1.0 / 60.0) { [weak self] roll, pitch in
            Task { @MainActor [weak self] in
                self?.processMotionSample(roll: roll, pitch: pitch)
            }
        }
    }

    private func processMotionSample(roll: Double, pitch: Double) {
        guard gyroEnabled, isPageLoaded else { return }

        let (axisX, axisY) = orientedAxes(roll: roll, pitch: pitch)
        if neutralX == nil || neutralY == nil {
            neutralX = axisX
            neutralY = axisY
            smoothedX = 0
            smoothedY = 0
            return
        }

        let deltaX = Self.wrapAngle(axisX - (neutralX ?? axisX))
        let deltaY = Self.wrapAngle(axisY - (neutralY ?? axisY))

        let targetX = Self.clamp(deltaX / Self.maxTiltRadians, min: -1, max: 1)
        let targetY = Self.clamp(deltaY / Self.maxTiltRadians, min: -1, max: 1)

        smoothedX += (targetX - smoothedX) * Self.lowPassAlpha
        smoothedY += (targetY - smoothedY) * Self.lowPassAlpha

        let now = CACurrentMediaTime()
        guard now - lastJSTimestamp >= Self.minJSInterval else { return }
        injectTiltToWebView(x: smoothedX, y: smoothedY, force: false)
    }

    private func orientedAxes(roll: Double, pitch: Double) -> (Double, Double) {
        let orientation = webView?.window?.windowScene?.interfaceOrientation ?? .portrait
        switch orientation {
        case .landscapeLeft:
            return (pitch, -roll)
        case .landscapeRight:
            return (-pitch, roll)
        case .portraitUpsideDown:
            return (-roll, -pitch)
        default:
            return (roll, pitch)
        }
    }

    private func injectTiltToWebView(x: Double, y: Double, force: Bool) {
        guard isPageLoaded, let webView else { return }
        if !force {
            if isEvaluatingJS { return }
            if abs(x - lastSentX) < Self.deadbandEpsilon && abs(y - lastSentY) < Self.deadbandEpsilon {
                return
            }
        }

        let clampedX = Self.clamp(x, min: -1, max: 1)
        let clampedY = Self.clamp(y, min: -1, max: 1)
        let xStr = String(format: "%.4f", locale: Self.posixLocale, clampedX)
        let yStr = String(format: "%.4f", locale: Self.posixLocale, clampedY)

        lastSentX = clampedX
        lastSentY = clampedY
        lastJSTimestamp = CACurrentMediaTime()
        isEvaluatingJS = true

        webView.evaluateJavaScript(
            "window.__MEEKER_SET_TILT__ && window.__MEEKER_SET_TILT__(\(xStr), \(yStr))"
        ) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.isEvaluatingJS = false
            }
        }
    }

    private static func wrapAngle(_ radians: Double) -> Double {
        var r = radians
        while r > .pi { r -= 2 * .pi }
        while r < -.pi { r += 2 * .pi }
        return r
    }

    private static func clamp(_ value: Double, min lo: Double, max hi: Double) -> Double {
        Swift.min(hi, Swift.max(lo, value))
    }

    // MARK: WKNavigationDelegate

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isPageLoaded = true
        if gyroEnabled {
            resetNeutralReference()
            startMotionUpdates()
        } else {
            injectTiltToWebView(x: 0, y: 0, force: true)
        }
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction
    ) async -> WKNavigationActionPolicy {
        guard let url = navigationAction.request.url else {
            return .cancel
        }
        if url.isFileURL {
            guard let rootURL = allowedReadRoot else {
                return .cancel
            }
            return ParallaxStoryWebPolicy.isAllowedFileNavigation(url: url, bundleRoot: rootURL)
                ? .allow
                : .cancel
        }
        if navigationAction.navigationType == .linkActivated,
           let safeURL = ExternalWebURL.validated(url) {
            await UIApplication.shared.open(safeURL)
            return .cancel
        }
        return .cancel
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let indexURL = loadedIndexURL, let bundleDir = allowedReadRoot else { return }
        isPageLoaded = false
        pendingBundleLoadTask?.cancel()
        loadWithOfflineRules(indexURL: indexURL, bundleDir: bundleDir, in: webView)
    }
}

private struct ParallaxStoryWebView: UIViewRepresentable {
    let indexURL: URL
    let bundleDir: URL
    let gyroEnabled: Bool
    let recenterNonce: Int
    let onMotionAvailabilityResolved: (Bool) -> Void
    let onSecurityPolicyFailed: (String) -> Void

    func makeCoordinator() -> ParallaxMotionCoordinator {
        ParallaxMotionCoordinator()
    }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.allowsInlineMediaPlayback = true
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.defaultWebpagePreferences.allowsContentJavaScript = true

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.isOpaque = true
        webView.backgroundColor = .black
        webView.scrollView.backgroundColor = .black
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.bounces = false
        webView.scrollView.isScrollEnabled = false
        webView.scrollView.showsVerticalScrollIndicator = false
        webView.scrollView.showsHorizontalScrollIndicator = false
        webView.allowsBackForwardNavigationGestures = false
        webView.isInspectable = false

        let coordinator = context.coordinator
        coordinator.lastRecenterNonce = recenterNonce
        coordinator.loadBundleIfNeeded(
            indexURL: indexURL,
            bundleDir: bundleDir,
            in: webView,
            onSecurityPolicyFailed: onSecurityPolicyFailed
        )
        coordinator.setGyroEnabled(gyroEnabled)

        let available = coordinator.isMotionAvailable
        Task { @MainActor in
            onMotionAvailabilityResolved(available)
        }
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {
        let coordinator = context.coordinator
        coordinator.loadBundleIfNeeded(
            indexURL: indexURL,
            bundleDir: bundleDir,
            in: uiView,
            onSecurityPolicyFailed: onSecurityPolicyFailed
        )
        coordinator.setGyroEnabled(gyroEnabled)

        if coordinator.lastRecenterNonce != recenterNonce {
            coordinator.lastRecenterNonce = recenterNonce
            coordinator.recenterTilt()
        }
    }

    static func dismantleUIView(_ uiView: WKWebView, coordinator: ParallaxMotionCoordinator) {
        coordinator.teardown(webView: uiView)
    }
}
