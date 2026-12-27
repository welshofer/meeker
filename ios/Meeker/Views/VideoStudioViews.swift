import AVFoundation
import AVKit
import MeekerCore
import Photos
import SwiftUI
import UIKit

// MARK: - Photos Library & Share File Helpers

enum VideoPhotoLibrarySaver {
    enum SaveError: LocalizedError, Sendable {
        case denied
        case missingFile
        case unavailable

        var errorDescription: String? {
            switch self {
            case .denied:
                return "Photos access denied. Allow Add Photos in Settings > Privacy > Photos."
            case .missingFile:
                return "Local video file could not be found."
            case .unavailable:
                return "Video download service is currently unavailable."
            }
        }
    }

    static func saveToPhotos(fileURL: URL) async throws {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            throw SaveError.missingFile
        }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw SaveError.denied
        }
        let localURL = fileURL
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .video, fileURL: localURL, options: nil)
        }
    }

    static func prepareShareFileURL(
        from sourceURL: URL,
        title: String,
        themeShortName: String? = nil
    ) -> URL {
        let combined = [title, themeShortName].compactMap { $0 }.joined(separator: "-")
        let rawSlug = combined
            .lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let slug = rawSlug.isEmpty ? "meeker-video-overview" : String(rawSlug.prefix(56))
        let filename = "\(slug)-video.mp4"
        let exportsRootPath = TemporaryExport.exportsRootDirectory.standardizedFileURL.path
        let exportsPrefix = exportsRootPath.hasSuffix("/") ? exportsRootPath : exportsRootPath + "/"
        if sourceURL.standardizedFileURL.path.hasPrefix(exportsPrefix),
           sourceURL.lastPathComponent == filename {
            return sourceURL
        }
        return (try? TemporaryExport.copy(from: sourceURL, filename: filename)) ?? sourceURL
    }
}

// MARK: - Fullscreen Video Player Presentation Payload

struct VideoPlayerPresentation: Identifiable, Hashable, Sendable {
    let id: String
    let url: URL
    let title: String
    let subtitle: String
    let driveUrl: String?
    let chapters: [VideoChapter]
    let mode: VideoProductionMode?

    init(
        id: String = UUID().uuidString,
        url: URL,
        title: String,
        subtitle: String,
        driveUrl: String? = nil,
        chapters: [VideoChapter] = [],
        mode: VideoProductionMode? = nil
    ) {
        self.id = id
        self.url = url
        self.title = title
        self.subtitle = subtitle
        self.driveUrl = driveUrl
        self.chapters = chapters
        self.mode = mode
    }
}

private extension VideoProductionMode {
    var studioBadgeLabel: String {
        switch self {
        case .explainer: return "Explainer"
        case .parallax: return "2.5D Parallax"
        case .cinematic: return "Veo 3.1"
        }
    }

    var headerBadgeLabel: String {
        switch self {
        case .explainer: return "Explainer"
        case .parallax: return "2.5D Parallax"
        case .cinematic: return "Cinematic · Veo 3.1"
        }
    }

    var filmstripBadgeLabel: String {
        switch self {
        case .explainer: return "Exp"
        case .parallax: return "2.5D"
        case .cinematic: return "Veo"
        }
    }

    var helperDescription: String {
        switch self {
        case .explainer:
            return "Fast NotebookLM-style narrated slides, charts & artwork"
        case .parallax:
            return "3-plane Vertex Nano Banana 3 depth inside locked slides + Z-sandwiched cover"
        case .cinematic:
            return "Hybrid Veo 3.1 motion clips (~3-5 min)"
        }
    }

    var progressWaitNote: String {
        switch self {
        case .explainer:
            return "Safe to leave — Meeker will notify you when ready."
        case .parallax:
            return "Safe to leave — Meeker will notify you when ready (~2–3 min for 3-plane 2.5D depth layers)."
        case .cinematic:
            return "Safe to leave — Meeker will notify you when ready (~3–5 min for Veo 3.1 clips)."
        }
    }

    func badgeColor(defaultAccent: Color) -> Color {
        switch self {
        case .parallax:
            return VideoStudioCardView.parallaxAccent
        case .explainer, .cinematic:
            return defaultAccent
        }
    }
}

// MARK: - Lightweight Flat Studio State (Zero WhitePaperReport Copies)

struct VideoStudioCardState: Sendable {
    let reportId: String?
    let status: WhitePaperVideoStatus?
    let progress: Int
    let stage: String?
    let error: String?
    let activeMode: VideoProductionMode
    let activeAspectRatio: VideoAspectRatio
    let activeNarrationFormat: VideoNarrationFormat
    let burnCaptions: Bool
    let activeThemeId: String
    let variants: [VideoVariant]
    let chapters: [VideoChapter]
    let selectedVariantId: String?
    let hasCompletedVideo: Bool
    let isGenerating: Bool
    let durationSeconds: Int?
    let driveUrl: String?
    let isStarting: Bool
    let title: String

    init(
        reportId: String?,
        status: WhitePaperVideoStatus?,
        progress: Int,
        stage: String?,
        error: String?,
        activeMode: VideoProductionMode,
        activeAspectRatio: VideoAspectRatio,
        activeNarrationFormat: VideoNarrationFormat,
        burnCaptions: Bool,
        activeThemeId: String,
        variants: [VideoVariant],
        chapters: [VideoChapter] = [],
        selectedVariantId: String?,
        hasCompletedVideo: Bool,
        isGenerating: Bool,
        durationSeconds: Int?,
        driveUrl: String?,
        isStarting: Bool,
        title: String
    ) {
        self.reportId = reportId
        self.status = status
        self.progress = progress
        self.stage = stage
        self.error = error
        self.activeMode = activeMode
        self.activeAspectRatio = activeAspectRatio
        self.activeNarrationFormat = activeNarrationFormat
        self.burnCaptions = burnCaptions
        self.activeThemeId = activeThemeId
        self.variants = variants
        self.chapters = chapters
        self.selectedVariantId = selectedVariantId
        self.hasCompletedVideo = hasCompletedVideo
        self.isGenerating = isGenerating
        self.durationSeconds = durationSeconds
        self.driveUrl = driveUrl
        self.isStarting = isStarting
        self.title = title
    }

    var activeTheme: VisualThemePreset {
        VisualThemePreset.resolve(activeThemeId)
    }

    var activeVariant: VideoVariant? {
        if let selectedVariantId,
           let matched = variants.first(where: { $0.id == selectedVariantId }) {
            return matched
        }
        return variants.last ?? variants.first
    }

    var activeChapters: [VideoChapter] {
        if let variantChapters = activeVariant?.chapters, !variantChapters.isEmpty {
            return variantChapters
        }
        return chapters
    }

    var activeVariantIndex: Int {
        guard let active = activeVariant,
              let idx = variants.firstIndex(where: { $0.id == active.id }) else {
            return 0
        }
        return idx
    }

    var formattedDuration: String? {
        if let variantDuration = activeVariant?.formattedDuration {
            return variantDuration
        }
        return VideoStudioCardView.formatDuration(durationSeconds)
    }
}

// MARK: - Compact Theme Swatches

private struct VideoThemePaletteDot: View {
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

private struct VideoThemeTriSwatch: View {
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

// MARK: - 1. Main Video Studio Card View

struct VideoStudioCardView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    nonisolated static let videoAccent = Color(red: 0.82, green: 0.22, blue: 0.36)
    nonisolated static let parallaxAccent = Color(red: 0.44, green: 0.30, blue: 0.86)

    let state: VideoStudioCardState
    let onSelectMode: (VideoProductionMode) -> Void
    let onSelectAspectRatio: (VideoAspectRatio) -> Void
    let onSelectNarrationFormat: (VideoNarrationFormat) -> Void
    let onToggleBurnCaptions: (Bool) -> Void
    let onOpenThemePicker: (_ renderImmediately: Bool) -> Void
    let onSelectVariant: (String?) -> Void
    let onStartVideo: (_ createNewVariant: Bool, _ force: Bool) -> Void
    let onDeleteVariant: (_ reportId: String, _ variantId: String) async -> Void
    let onWatchVideo: (VideoPlayerPresentation) -> Void
    let onShareVideo: (URL) -> Void
    var onRefineVideo: ((VideoVariant?) -> Void)? = nil

    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?

    @State private var isLoadingPlay = false
    @State private var isSavingToPhotos = false
    @State private var isPreparingShare = false
    @State private var savedToPhotosVariantId: String?
    @State private var actionError: String?
    @State private var pendingDeleteVariant: VideoVariant?
    @State private var isDeletingVariant = false
    @State private var previousVariantIds: [String] = []
    @State private var qaInspectVariant: VideoVariant?

    private var accent: Color { Self.videoAccent }
    private var isBusyGenerating: Bool { state.isGenerating || state.isStarting }

    nonisolated static func formatDuration(_ seconds: Int?) -> String? {
        guard let secs = seconds, secs > 0 else { return nil }
        let mins = secs / 60
        let rem = secs % 60
        return String(format: "%d:%02d", mins, rem)
    }

    nonisolated static func fallbackStage(for status: WhitePaperVideoStatus?) -> String {
        switch status ?? .queued {
        case .queued: return "Starting Video Studio..."
        case .researching: return "Researching verified facts & figures..."
        case .scripting: return "Scripting scenes & narration cues..."
        case .illustrating: return "Illustrating scenes & visual plates..."
        case .narrating: return "Narrating studio audio tracks..."
        case .rendering: return "Mastering MP4 with embedded CC track..."
        case .completed: return "Video overview ready"
        case .failed: return "Video generation failed"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            VideoStudioHeaderView(
                state: state,
                accent: accent,
                onRegenerate: {
                    MeekerHaptics.lightTap()
                    onStartVideo(true, true)
                }
            )

            if isBusyGenerating {
                VideoStudioProgressBanner(
                    status: state.status ?? .queued,
                    progress: state.progress,
                    stageText: state.stage ?? Self.fallbackStage(for: state.status),
                    mode: state.activeMode,
                    aspectRatio: state.activeAspectRatio,
                    theme: state.activeTheme,
                    accent: accent
                )
            } else if state.hasCompletedVideo,
                      let reportId = state.reportId,
                      let active = state.activeVariant {
                VideoPosterPreviewCard(
                    reportId: reportId,
                    variant: active,
                    variantIndex: state.activeVariantIndex,
                    totalCount: state.variants.count,
                    isLoadingVideo: isLoadingPlay,
                    accent: accent,
                    onTapWatch: {
                        watchVariant(active, reportId: reportId)
                    }
                )

                VideoActiveActionBar(
                    variant: active,
                    fallbackDriveUrl: state.driveUrl,
                    isLoadingPlay: isLoadingPlay,
                    isSavingToPhotos: isSavingToPhotos,
                    isPreparingShare: isPreparingShare,
                    isSavedToPhotos: savedToPhotosVariantId == active.id,
                    isDeletingVariant: isDeletingVariant,
                    isGenerating: isBusyGenerating,
                    accent: accent,
                    onWatch: { watchVariant(active, reportId: reportId) },
                    onSaveToPhotos: { saveVariantToPhotos(active, reportId: reportId) },
                    onShare: { shareVariant(active, reportId: reportId) },
                    onRenderAnotherStyle: {
                        MeekerHaptics.lightTap()
                        onOpenThemePicker(true)
                    },
                    onRefine: onRefineVideo != nil
                        ? {
                            MeekerHaptics.lightTap()
                            onRefineVideo?(active)
                        }
                        : nil,
                    onRequestDelete: {
                        MeekerHaptics.lightTap()
                        pendingDeleteVariant = active
                    }
                )

                if let qa = active.qa {
                    HStack {
                        VisualQaPillBadge(qa: qa) {
                            qaInspectVariant = active
                        }
                        Spacer()
                    }
                }

                if let actionError, !actionError.isEmpty {
                    Label(actionError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(MeekerTheme.coral)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VideoVariantFilmstripView(
                    reportId: reportId,
                    variants: state.variants,
                    selectedVariantId: active.id,
                    isGenerating: isBusyGenerating,
                    accent: accent,
                    onSelectVariant: { variantId in
                        MeekerHaptics.lightTap()
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                            onSelectVariant(variantId)
                        }
                    },
                    onWatchVariant: { variant in
                        watchVariant(variant, reportId: reportId)
                    },
                    onRefineVariant: onRefineVideo != nil
                        ? { variant in
                            MeekerHaptics.lightTap()
                            onRefineVideo?(variant)
                        }
                        : nil,
                    onRequestDelete: { variant in
                        MeekerHaptics.lightTap()
                        pendingDeleteVariant = variant
                    },
                    onAddAnotherStyle: {
                        MeekerHaptics.lightTap()
                        onOpenThemePicker(true)
                    }
                )

                VideoStudioConfigBar(
                    mode: state.activeMode,
                    aspectRatio: state.activeAspectRatio,
                    narrationFormat: state.activeNarrationFormat,
                    burnCaptions: state.burnCaptions,
                    theme: state.activeTheme,
                    hasExistingVideo: true,
                    isDisabled: isBusyGenerating,
                    isStarting: state.isStarting,
                    errorText: state.error,
                    accent: accent,
                    onSelectMode: onSelectMode,
                    onSelectAspectRatio: onSelectAspectRatio,
                    onSelectNarrationFormat: onSelectNarrationFormat,
                    onToggleBurnCaptions: onToggleBurnCaptions,
                    onOpenThemePicker: { onOpenThemePicker(false) },
                    onSubmitRender: {
                        MeekerHaptics.lightTap()
                        onStartVideo(true, true)
                    }
                )
            } else if state.hasCompletedVideo {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(accent)
                    Text("Loading rendered video preview...")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 8)
            } else {
                VideoStudioConfigBar(
                    mode: state.activeMode,
                    aspectRatio: state.activeAspectRatio,
                    narrationFormat: state.activeNarrationFormat,
                    burnCaptions: state.burnCaptions,
                    theme: state.activeTheme,
                    hasExistingVideo: false,
                    isDisabled: isBusyGenerating,
                    isStarting: state.isStarting,
                    errorText: state.error,
                    accent: accent,
                    onSelectMode: onSelectMode,
                    onSelectAspectRatio: onSelectAspectRatio,
                    onSelectNarrationFormat: onSelectNarrationFormat,
                    onToggleBurnCaptions: onToggleBurnCaptions,
                    onOpenThemePicker: { onOpenThemePicker(false) },
                    onSubmitRender: {
                        MeekerHaptics.lightTap()
                        onStartVideo(false, state.status == .failed)
                    }
                )
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(accent.opacity(state.hasCompletedVideo || isBusyGenerating ? 0.34 : 0.18), lineWidth: 1)
        )
        .onAppear {
            previousVariantIds = state.variants.map(\.id)
            if state.selectedVariantId == nil, let active = state.activeVariant {
                onSelectVariant(active.id)
            }
        }
        .onChange(of: state.variants.map(\.id)) { _, newIds in
            if let newest = newIds.last,
               newIds.count > previousVariantIds.count,
               !previousVariantIds.contains(newest) {
                onSelectVariant(newest)
            } else if let selected = state.selectedVariantId, !newIds.contains(selected) {
                onSelectVariant(newIds.last)
            }
            previousVariantIds = newIds
        }
        .confirmationDialog(
            "Delete Video Variant?",
            isPresented: Binding(
                get: { pendingDeleteVariant != nil },
                set: { if !$0 { pendingDeleteVariant = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = pendingDeleteVariant {
                Button(
                    "Delete \(target.visualTheme.shortName) (\(target.aspectRatio.shortName))",
                    role: .destructive
                ) {
                    confirmDelete(target)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteVariant = nil
            }
        } message: {
            Text("This removes the rendered MP4 variant from your report gallery.")
        }
        .sheet(item: $qaInspectVariant) { variant in
            if let qa = variant.qa {
                VisualQaInspectorSheet(
                    title: variant.title,
                    subtitle: "\(variant.visualTheme.name) · \(variant.mode.studioBadgeLabel) Keyframe QA",
                    qa: qa,
                    polishActionLabel: onRefineVideo != nil ? "Refine Video Visuals" : nil,
                    onPolish: onRefineVideo != nil
                        ? { _ in
                            onRefineVideo?(variant)
                        }
                        : nil
                )
            }
        }
    }

    private func resolveLocalVideoURL(for variant: VideoVariant, reportId: String) async throws -> URL {
        if let cached = appModel?.cachedVideoFileURL(reportId: reportId, assetId: variant.assetId),
           FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }
        guard let appModel else {
            throw VideoPhotoLibrarySaver.SaveError.unavailable
        }
        return try await appModel.loadVideoFileURL(
            reportId: reportId,
            assetId: variant.assetId,
            forceRefresh: false
        )
    }

    private func subtitleForVariant(_ variant: VideoVariant) -> String {
        var parts: [String] = [variant.visualTheme.shortName]
        parts.append(variant.mode.studioBadgeLabel)
        parts.append(variant.aspectRatio.shortName)
        if let duration = variant.formattedDuration {
            parts.append(duration)
        }
        return parts.joined(separator: " · ")
    }

    private func watchVariant(_ variant: VideoVariant, reportId: String) {
        guard !isLoadingPlay else { return }
        actionError = nil
        isLoadingPlay = true
        MeekerHaptics.lightTap()
        AudioBriefPlayer.shared.stop()

        Task {
            defer { isLoadingPlay = false }
            do {
                let localURL = try await resolveLocalVideoURL(for: variant, reportId: reportId)
                let resolvedChapters: [VideoChapter] = {
                    if let variantChapters = variant.chapters, !variantChapters.isEmpty {
                        return variantChapters
                    }
                    return state.activeChapters
                }()
                let presentation = VideoPlayerPresentation(
                    id: "\(reportId)-\(variant.id)",
                    url: localURL,
                    title: variant.title.isEmpty ? state.title : variant.title,
                    subtitle: subtitleForVariant(variant),
                    driveUrl: variant.driveUrl ?? state.driveUrl,
                    chapters: resolvedChapters,
                    mode: variant.mode
                )
                onWatchVideo(presentation)
            } catch {
                MeekerHaptics.warning()
                actionError = error.localizedDescription
            }
        }
    }

    private func saveVariantToPhotos(_ variant: VideoVariant, reportId: String) {
        guard !isSavingToPhotos else { return }
        actionError = nil
        isSavingToPhotos = true
        Task {
            defer { isSavingToPhotos = false }
            do {
                let localURL = try await resolveLocalVideoURL(for: variant, reportId: reportId)
                try await VideoPhotoLibrarySaver.saveToPhotos(fileURL: localURL)
                MeekerHaptics.actionApproved()
                savedToPhotosVariantId = variant.id
                appModel?.showToast("Saved \(variant.visualTheme.shortName) video to Photos!")
                Task {
                    try? await Task.sleep(for: .seconds(2.4))
                    if savedToPhotosVariantId == variant.id {
                        savedToPhotosVariantId = nil
                    }
                }
            } catch {
                MeekerHaptics.warning()
                actionError = error.localizedDescription
            }
        }
    }

    private func shareVariant(_ variant: VideoVariant, reportId: String) {
        guard !isPreparingShare else { return }
        actionError = nil
        isPreparingShare = true
        Task {
            defer { isPreparingShare = false }
            do {
                let localURL = try await resolveLocalVideoURL(for: variant, reportId: reportId)
                let shareURL = VideoPhotoLibrarySaver.prepareShareFileURL(
                    from: localURL,
                    title: variant.title.isEmpty ? state.title : variant.title,
                    themeShortName: variant.visualTheme.shortName
                )
                MeekerHaptics.lightTap()
                onShareVideo(shareURL)
            } catch {
                MeekerHaptics.warning()
                actionError = "Could not share video: \(error.localizedDescription)"
            }
        }
    }

    private func confirmDelete(_ variant: VideoVariant) {
        guard !isDeletingVariant, let reportId = state.reportId else { return }
        pendingDeleteVariant = nil
        isDeletingVariant = true
        Task {
            defer { isDeletingVariant = false }
            await onDeleteVariant(reportId, variant.id)
        }
    }
}

// MARK: - 2. Studio Card Header

private struct VideoStudioHeaderView: View {
    let state: VideoStudioCardState
    let accent: Color
    let onRegenerate: () -> Void

    private var isBusy: Bool { state.isGenerating || state.isStarting }

    private var activeModeForBadge: VideoProductionMode {
        state.activeVariant?.mode ?? state.activeMode
    }

    private var modeBadgeLabel: String {
        activeModeForBadge.headerBadgeLabel
    }

    private var modeBadgeAccent: Color {
        activeModeForBadge.badgeColor(defaultAccent: accent)
    }

    private var subtitleText: String {
        if state.hasCompletedVideo {
            if state.variants.count > 1 {
                return "\(state.variants.count) rendered videos · flip styles, watch fullscreen, or save to Photos"
            }
            if let active = state.activeVariant {
                return "\(active.aspectRatio.shortName) · \(active.narrationFormat.shortName) · \(active.visualTheme.shortName) · tap to watch or add another style"
            }
            return "Narrated MP4 ready · watch fullscreen, save to Photos, or share"
        }
        return "Narrated 16:9 or 9:16 explainer, 2.5D Parallax depth, or hybrid Veo 3.1 video in 20 visual themes."
    }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "film.stack.fill")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(accent)
                .frame(width: 28, height: 28)
                .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 5) {
                    Text(state.variants.count > 1 ? "Video Studio (\(state.variants.count))" : "Video Studio")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if isBusy {
                        HStack(spacing: 4) {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(accent)
                            Text("\(max(4, min(99, state.progress)))%")
                                .font(.caption2.weight(.bold).monospacedDigit())
                        }
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.16), in: Capsule())
                        .foregroundStyle(accent)
                    } else {
                        Text(modeBadgeLabel)
                            .font(.caption2.weight(.bold))
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(modeBadgeAccent.opacity(0.15), in: Capsule())
                            .foregroundStyle(modeBadgeAccent)

                        if state.hasCompletedVideo, let dur = state.formattedDuration {
                            Text(dur)
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.primary.opacity(0.07), in: Capsule())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                Text(subtitleText)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 4)

            if state.hasCompletedVideo && !isBusy {
                Button(action: onRegenerate) {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .padding(4)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Render fresh video in \(state.activeTheme.name)")
            }
        }
    }
}

// MARK: - 3. Live Generation Progress Banner

private struct VideoStudioProgressBanner: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let status: WhitePaperVideoStatus
    let progress: Int
    let stageText: String
    let mode: VideoProductionMode
    let aspectRatio: VideoAspectRatio
    let theme: VisualThemePreset
    let accent: Color

    private static let stagePipeline: [(String, WhitePaperVideoStatus)] = [
        ("Research", .researching),
        ("Script", .scripting),
        ("Scenes", .illustrating),
        ("Audio", .narrating),
        ("MP4", .rendering),
    ]

    private var clampedProgress: Int {
        max(4, min(99, progress))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                PillBadge(
                    mode.studioBadgeLabel,
                    systemImage: mode.iconName,
                    color: mode.badgeColor(defaultAccent: accent)
                )
                PillBadge(
                    aspectRatio.shortName,
                    systemImage: aspectRatio.iconName,
                    color: accent
                )
                PillBadge(
                    theme.shortName,
                    systemImage: "paintpalette.fill",
                    color: Color(meekerHex: theme.accentHex)
                )
                Spacer(minLength: 4)
                Text("\(clampedProgress)%")
                    .font(.caption2.monospacedDigit().weight(.bold))
                    .foregroundStyle(accent)
            }

            ProgressView(value: Double(clampedProgress), total: 100)
                .tint(accent)
                .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: clampedProgress)

            Text(stageText)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(Self.stagePipeline, id: \.0) { label, stage in
                        let isActive = status == stage
                        Text(label)
                            .font(.caption2.weight(isActive ? .bold : .medium))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(isActive ? accent : Color.primary.opacity(0.06), in: Capsule())
                            .foregroundStyle(isActive ? .white : .secondary)
                    }
                }
            }

            Text(mode.progressWaitNote)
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

// MARK: - 4. Active Video Poster Preview Card

private struct VideoPosterPreviewCard: View {
    let reportId: String
    let variant: VideoVariant
    let variantIndex: Int
    let totalCount: Int
    let isLoadingVideo: Bool
    let accent: Color
    let onTapWatch: () -> Void

    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?
    @State private var localThumbData: Data?
    @State private var decodedPosterImage: UIImage?
    @State private var isLoadingThumb = false

    private var theme: VisualThemePreset { variant.visualTheme }

    private var activeThumbData: Data? {
        appModel?.cachedVideoThumbnailData(reportId: reportId, assetId: variant.thumbnailAssetId)
            ?? localThumbData
    }

    private var posterCacheKey: String {
        "vidposter::\(reportId)::\(variant.id)::\(activeThumbData?.count ?? 0)"
    }

    private var taskKey: String {
        "\(reportId)|\(variant.id)|\(variant.thumbnailAssetId ?? "")"
    }

    private var isPortrait: Bool {
        variant.aspectRatio == .portrait
    }

    var body: some View {
        Button(action: onTapWatch) {
            ZStack {
                if isPortrait {
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .fill(Color(meekerHex: theme.darkBgHex).opacity(0.92))
                }

                Color.clear
                    .aspectRatio(CGFloat(variant.aspectRatio.aspectRatio), contentMode: .fit)
                    .frame(maxWidth: isPortrait ? nil : .infinity, maxHeight: isPortrait ? 310 : 215)
                    .overlay {
                        posterMediaSurface
                    }
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: isPortrait ? 11 : 13, style: .continuous))
                    .overlay {
                        playButtonOverlay
                    }
                    .padding(isPortrait ? 6 : 0)
            }
            .frame(maxWidth: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(Color(meekerHex: theme.accentHex).opacity(0.42), lineWidth: 1.1)
            )
            .overlay(alignment: .topLeading) {
                topBadges
            }
            .overlay(alignment: .bottomLeading) {
                bottomLeftBadges
            }
            .overlay(alignment: .bottomTrailing) {
                bottomRightBadges
            }
        }
        .buttonStyle(.plain)
        .disabled(isLoadingVideo)
        .accessibilityLabel(
            "Watch \(variant.title), \(variant.mode.displayName) \(variant.aspectRatio.shortName) video"
        )
        .task(id: taskKey) {
            localThumbData = appModel?.cachedVideoThumbnailData(
                reportId: reportId,
                assetId: variant.thumbnailAssetId
            )
            if activeThumbData == nil {
                await fetchThumbnail()
            }
            if let data = activeThumbData {
                let key = "vidposter::\(reportId)::\(variant.id)::\(data.count)"
                let img = await DecodedImageCache.shared.image(forKey: key, data: data, maxPixelDimension: 1200)
                if !Task.isCancelled {
                    decodedPosterImage = img
                }
            }
        }
    }

    @ViewBuilder
    private var posterMediaSurface: some View {
        let resolvedImage = decodedPosterImage ?? DecodedImageCache.shared.cachedImage(forKey: posterCacheKey)
        if let uiImage = resolvedImage {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .overlay(
                    LinearGradient(
                        colors: [
                            Color.black.opacity(0.28),
                            Color.black.opacity(0.06),
                            Color.black.opacity(0.42),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
        } else {
            ZStack {
                LinearGradient(
                    colors: [
                        Color(meekerHex: theme.darkBgHex),
                        Color(meekerHex: theme.canvasBgHex).opacity(theme.isDark ? 0.95 : 0.72),
                        Color(meekerHex: theme.accentHex).opacity(0.55),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                VStack(spacing: 6) {
                    if isLoadingThumb {
                        ProgressView()
                            .controlSize(.small)
                            .tint(.white.opacity(0.8))
                            .padding(.top, 52)
                    } else {
                        Text(variant.title)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white.opacity(0.9))
                            .multilineTextAlignment(.center)
                            .lineLimit(2)
                            .padding(.horizontal, 18)
                            .padding(.top, 64)
                    }
                }
            }
        }
    }

    private var playButtonOverlay: some View {
        ZStack {
            Circle()
                .fill(.ultraThinMaterial)
                .frame(width: 58, height: 58)
                .overlay(
                    Circle()
                        .stroke(Color.white.opacity(0.65), lineWidth: 1.5)
                )
                .shadow(color: Color.black.opacity(0.32), radius: 10, y: 4)

            if isLoadingVideo {
                ProgressView()
                    .tint(.white)
            } else {
                Image(systemName: "play.fill")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(.white)
                    .offset(x: 2)
            }
        }
    }

    private var topBadges: some View {
        HStack(spacing: 5) {
            HStack(spacing: 4) {
                VideoThemeTriSwatch(theme: theme, dotSize: 7.5)
                Text(theme.shortName)
                    .font(.caption2.weight(.bold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4.5)
            .background(.ultraThinMaterial, in: Capsule())

            if variant.mode == .parallax {
                HStack(spacing: 3.5) {
                    Image(systemName: variant.mode.iconName)
                        .font(.caption2.weight(.bold))
                    Text(variant.mode.studioBadgeLabel)
                        .font(.caption2.weight(.bold))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(VideoStudioCardView.parallaxAccent.opacity(0.90), in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color.white.opacity(0.28), lineWidth: 0.8)
                )
                .foregroundStyle(.white)
            } else {
                HStack(spacing: 3) {
                    Image(systemName: variant.mode.iconName)
                        .font(.caption2.weight(.bold))
                    Text(variant.mode.studioBadgeLabel)
                        .font(.caption2.weight(.bold))
                }
                .padding(.horizontal, 7.5)
                .padding(.vertical, 4.5)
                .background(.ultraThinMaterial, in: Capsule())
            }
        }
        .foregroundStyle(.primary)
        .padding(8)
    }

    private var bottomLeftBadges: some View {
        HStack(spacing: 5) {
            HStack(spacing: 3) {
                Image(systemName: variant.aspectRatio.iconName)
                    .font(.caption2.weight(.bold))
                Text(variant.aspectRatio.shortName)
                    .font(.caption2.weight(.bold).monospacedDigit())
            }
            .padding(.horizontal, 7.5)
            .padding(.vertical, 4)
            .background(.ultraThinMaterial, in: Capsule())

            HStack(spacing: 3) {
                Image(systemName: "captions.bubble.fill")
                    .font(.caption2.weight(.bold))
                Text(variant.burnCaptions ? "Burned CC" : "CC")
                    .font(.caption2.weight(.bold))
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 4)
            .background(.ultraThinMaterial, in: Capsule())
        }
        .foregroundStyle(.primary)
        .padding(8)
    }

    private var bottomRightBadges: some View {
        HStack(spacing: 5) {
            if totalCount > 1 {
                Text("\(variantIndex + 1)/\(totalCount)")
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            if let duration = variant.formattedDuration {
                Text(duration)
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.black.opacity(0.72), in: Capsule())
                    .foregroundStyle(.white)
            }
        }
        .foregroundStyle(.primary)
        .padding(8)
    }

    @MainActor
    private func fetchThumbnail() async {
        guard !isLoadingThumb, let appModel else { return }
        isLoadingThumb = true
        defer { isLoadingThumb = false }
        if let fetched = try? await appModel.loadVideoThumbnailData(
            reportId: reportId,
            assetId: variant.thumbnailAssetId,
            forceRefresh: false
        ) {
            localThumbData = fetched
        }
    }
}

// MARK: - 5. Active Video Action Bar

private struct VideoActiveActionBar: View {
    let variant: VideoVariant
    let fallbackDriveUrl: String?
    let isLoadingPlay: Bool
    let isSavingToPhotos: Bool
    let isPreparingShare: Bool
    let isSavedToPhotos: Bool
    let isDeletingVariant: Bool
    let isGenerating: Bool
    let accent: Color
    let onWatch: () -> Void
    let onSaveToPhotos: () -> Void
    let onShare: () -> Void
    let onRenderAnotherStyle: () -> Void
    let onRefine: (() -> Void)?
    let onRequestDelete: () -> Void

    private var driveURL: URL? {
        ExternalWebURL.validated(variant.driveUrl) ?? ExternalWebURL.validated(fallbackDriveUrl)
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button(action: onWatch) {
                    HStack(spacing: 5) {
                        if isLoadingPlay {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.white)
                        } else {
                            Image(systemName: "play.fill")
                        }
                        Text(isLoadingPlay ? "Loading..." : "Watch")
                            .lineLimit(1)
                    }
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9.5)
                    .background(accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(isLoadingPlay)
                .accessibilityLabel("Watch active video fullscreen")

                Button(action: onSaveToPhotos) {
                    HStack(spacing: 5) {
                        if isSavingToPhotos {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(accent)
                        } else {
                            Image(systemName: isSavedToPhotos ? "checkmark.circle.fill" : "square.and.arrow.down")
                        }
                        Text(isSavedToPhotos ? "Saved" : "Save to Photos")
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9.5)
                    .background(
                        (isSavedToPhotos ? MeekerTheme.sage : accent).opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
                    .foregroundStyle(isSavedToPhotos ? MeekerTheme.sage : accent)
                }
                .buttonStyle(.plain)
                .disabled(isSavingToPhotos)
                .accessibilityLabel("Save active video to Apple Photos")

                Button(action: onShare) {
                    HStack(spacing: 4) {
                        if isPreparingShare {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(accent)
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                        Text("Share")
                            .lineLimit(1)
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9.5)
                    .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
                .disabled(isPreparingShare)
                .accessibilityLabel("Share active MP4 video")
            }

            HStack(spacing: 8) {
                if let onRefine {
                    Button(action: onRefine) {
                        Label("Refine", systemImage: "wand.and.stars")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 8.5)
                            .background(MeekerTheme.amber.opacity(0.15), in: Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(MeekerTheme.amber.opacity(0.32), lineWidth: 1)
                            )
                            .foregroundStyle(MeekerTheme.amber)
                    }
                    .buttonStyle(.plain)
                    .disabled(isGenerating)
                    .accessibilityLabel("Refine active video with instructions")
                }

                Button(action: onRenderAnotherStyle) {
                    Label(onRefine != nil && driveURL != nil ? "+ Style" : "+ Render Style", systemImage: "paintpalette.fill")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.84)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8.5)
                        .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
                .disabled(isGenerating)
                .accessibilityLabel("Render another visual theme variant")

                if let driveURL {
                    Link(destination: driveURL) {
                        Label("Drive", systemImage: "folder.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8.5)
                            .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .foregroundStyle(accent)
                    }
                    .accessibilityLabel("Open video in Google Drive")
                }

                Button(action: onRequestDelete) {
                    Group {
                        if isDeletingVariant {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(MeekerTheme.coral)
                        } else {
                            Image(systemName: "trash")
                                .font(.caption.weight(.semibold))
                        }
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 8.5)
                    .background(MeekerTheme.coral.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .foregroundStyle(MeekerTheme.coral)
                }
                .buttonStyle(.plain)
                .disabled(isDeletingVariant)
                .accessibilityLabel("Delete \(variant.visualTheme.shortName) video variant")
            }
        }
    }
}

// MARK: - 6. Rendered Videos Variant Filmstrip

private struct VideoVariantFilmstripView: View {
    let reportId: String
    let variants: [VideoVariant]
    let selectedVariantId: String
    let isGenerating: Bool
    let accent: Color
    let onSelectVariant: (String) -> Void
    let onWatchVariant: (VideoVariant) -> Void
    var onRefineVariant: ((VideoVariant) -> Void)? = nil
    let onRequestDelete: (VideoVariant) -> Void
    let onAddAnotherStyle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Label("RENDERED VIDEOS (\(variants.count))", systemImage: "film.stack")
                    .font(.caption2.weight(.bold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(variants.count > 1 ? "Tap to switch · Hold for options" : "Compare multiple styles")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(variants) { variant in
                        let isSelected = variant.id == selectedVariantId
                        Button {
                            onSelectVariant(variant.id)
                        } label: {
                            VideoVariantThumb(
                                reportId: reportId,
                                variant: variant,
                                isSelected: isSelected,
                                accent: accent
                            )
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                onWatchVariant(variant)
                            } label: {
                                Label("Watch Video", systemImage: "play.fill")
                            }
                            if let onRefineVariant {
                                Button {
                                    onRefineVariant(variant)
                                } label: {
                                    Label("Refine Video...", systemImage: "wand.and.stars")
                                }
                            }
                            Button(role: .destructive) {
                                onRequestDelete(variant)
                            } label: {
                                Label("Delete Variant", systemImage: "trash")
                            }
                        }
                        .accessibilityLabel(
                            "\(variant.visualTheme.name) \(variant.mode.shortName) \(variant.aspectRatio.shortName)\(isSelected ? ", selected" : "")"
                        )
                    }

                    Button(action: onAddAnotherStyle) {
                        addStyleTile
                    }
                    .buttonStyle(.plain)
                    .disabled(isGenerating)
                    .accessibilityLabel("Render video in another style")
                }
                .padding(.vertical, 3)
                .padding(.horizontal, 2)
            }
        }
    }

    private var addStyleTile: some View {
        VStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(accent.opacity(0.06))
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        accent.opacity(0.55),
                        style: StrokeStyle(lineWidth: 1.4, dash: [5, 4])
                    )
                VStack(spacing: 4) {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
                        .foregroundStyle(accent)
                    Text("Another\nStyle")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(accent)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
                .padding(5)
            }
            .frame(width: 82, height: 64)

            Text("+ Render")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(accent)
                .lineLimit(1)
            Text("20 styles")
                .font(.caption2.weight(.medium))
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .opacity(isGenerating ? 0.5 : 1.0)
    }
}

private struct VideoVariantThumb: View {
    let reportId: String
    let variant: VideoVariant
    let isSelected: Bool
    let accent: Color

    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?
    @State private var localThumbData: Data?
    @State private var decodedThumbImage: UIImage?
    @State private var isLoading = false

    private var theme: VisualThemePreset { variant.visualTheme }

    private var thumbSize: CGSize {
        variant.aspectRatio == .portrait
            ? CGSize(width: 64, height: 92)
            : CGSize(width: 104, height: 64)
    }

    private var thumbData: Data? {
        appModel?.cachedVideoThumbnailData(reportId: reportId, assetId: variant.thumbnailAssetId)
            ?? localThumbData
    }

    private var thumbCacheKey: String {
        "vidthumb::\(reportId)::\(variant.id)::\(thumbData?.count ?? 0)"
    }

    var body: some View {
        let resolvedThumb = decodedThumbImage ?? DecodedImageCache.shared.cachedImage(forKey: thumbCacheKey)
        VStack(spacing: 5) {
            ZStack {
                Group {
                    if let uiImage = resolvedThumb {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            LinearGradient(
                                colors: [
                                    Color(meekerHex: theme.darkBgHex),
                                    Color(meekerHex: theme.accentHex).opacity(0.65),
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            if isLoading {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                            } else {
                                Image(systemName: "play.fill")
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.85))
                            }
                        }
                    }
                }
                .frame(width: thumbSize.width, height: thumbSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topLeading) {
                    VideoVariantModeThumbBadge(mode: variant.mode)
                        .padding(4)
                }
                .overlay(alignment: .topTrailing) {
                    if isSelected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white, accent)
                            .padding(4)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if let dur = variant.formattedDuration {
                        Text(dur)
                            .font(.caption2.weight(.bold).monospacedDigit())
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1.5)
                            .background(Color.black.opacity(0.72), in: Capsule())
                            .foregroundStyle(.white)
                            .padding(4)
                    }
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(
                            isSelected ? accent : Color.primary.opacity(0.14),
                            lineWidth: isSelected ? 2.4 : 1
                        )
                )
                .shadow(
                    color: isSelected ? accent.opacity(0.28) : Color.black.opacity(0.06),
                    radius: isSelected ? 5 : 2,
                    y: 1
                )
            }

            HStack(spacing: 3.5) {
                VideoThemePaletteDot(theme: theme, size: 8)
                Text(theme.shortName)
                    .font(.caption2.weight(isSelected ? .bold : .semibold))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: thumbSize.width + 6)

            Text(variant.aspectRatio.shortName)
                .font(.caption2.weight(.semibold).monospacedDigit())
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(
                    isSelected ? accent.opacity(0.16) : Color.primary.opacity(0.06),
                    in: Capsule()
                )
                .foregroundStyle(isSelected ? accent : .secondary)
        }
        .task(id: "\(reportId)|\(variant.id)|\(variant.thumbnailAssetId ?? "")") {
            if thumbData == nil, let appModel, !isLoading {
                isLoading = true
                defer { isLoading = false }
                if let fetched = try? await appModel.loadVideoThumbnailData(
                    reportId: reportId,
                    assetId: variant.thumbnailAssetId,
                    forceRefresh: false
                ) {
                    localThumbData = fetched
                }
            }
            if let data = thumbData {
                let key = "vidthumb::\(reportId)::\(variant.id)::\(data.count)"
                let img = await DecodedImageCache.shared.image(forKey: key, data: data, maxPixelDimension: 320)
                if !Task.isCancelled {
                    decodedThumbImage = img
                }
            }
        }
    }
}

private struct VideoVariantModeThumbBadge: View {
    let mode: VideoProductionMode

    var body: some View {
        if mode == .parallax {
            HStack(spacing: 2.5) {
                Image(systemName: mode.iconName)
                    .font(.caption2.weight(.bold))
                Text(mode.filmstripBadgeLabel)
                    .font(.caption2.weight(.bold))
            }
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(VideoStudioCardView.parallaxAccent.opacity(0.92), in: Capsule())
            .overlay(
                Capsule()
                    .stroke(Color.white.opacity(0.30), lineWidth: 0.7)
            )
            .foregroundStyle(.white)
        } else {
            Text(mode.filmstripBadgeLabel)
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .background(Color.black.opacity(0.68), in: Capsule())
                .foregroundStyle(.white)
        }
    }
}

// MARK: - 7. Video Studio Config Controls & Primary CTA

private struct VideoProductionModeSelector: View {
    let modeBinding: Binding<VideoProductionMode>
    let mode: VideoProductionMode
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Picker("Video Production Mode", selection: modeBinding) {
                Text("Explainer").tag(VideoProductionMode.explainer)
                Text("2.5D Parallax").tag(VideoProductionMode.parallax)
                Text("Cinematic").tag(VideoProductionMode.cinematic)
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Choose video production mode")

            HStack(alignment: .top, spacing: 5) {
                if mode != .explainer {
                    Image(systemName: mode.iconName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(mode.badgeColor(defaultAccent: accent))
                        .padding(.top, 1.5)
                }
                Text(mode.helperDescription)
                    .font(.caption2.weight(mode == .explainer ? .regular : .medium))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct VideoStudioConfigBar: View {
    let mode: VideoProductionMode
    let aspectRatio: VideoAspectRatio
    let narrationFormat: VideoNarrationFormat
    let burnCaptions: Bool
    let theme: VisualThemePreset
    let hasExistingVideo: Bool
    let isDisabled: Bool
    let isStarting: Bool
    let errorText: String?
    let accent: Color
    let onSelectMode: (VideoProductionMode) -> Void
    let onSelectAspectRatio: (VideoAspectRatio) -> Void
    let onSelectNarrationFormat: (VideoNarrationFormat) -> Void
    let onToggleBurnCaptions: (Bool) -> Void
    let onOpenThemePicker: () -> Void
    let onSubmitRender: () -> Void

    private var modeBinding: Binding<VideoProductionMode> {
        Binding(
            get: { mode },
            set: { newValue in
                MeekerHaptics.lightTap()
                onSelectMode(newValue)
            }
        )
    }

    private var burnCaptionsBinding: Binding<Bool> {
        Binding(
            get: { burnCaptions },
            set: { newValue in
                MeekerHaptics.lightTap()
                onToggleBurnCaptions(newValue)
            }
        )
    }

    private var ctaAccent: Color {
        mode.badgeColor(defaultAccent: accent)
    }

    private var ctaTitle: String {
        if isStarting {
            return "Starting Video Studio..."
        }
        if hasExistingVideo {
            return "Render \(mode.shortName) in \(theme.shortName)"
        }
        return "Generate Video in \(theme.shortName)"
    }

    var body: some View {
        let content = VStack(alignment: .leading, spacing: 9) {
            if hasExistingVideo {
                HStack(spacing: 6) {
                    Text("STYLE & NEW RENDER")
                        .font(.caption2.weight(.bold))
                        .tracking(0.8)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("Adds new variant")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.12), in: Capsule())
                        .foregroundStyle(accent)
                }
            }

            // 1. Production Mode Segmented Picker
            VideoProductionModeSelector(
                modeBinding: modeBinding,
                mode: mode,
                accent: accent
            )

            // 2. Aspect Ratio Pills
            VideoAspectRatioPills(
                selected: aspectRatio,
                accent: accent,
                onSelect: onSelectAspectRatio
            )

            // 3. Narration Format Pills
            VideoNarrationPills(
                selected: narrationFormat,
                accent: accent,
                onSelect: onSelectNarrationFormat
            )

            // 4. Visual Theme Swatch Chip
            VisualThemeSwatchChip(
                theme: theme,
                labelPrefix: hasExistingVideo ? "Next Style" : "Theme",
                compact: false,
                action: onOpenThemePicker
            )

            // 5. Burn-in Captions Toggle
            Toggle(isOn: burnCaptionsBinding) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("Burn-in Captions")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("Off = clean video with toggleable CC track built in")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(accent)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

            // 6. Primary Generate CTA
            Button(action: onSubmitRender) {
                HStack(spacing: 7) {
                    if isStarting {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.white)
                    } else {
                        VideoThemePaletteDot(theme: theme, size: 12)
                        Image(systemName: mode == .explainer ? "film.stack.fill" : mode.iconName)
                            .font(.caption.weight(.bold))
                    }
                    Text(ctaTitle)
                        .lineLimit(1)
                        .minimumScaleFactor(0.84)
                    if !isStarting {
                        Text("· \(aspectRatio.shortName)")
                            .font(.caption2.weight(.semibold))
                            .opacity(0.86)
                    }
                }
                .font(.caption.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(ctaAccent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(isDisabled)
            .opacity(isDisabled ? 0.65 : 1.0)
            .accessibilityLabel("\(ctaTitle), \(aspectRatio.displayName), \(narrationFormat.displayName)")

            if let err = errorText, !err.isEmpty {
                Label(err, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(MeekerTheme.coral)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }

        if hasExistingVideo {
            content
                .padding(10)
                .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(accent.opacity(0.18), lineWidth: 1)
                )
        } else {
            content
        }
    }
}

private struct VideoAspectRatioPills: View {
    let selected: VideoAspectRatio
    let accent: Color
    let onSelect: (VideoAspectRatio) -> Void

    var body: some View {
        HStack(spacing: 7) {
            pillButton(for: .landscape, label: "16:9 Landscape")
            pillButton(for: .portrait, label: "9:16 Portrait")
        }
    }

    private func pillButton(for ratio: VideoAspectRatio, label: String) -> some View {
        let isSelected = selected == ratio
        return Button {
            MeekerHaptics.lightTap()
            onSelect(ratio)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: ratio.iconName)
                    .font(.caption2.weight(.bold))
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.84)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .background(
                isSelected ? accent.opacity(0.16) : Color.primary.opacity(0.045),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(isSelected ? accent.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: 1)
            )
            .foregroundStyle(isSelected ? accent : .secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(label)\(isSelected ? ", selected" : "")")
    }
}

private struct VideoNarrationPills: View {
    let selected: VideoNarrationFormat
    let accent: Color
    let onSelect: (VideoNarrationFormat) -> Void

    var body: some View {
        HStack(spacing: 7) {
            pillButton(for: .twoHost, label: "2-Host")
            pillButton(for: .narrator, label: "Narrator")
        }
    }

    private func pillButton(for format: VideoNarrationFormat, label: String) -> some View {
        let isSelected = selected == format
        return Button {
            MeekerHaptics.lightTap()
            onSelect(format)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: format.iconName)
                    .font(.caption2.weight(.bold))
                Text(label)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .background(
                isSelected ? accent.opacity(0.16) : Color.primary.opacity(0.045),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(isSelected ? accent.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: 1)
            )
            .foregroundStyle(isSelected ? accent : .secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(format.displayName)\(isSelected ? ", selected" : "")")
    }
}

// MARK: - 8. Fullscreen Native AVKit Video Player Sheet

@MainActor
@Observable
private final class VideoPlaybackObserver {
    var currentTime: Double = 0
    @ObservationIgnored nonisolated(unsafe) private var timeObserverToken: Any?
    @ObservationIgnored nonisolated(unsafe) private weak var observedPlayer: AVPlayer?

    deinit {
        if let token = timeObserverToken, let player = observedPlayer {
            player.removeTimeObserver(token)
        }
    }

    func attach(to player: AVPlayer) {
        detach()
        observedPlayer = player
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserverToken = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            let secs = CMTimeGetSeconds(time)
            guard secs.isFinite else { return }
            Task { @MainActor [weak self] in
                self?.currentTime = max(0, secs)
            }
        }
    }

    func detach() {
        if let token = timeObserverToken, let player = observedPlayer {
            player.removeTimeObserver(token)
        }
        timeObserverToken = nil
        observedPlayer = nil
    }
}

struct MeekerVideoPlayerSheet: View {
    let presentation: VideoPlayerPresentation

    @Environment(\.dismiss) private var dismiss
    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?

    @State private var player: AVPlayer?
    @State private var playbackObserver = VideoPlaybackObserver()
    @State private var isSavingToPhotos = false
    @State private var savedToPhotos = false
    @State private var statusError: String?
    @State private var shareURL: URL?

    private var hasChapters: Bool {
        !presentation.chapters.isEmpty
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                VideoPlayerTopBar(
                    title: presentation.title,
                    subtitle: presentation.subtitle,
                    mode: presentation.mode,
                    isSavingToPhotos: isSavingToPhotos,
                    savedToPhotos: savedToPhotos,
                    onSaveToPhotos: saveToPhotos,
                    onShare: shareVideo,
                    onDone: closePlayer
                )

                if let statusError, !statusError.isEmpty {
                    Label(statusError, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color(red: 1.0, green: 0.56, blue: 0.54))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.black.opacity(0.85))
                }

                if let player {
                    if hasChapters {
                        VideoPlayer(player: player)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        VideoPlayer(player: player)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .ignoresSafeArea(edges: .bottom)
                    }
                } else {
                    VStack(spacing: 10) {
                        ProgressView()
                            .tint(.white)
                        Text("Preparing video player...")
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if hasChapters {
                    VideoPlayerChapterStrip(
                        chapters: presentation.chapters,
                        currentTime: playbackObserver.currentTime,
                        onSelectChapter: seekToChapter
                    )
                }
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if player == nil {
                configureAndStartPlayback()
            }
        }
        .onDisappear {
            teardownPlayer()
        }
        .sheet(item: Binding(
            get: { shareURL.map { IdentifiableURL(url: $0) } },
            set: { if $0 == nil { shareURL = nil } }
        )) { wrapped in
            PDFActivityShareSheet(url: wrapped.url)
                .presentationDetents([.medium, .large])
        }
    }

    private func configureAndStartPlayback() {
        AudioBriefPlayer.shared.stop()
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .moviePlayback, options: [])
            try session.setActive(true)
        } catch {
            // Best-effort playback audio session configuration.
        }
        let item = AVPlayerItem(url: presentation.url)
        let avPlayer = AVPlayer(playerItem: item)
        avPlayer.allowsExternalPlayback = true
        player = avPlayer
        if hasChapters {
            playbackObserver.attach(to: avPlayer)
        }
        avPlayer.play()
    }

    private func teardownPlayer() {
        playbackObserver.detach()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    private func seekToChapter(_ chapter: VideoChapter) {
        let clamped = max(0, chapter.startSeconds)
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        playbackObserver.currentTime = clamped
        player?.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        MeekerHaptics.lightTap()
    }

    private func closePlayer() {
        teardownPlayer()
        dismiss()
    }

    private func saveToPhotos() {
        guard !isSavingToPhotos else { return }
        statusError = nil
        isSavingToPhotos = true
        Task {
            defer { isSavingToPhotos = false }
            do {
                try await VideoPhotoLibrarySaver.saveToPhotos(fileURL: presentation.url)
                MeekerHaptics.actionApproved()
                savedToPhotos = true
                appModel?.showToast("Saved video to Photos!")
                Task {
                    try? await Task.sleep(for: .seconds(2.4))
                    savedToPhotos = false
                }
            } catch {
                MeekerHaptics.warning()
                statusError = error.localizedDescription
            }
        }
    }

    private func shareVideo() {
        MeekerHaptics.lightTap()
        shareURL = VideoPhotoLibrarySaver.prepareShareFileURL(
            from: presentation.url,
            title: presentation.title
        )
    }
}

private struct VideoPlayerChapterStrip: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let chapters: [VideoChapter]
    let currentTime: Double
    let onSelectChapter: (VideoChapter) -> Void

    private var activeChapter: VideoChapter? {
        for (idx, chapter) in chapters.enumerated() {
            if isActive(chapter, index: idx) {
                return chapter
            }
        }
        return nil
    }

    private func isActive(_ chapter: VideoChapter, index: Int) -> Bool {
        if currentTime >= chapter.startSeconds && currentTime < chapter.endSeconds {
            return true
        }
        if index == chapters.count - 1 && chapter.endSeconds <= chapter.startSeconds && currentTime >= chapter.startSeconds {
            return true
        }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Label("CHAPTERS (\(chapters.count))", systemImage: "list.bullet.rectangle")
                    .font(.caption2.weight(.bold))
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.62))
                Spacer(minLength: 6)
                if let active = activeChapter {
                    Text("\(active.formattedStart) · \(active.title)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(MeekerTheme.warmGold)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 14)

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(chapters.enumerated()), id: \.element.id) { idx, chapter in
                            let active = isActive(chapter, index: idx)
                            Button {
                                onSelectChapter(chapter)
                            } label: {
                                HStack(spacing: 6) {
                                    Text(chapter.formattedStart)
                                        .font(.caption2.weight(.bold).monospacedDigit())
                                        .padding(.horizontal, 5.5)
                                        .padding(.vertical, 2)
                                        .background(
                                            active ? Color.black.opacity(0.24) : Color.white.opacity(0.12),
                                            in: Capsule()
                                        )
                                        .foregroundStyle(active ? .white : MeekerTheme.warmGold)

                                    Text(chapter.title)
                                        .font(.caption2.weight(active ? .bold : .semibold))
                                        .lineLimit(1)
                                        .foregroundStyle(active ? .white : .white.opacity(0.85))
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 7)
                                .background(
                                    active ? MeekerTheme.amber : Color.white.opacity(0.11),
                                    in: Capsule()
                                )
                                .overlay(
                                    Capsule()
                                        .stroke(
                                            active ? MeekerTheme.warmGold.opacity(0.85) : Color.white.opacity(0.14),
                                            lineWidth: active ? 1.2 : 0.8
                                        )
                                )
                            }
                            .buttonStyle(.plain)
                            .id(chapter.id)
                            .accessibilityLabel("Jump to chapter \(chapter.title) at \(chapter.formattedStart)\(active ? ", playing" : "")")
                        }
                    }
                    .padding(.horizontal, 14)
                }
                .onChange(of: activeChapter?.id) { _, newId in
                    guard let newId else { return }
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.25)) {
                        proxy.scrollTo(newId, anchor: .center)
                    }
                }
            }
        }
        .padding(.top, 9)
        .padding(.bottom, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.88))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(Color.white.opacity(0.12))
                .frame(height: 0.5)
        }
    }
}

private struct VideoPlayerTopBar: View {
    let title: String
    let subtitle: String
    let mode: VideoProductionMode?
    let isSavingToPhotos: Bool
    let savedToPhotos: Bool
    let onSaveToPhotos: () -> Void
    let onShare: () -> Void
    let onDone: () -> Void

    private var resolvedMode: VideoProductionMode? {
        if let mode { return mode }
        if subtitle.localizedCaseInsensitiveContains("parallax") {
            return .parallax
        }
        if subtitle.localizedCaseInsensitiveContains("veo") {
            return .cinematic
        }
        return nil
    }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    if let resolvedMode {
                        VideoPlayerModeBadge(mode: resolvedMode)
                    }
                }
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 6)

            Button(action: onSaveToPhotos) {
                HStack(spacing: 4) {
                    if isSavingToPhotos {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(.white)
                    } else {
                        Image(systemName: savedToPhotos ? "checkmark.circle.fill" : "square.and.arrow.down")
                            .font(.caption.weight(.semibold))
                    }
                    Text(savedToPhotos ? "Saved" : "Photos")
                        .font(.caption2.weight(.bold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    savedToPhotos ? MeekerTheme.sage.opacity(0.38) : Color.white.opacity(0.16),
                    in: Capsule()
                )
                .foregroundStyle(savedToPhotos ? Color(red: 0.48, green: 0.92, blue: 0.72) : .white)
            }
            .buttonStyle(.plain)
            .disabled(isSavingToPhotos)
            .accessibilityLabel("Save video to Apple Photos")

            Button(action: onShare) {
                Image(systemName: "square.and.arrow.up")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.16), in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Share video")

            Button(action: onDone) {
                Text("Done")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Color.white.opacity(0.18), in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close fullscreen video player")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Color.black.opacity(0.82))
    }
}

private struct VideoPlayerModeBadge: View {
    let mode: VideoProductionMode

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: mode.iconName)
                .font(.caption2.weight(.bold))
            Text(mode.studioBadgeLabel)
                .font(.caption2.weight(.bold))
                .lineLimit(1)
        }
        .padding(.horizontal, 6.5)
        .padding(.vertical, 2.5)
        .background(
            mode == .parallax
                ? VideoStudioCardView.parallaxAccent.opacity(0.92)
                : Color.white.opacity(0.16),
            in: Capsule()
        )
        .overlay(
            Capsule()
                .stroke(
                    mode == .parallax ? Color.white.opacity(0.32) : Color.white.opacity(0.16),
                    lineWidth: 0.7
                )
        )
        .foregroundStyle(.white)
        .fixedSize(horizontal: true, vertical: false)
    }
}

// MARK: - 9. In-Place Video Refine Sheet (Standalone, Lightweight Stack Frame)

struct VideoRefinementRequest: Sendable {
    let instructions: String
    let mode: VideoProductionMode?
    let narrationFormat: VideoNarrationFormat?
    let burnCaptions: Bool?
    let createNewVariant: Bool
}

private enum RefineVideoModeChoice: String, CaseIterable, Identifiable {
    case keep
    case explainer
    case parallax
    case cinematic

    var id: String { rawValue }

    var label: String {
        switch self {
        case .keep: return "Keep Current"
        case .explainer: return "Explainer"
        case .parallax: return "2.5D Parallax"
        case .cinematic: return "Cinematic"
        }
    }

    var iconName: String {
        switch self {
        case .keep: return "checkmark.circle"
        case .explainer: return VideoProductionMode.explainer.iconName
        case .parallax: return VideoProductionMode.parallax.iconName
        case .cinematic: return VideoProductionMode.cinematic.iconName
        }
    }

    var modeOverride: VideoProductionMode? {
        switch self {
        case .keep: return nil
        case .explainer: return .explainer
        case .parallax: return .parallax
        case .cinematic: return .cinematic
        }
    }
}

private enum RefineVideoCaptionsChoice: String, CaseIterable, Identifiable {
    case keep
    case off
    case on

    var id: String { rawValue }

    var label: String {
        switch self {
        case .keep: return "Keep"
        case .off: return "Off"
        case .on: return "On"
        }
    }

    var burnOverride: Bool? {
        switch self {
        case .keep: return nil
        case .off: return false
        case .on: return true
        }
    }
}

struct RefineVideoSheet: View {
    let videoTitle: String
    let currentMode: VideoProductionMode
    let currentTheme: VisualThemePreset
    let currentAspectRatio: VideoAspectRatio
    let onSubmit: (VideoRefinementRequest) async throws -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var instructions: String = ""
    @State private var modeChoice: RefineVideoModeChoice = .keep
    @State private var captionsChoice: RefineVideoCaptionsChoice = .keep
    @State private var saveAsNewVariant: Bool = true
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    private static let presetChips: [String] = [
        "Tighten pacing & punchier hook",
        "Switch to 2.5D Parallax depth",
        "Switch to Cinematic Veo 3.1",
        "Switch to single narrator",
        "Burn in captions",
        "Emphasize key numbers",
    ]

    private var accent: Color { VideoStudioCardView.videoAccent }

    private var canSubmit: Bool {
        !isSubmitting && instructions.trimmingCharacters(in: .whitespacesAndNewlines).count >= 3
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    RefineVideoTargetBadgeCard(
                        title: videoTitle,
                        mode: currentMode,
                        theme: currentTheme,
                        aspectRatio: currentAspectRatio,
                        accent: accent
                    )

                    RefineVideoPresetChipsSection(
                        presets: Self.presetChips,
                        accent: accent,
                        onTapPreset: applyPreset
                    )

                    RefineVideoInstructionsCard(
                        instructions: $instructions,
                        accent: accent
                    )

                    RefineVideoOverridesCard(
                        modeChoice: $modeChoice,
                        captionsChoice: $captionsChoice,
                        saveAsNewVariant: $saveAsNewVariant,
                        accent: accent
                    )

                    if let errorMessage, !errorMessage.isEmpty {
                        Label(errorMessage, systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(MeekerTheme.coral)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button(action: submit) {
                        HStack(spacing: 8) {
                            if isSubmitting {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                            } else {
                                Image(systemName: "wand.and.stars")
                                    .font(.subheadline.weight(.bold))
                            }
                            Text(isSubmitting ? "Refining Video..." : "Refine Video")
                        }
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12.5)
                        .background(
                            canSubmit ? accent : Color.secondary.opacity(0.32),
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSubmit)
                }
                .padding(16)
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle("Refine Video")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(isSubmitting)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(isSubmitting)
                }
            }
        }
    }

    private func applyPreset(_ chip: String) {
        MeekerHaptics.lightTap()
        let trimmed = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            instructions = chip
        } else if !trimmed.localizedCaseInsensitiveContains(chip) {
            instructions = "\(trimmed); \(chip.lowercased())"
        }
        if chip.localizedCaseInsensitiveContains("Parallax") && modeChoice == .keep {
            modeChoice = .parallax
        }
        if chip.localizedCaseInsensitiveContains("Cinematic") && modeChoice == .keep {
            modeChoice = .cinematic
        }
        if chip.localizedCaseInsensitiveContains("Burn in captions") && captionsChoice == .keep {
            captionsChoice = .on
        }
    }

    private func submit() {
        let clean = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard clean.count >= 3, !isSubmitting else { return }
        isSubmitting = true
        errorMessage = nil
        let lower = clean.lowercased()
        let inferredNarration: VideoNarrationFormat?
        if lower.contains("single narrator") || lower.contains("solo narrator") {
            inferredNarration = .narrator
        } else if lower.contains("two host") || lower.contains("two-host") || lower.contains("2-host") {
            inferredNarration = .twoHost
        } else {
            inferredNarration = nil
        }
        let request = VideoRefinementRequest(
            instructions: clean,
            mode: modeChoice.modeOverride,
            narrationFormat: inferredNarration,
            burnCaptions: captionsChoice.burnOverride,
            createNewVariant: saveAsNewVariant
        )
        Task {
            defer { isSubmitting = false }
            do {
                try await onSubmit(request)
                MeekerHaptics.actionApproved()
                dismiss()
            } catch {
                MeekerHaptics.warning()
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct RefineVideoTargetBadgeCard: View {
    let title: String
    let mode: VideoProductionMode
    let theme: VisualThemePreset
    let aspectRatio: VideoAspectRatio
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(2)

            HStack(spacing: 6) {
                PillBadge(
                    mode.studioBadgeLabel,
                    systemImage: mode.iconName,
                    color: mode.badgeColor(defaultAccent: accent)
                )
                PillBadge(
                    aspectRatio.shortName,
                    systemImage: aspectRatio.iconName,
                    color: accent
                )
                HStack(spacing: 4) {
                    VideoThemePaletteDot(theme: theme, size: 9)
                    Text(theme.shortName)
                        .font(.caption2.weight(.semibold))
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(Color.primary.opacity(0.07), in: Capsule())
                .foregroundStyle(.primary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(accent.opacity(0.24), lineWidth: 1)
        )
    }
}

private struct RefineVideoPresetChipsSection: View {
    let presets: [String]
    let accent: Color
    let onTapPreset: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text("Quick refinements")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(presets, id: \.self) { chip in
                        Button {
                            onTapPreset(chip)
                        } label: {
                            Text(chip)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 11)
                                .padding(.vertical, 7)
                                .background(accent.opacity(0.12), in: Capsule())
                                .overlay(
                                    Capsule()
                                        .stroke(accent.opacity(0.26), lineWidth: 1)
                                )
                                .foregroundStyle(accent)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

private struct RefineVideoInstructionsCard: View {
    @Binding var instructions: String
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Refinement instructions")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            TextField(
                "e.g., Tighten the intro hook, add stronger data visuals, and keep narration punchier...",
                text: $instructions,
                axis: .vertical
            )
            .meekerPaste()
            .font(.subheadline)
            .lineLimit(3...6)
            .padding(12)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(accent.opacity(0.32), lineWidth: 1)
            )
        }
    }
}

private struct RefineVideoOverridesCard: View {
    @Binding var modeChoice: RefineVideoModeChoice
    @Binding var captionsChoice: RefineVideoCaptionsChoice
    @Binding var saveAsNewVariant: Bool
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Production Mode")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                RefineVideoModeSelectorGrid(
                    modeChoice: $modeChoice,
                    accent: accent
                )
            }

            VStack(alignment: .leading, spacing: 5) {
                Text("Burn-in Captions")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Picker("Burn-in Captions", selection: $captionsChoice) {
                    ForEach(RefineVideoCaptionsChoice.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.segmented)
            }

            Toggle(isOn: $saveAsNewVariant) {
                VStack(alignment: .leading, spacing: 1.5) {
                    Text("Save as new variant")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text("Keeps the current video in your gallery alongside the refined cut")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .tint(accent)
        }
        .padding(12)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }
}

private struct RefineVideoModeSelectorGrid: View {
    @Binding var modeChoice: RefineVideoModeChoice
    let accent: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                modeChip(.keep)
                modeChip(.explainer)
            }
            HStack(spacing: 7) {
                modeChip(.parallax)
                modeChip(.cinematic)
            }

            if let overrideMode = modeChoice.modeOverride {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: overrideMode.iconName)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(overrideMode.badgeColor(defaultAccent: accent))
                        .padding(.top, 1.5)
                    Text(overrideMode.helperDescription)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 2)
            }
        }
    }

    private func modeChip(_ option: RefineVideoModeChoice) -> some View {
        let isSelected = modeChoice == option
        let tint: Color = option == .parallax ? VideoStudioCardView.parallaxAccent : accent
        return Button {
            MeekerHaptics.lightTap()
            modeChoice = option
        } label: {
            HStack(spacing: 5) {
                Image(systemName: option.iconName)
                    .font(.caption2.weight(.bold))
                Text(option.label)
                    .font(.caption2.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.84)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .background(
                isSelected ? tint.opacity(0.16) : Color.primary.opacity(0.045),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(isSelected ? tint.opacity(0.58) : Color.primary.opacity(0.08), lineWidth: 1)
            )
            .foregroundStyle(isSelected ? tint : .secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(option.label)\(isSelected ? ", selected" : "")")
    }
}
