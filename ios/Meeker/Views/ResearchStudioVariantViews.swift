import MeekerCore
import Photos
import SwiftUI
import UIKit

// MARK: - Studio Visual Theme Picker Routing

enum StudioThemePickerTarget: Identifiable, Hashable {
    case infographic(renderImmediately: Bool)
    case slides(renderImmediately: Bool)
    case video(renderImmediately: Bool)
    case docs

    var id: String {
        switch self {
        case .infographic(let imm): return "infographic-\(imm)"
        case .slides(let imm): return "slides-\(imm)"
        case .video(let imm): return "video-\(imm)"
        case .docs: return "docs"
        }
    }

    var title: String {
        switch self {
        case .infographic(let imm):
            return imm ? "Render Another Style" : "Infographic Visual Theme"
        case .slides(let imm):
            return imm ? "Re-Render Deck Style" : "Google Slides Theme"
        case .video(let imm):
            return imm ? "Render Video in Style" : "Video Visual Theme"
        case .docs:
            return "Google Doc Visual Theme"
        }
    }

    var subtitle: String {
        switch self {
        case .infographic(let imm):
            return imm
                ? "Pick any of 20 curated art directions to immediately render a new poster alongside your existing gallery."
                : "Choose from 20 curated art directions for your infographic poster."
        case .slides(let imm):
            return imm
                ? "Pick a curated palette & art direction to create an additional styled deck in Google Slides."
                : "Choose from 20 curated palettes & art directions for your Google Slides deck."
        case .video(let imm):
            return imm
                ? "Pick any of 20 curated art directions to immediately render a new narrated video alongside your existing gallery."
                : "Choose from 20 curated art directions for your narrated video overview."
        case .docs:
            return "Choose from 20 curated color & typography themes for your native Google Doc export."
        }
    }
}

// MARK: - Photos Library & Temp File Helpers

enum InfographicPhotoSaver {
    enum SaveError: LocalizedError {
        case denied
        case invalidImage

        var errorDescription: String? {
            switch self {
            case .denied:
                return "Photos access denied. Allow Add Photos in Settings > Privacy > Photos."
            case .invalidImage:
                return "Could not decode infographic image."
            }
        }
    }

    static func saveToPhotos(data: Data) async throws {
        guard UIImage(data: data) != nil else { throw SaveError.invalidImage }
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw SaveError.denied
        }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: data, options: nil)
        }
    }

    static func writeTempFile(data: Data, title: String, themeShortName: String? = nil) -> URL? {
        let ext: String = {
            if data.count >= 3, data[0] == 0xFF, data[1] == 0xD8, data[2] == 0xFF { return "jpg" }
            if data.count >= 12,
               String(data: data.prefix(4), encoding: .ascii) == "RIFF",
               String(data: data.subdata(in: 8..<12), encoding: .ascii) == "WEBP" { return "webp" }
            return "png"
        }()
        let combined = [title, themeShortName].compactMap { $0 }.joined(separator: "-")
        let rawSlug = combined
            .lowercased()
            .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let slug = rawSlug.isEmpty ? "meeker-infographic" : String(rawSlug.prefix(56))
        return try? TemporaryExport.write(data, filename: "\(slug)-infographic.\(ext)")
    }
}

private extension InfographicOrientation {
    var badgeText: String {
        switch self {
        case .portrait: return "3:4 Poster"
        case .landscape: return "16:9 Wide"
        }
    }

    var ratioText: String {
        switch self {
        case .portrait: return "3:4"
        case .landscape: return "16:9"
        }
    }
}

// MARK: - Compact Theme Palette Swatch Dot

private struct ThemePaletteDot: View {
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

private struct ThemeTriSwatch: View {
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

// MARK: - 1. Multi-Variant Infographic Gallery View

struct InfographicVariantGalleryView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let reportId: String
    let variants: [InfographicVariant]
    @Binding var activeVariantId: String?
    let currentAssetId: String?
    let fallbackDriveUrl: String?
    let nextTheme: VisualThemePreset
    @Binding var selectedOrientation: InfographicOrientation
    let isGenerating: Bool
    let accent: Color
    let onOpenThemePicker: (_ renderImmediately: Bool) -> Void
    let onRenderVariant: (_ themeId: String, _ orientation: InfographicOrientation) -> Void
    let onOpenLightbox: (_ variantId: String) -> Void
    let onRefine: (_ variant: InfographicVariant) -> Void
    let onShare: (_ variant: InfographicVariant, _ imageData: Data?) -> Void
    let onDeleteVariant: (_ variant: InfographicVariant) async -> Void

    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?

    @State private var isSavingToPhotos = false
    @State private var savedToPhotosVariantId: String?
    @State private var photoActionError: String?
    @State private var pendingDeleteVariant: InfographicVariant?
    @State private var isDeletingVariant = false
    @State private var previousVariantIds: [String] = []
    @State private var qaInspectVariant: InfographicVariant?

    private var activeVariant: InfographicVariant? {
        if let activeVariantId,
           let match = variants.first(where: { $0.id == activeVariantId }) {
            return match
        }
        if let currentAssetId,
           let match = variants.first(where: { $0.assetId == currentAssetId }) {
            return match
        }
        return variants.last ?? variants.first
    }

    private var activeIndex: Int {
        guard let active = activeVariant,
              let idx = variants.firstIndex(where: { $0.id == active.id }) else {
            return 0
        }
        return idx
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let active = activeVariant {
                InfographicActivePreviewCanvas(
                    reportId: reportId,
                    variant: active,
                    variantIndex: activeIndex,
                    totalCount: variants.count,
                    accent: accent,
                    onTapPreview: { _ in
                        MeekerHaptics.lightTap()
                        onOpenLightbox(active.id)
                    }
                )

                HStack(alignment: .center, spacing: 8) {
                    if let caption = active.caption?.trimmingCharacters(in: .whitespacesAndNewlines),
                       !caption.isEmpty {
                        Text(caption)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 4)
                    if let qa = active.qa {
                        VisualQaPillBadge(qa: qa) {
                            qaInspectVariant = active
                        }
                    }
                }

                activeVariantActions(for: active)
            }

            if let photoActionError, !photoActionError.isEmpty {
                Label(photoActionError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(MeekerTheme.coral)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if !variants.isEmpty {
                styledVariantsFilmstrip
            }

            styleAndRerenderControls
        }
        .onAppear {
            previousVariantIds = variants.map(\.id)
            if activeVariantId == nil, let active = activeVariant {
                activeVariantId = active.id
            }
        }
        .onChange(of: variants.map(\.id)) { _, newIds in
            if let newest = newIds.last,
               newIds.count > previousVariantIds.count,
               !previousVariantIds.contains(newest) {
                activeVariantId = newest
            } else if let selected = activeVariantId, !newIds.contains(selected) {
                activeVariantId = newIds.last
            }
            previousVariantIds = newIds
        }
        .confirmationDialog(
            "Delete Infographic Variant?",
            isPresented: Binding(
                get: { pendingDeleteVariant != nil },
                set: { if !$0 { pendingDeleteVariant = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = pendingDeleteVariant {
                Button("Delete \(target.visualTheme.shortName) (\(target.orientation.ratioText))", role: .destructive) {
                    confirmDelete(target)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteVariant = nil
            }
        } message: {
            Text("This removes the rendered style variant from your report gallery.")
        }
        .sheet(item: $qaInspectVariant) { variant in
            if let qa = variant.qa {
                VisualQaInspectorSheet(
                    title: variant.title,
                    subtitle: "\(variant.visualTheme.name) · \(variant.orientation.ratioText) 4K Infographic",
                    qa: qa,
                    polishActionLabel: "Refine & Re-polish Infographic",
                    onPolish: { _ in
                        onRefine(variant)
                    }
                )
            }
        }
    }

    @ViewBuilder
    private func activeVariantActions(for variant: InfographicVariant) -> some View {
        let driveURL = ExternalWebURL.validated(variant.driveUrl) ?? ExternalWebURL.validated(fallbackDriveUrl)
        let isSaved = savedToPhotosVariantId == variant.id

        VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    MeekerHaptics.lightTap()
                    let cached = appModel?.cachedInfographicImageData(reportId: reportId, assetId: variant.assetId)
                    onShare(variant, cached)
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Share active infographic variant")

                Button {
                    saveVariantToPhotos(variant)
                } label: {
                    HStack(spacing: 5) {
                        if isSavingToPhotos {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(accent)
                        } else {
                            Image(systemName: isSaved ? "checkmark.circle.fill" : "square.and.arrow.down")
                        }
                        Text(isSaved ? "Saved" : "Save to Photos")
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(
                        (isSaved ? MeekerTheme.sage : accent).opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
                    .foregroundStyle(isSaved ? MeekerTheme.sage : accent)
                }
                .buttonStyle(.plain)
                .disabled(isSavingToPhotos)
                .accessibilityLabel("Save active infographic to Photos")
            }

            HStack(spacing: 8) {
                Button {
                    MeekerHaptics.lightTap()
                    onRefine(variant)
                } label: {
                    Label("Refine", systemImage: "sparkles")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8.5)
                        .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .foregroundStyle(accent)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Refine active infographic variant")

                if let driveURL {
                    Link(destination: driveURL) {
                        Label("Drive", systemImage: "folder.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8.5)
                            .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .foregroundStyle(accent)
                    }
                    .accessibilityLabel("Open infographic in Google Drive")
                }

                Button {
                    MeekerHaptics.lightTap()
                    pendingDeleteVariant = variant
                } label: {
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
                .accessibilityLabel("Delete \(variant.visualTheme.shortName) infographic variant")
            }
        }
    }

    private var styledVariantsFilmstrip: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Label("STYLED VARIANTS (\(variants.count))", systemImage: "square.stack.3d.forward.dottedline.fill")
                    .font(.caption2.weight(.bold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Spacer()
                Text(variants.count > 1 ? "Tap to flip styles" : "Compare multiple styles")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .bottom, spacing: 10) {
                    ForEach(variants) { variant in
                        let isSelected = variant.id == activeVariant?.id
                        Button {
                            MeekerHaptics.lightTap()
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                                activeVariantId = variant.id
                            }
                        } label: {
                            InfographicVariantThumb(
                                reportId: reportId,
                                variant: variant,
                                isSelected: isSelected,
                                accent: accent
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(variant.visualTheme.name) \(variant.orientation.badgeText)\(isSelected ? ", selected" : "")")
                    }

                    Button {
                        MeekerHaptics.lightTap()
                        onOpenThemePicker(true)
                    } label: {
                        addAnotherStyleTile
                    }
                    .buttonStyle(.plain)
                    .disabled(isGenerating)
                    .accessibilityLabel("Render another visual style")
                }
                .padding(.vertical, 3)
                .padding(.horizontal, 2)
            }
        }
    }

    private var addAnotherStyleTile: some View {
        VStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(accent.opacity(0.06))
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        accent.opacity(0.55),
                        style: StrokeStyle(lineWidth: 1.4, dash: [5, 4])
                    )
                VStack(spacing: 5) {
                    Image(systemName: "plus.circle.fill")
                        .font(.title3)
                        .foregroundStyle(accent)
                    Text("Another\nStyle")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(accent)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
                .padding(6)
            }
            .frame(width: 72, height: 92)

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

    private var styleAndRerenderControls: some View {
        let orientationBinding = Binding<InfographicOrientation>(
            get: { selectedOrientation },
            set: { newValue in
                MeekerHaptics.lightTap()
                selectedOrientation = newValue
            }
        )

        return VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text("STYLE & RE-RENDER")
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

            VisualThemeSwatchChip(
                theme: nextTheme,
                labelPrefix: "Next Style",
                compact: false
            ) {
                onOpenThemePicker(false)
            }

            Picker("Infographic Aspect Ratio", selection: orientationBinding) {
                ForEach(InfographicOrientation.allCases) { orientation in
                    Text(orientation.badgeText).tag(orientation)
                }
            }
            .pickerStyle(.segmented)
            .accessibilityLabel("Choose orientation for next styled variant")

            Button {
                MeekerHaptics.lightTap()
                onRenderVariant(nextTheme.id, selectedOrientation)
            } label: {
                HStack(spacing: 7) {
                    ThemePaletteDot(theme: nextTheme, size: 12)
                    Image(systemName: "sparkles")
                        .font(.caption.weight(.bold))
                    Text("Render in \(nextTheme.shortName)")
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Text("· \(selectedOrientation.ratioText)")
                        .font(.caption2.weight(.semibold))
                        .opacity(0.86)
                }
                .font(.caption.weight(.bold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .disabled(isGenerating)
            .accessibilityLabel("Render new infographic variant in \(nextTheme.name), \(selectedOrientation.displayName)")
        }
        .padding(10)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(accent.opacity(0.18), lineWidth: 1)
        )
    }

    private func saveVariantToPhotos(_ variant: InfographicVariant) {
        guard !isSavingToPhotos else { return }
        photoActionError = nil
        isSavingToPhotos = true
        Task {
            defer { isSavingToPhotos = false }
            do {
                let data: Data
                if let cached = appModel?.cachedInfographicImageData(reportId: reportId, assetId: variant.assetId),
                   !cached.isEmpty {
                    data = cached
                } else if let appModel {
                    data = try await appModel.loadInfographicImageData(
                        reportId: reportId,
                        assetId: variant.assetId,
                        forceRefresh: false
                    )
                } else {
                    throw InfographicPhotoSaver.SaveError.invalidImage
                }
                try await InfographicPhotoSaver.saveToPhotos(data: data)
                MeekerHaptics.actionApproved()
                savedToPhotosVariantId = variant.id
                appModel?.showToast("Saved \(variant.visualTheme.shortName) infographic to Photos!")
                Task {
                    try? await Task.sleep(for: .seconds(2.4))
                    if savedToPhotosVariantId == variant.id {
                        savedToPhotosVariantId = nil
                    }
                }
            } catch {
                MeekerHaptics.warning()
                photoActionError = error.localizedDescription
            }
        }
    }

    private func confirmDelete(_ variant: InfographicVariant) {
        guard !isDeletingVariant else { return }
        pendingDeleteVariant = nil
        isDeletingVariant = true
        Task {
            defer { isDeletingVariant = false }
            await onDeleteVariant(variant)
        }
    }
}

// MARK: - Active Variant High-Res Preview Canvas

private struct InfographicActivePreviewCanvas: View {
    let reportId: String
    let variant: InfographicVariant
    let variantIndex: Int
    let totalCount: Int
    let accent: Color
    let onTapPreview: (Data?) -> Void

    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?
    @State private var localImageData: Data?
    @State private var isLoading = false
    @State private var loadError: String?

    private var theme: VisualThemePreset { variant.visualTheme }

    private var assetTaskKey: String {
        "\(reportId)|\(variant.assetId)"
    }

    private var activeData: Data? {
        appModel?.cachedInfographicImageData(reportId: reportId, assetId: variant.assetId) ?? localImageData
    }

    private var previewCacheKey: String {
        "infoprev::\(reportId)::\(variant.assetId)::\(activeData?.count ?? 0)"
    }

    @State private var decodedPreviewImage: UIImage?

    var body: some View {
        let resolvedImage = decodedPreviewImage ?? DecodedImageCache.shared.cachedImage(forKey: previewCacheKey)
        Group {
            if let data = activeData, let uiImage = resolvedImage {
                Button {
                    onTapPreview(data)
                } label: {
                    ZStack {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity)
                            .frame(maxHeight: variant.orientation == .portrait ? 340 : 230)
                            .background(Color(meekerHex: theme.canvasBgHex).opacity(0.25))
                            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 13, style: .continuous)
                                    .stroke(Color(meekerHex: theme.accentHex).opacity(0.38), lineWidth: 1.1)
                            )
                    }
                    .overlay(alignment: .topLeading) {
                        HStack(spacing: 5) {
                            HStack(spacing: 4) {
                                ThemeTriSwatch(theme: theme, dotSize: 7.5)
                                Text(theme.shortName)
                                    .font(.caption2.weight(.bold))
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4.5)
                            .background(.ultraThinMaterial, in: Capsule())

                            HStack(spacing: 3) {
                                Image(systemName: variant.orientation.iconName)
                                    .font(.caption2.weight(.bold))
                                Text(variant.orientation.badgeText)
                                    .font(.caption2.weight(.bold))
                            }
                            .padding(.horizontal, 7.5)
                            .padding(.vertical, 4.5)
                            .background(.ultraThinMaterial, in: Capsule())
                        }
                        .foregroundStyle(.primary)
                        .padding(8)
                    }
                    .overlay(alignment: .bottomTrailing) {
                        HStack(spacing: 4) {
                            if totalCount > 1 {
                                Text("\(variantIndex + 1)/\(totalCount)")
                                    .font(.caption2.weight(.bold).monospacedDigit())
                            }
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.caption2.weight(.bold))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(.ultraThinMaterial, in: Capsule())
                        .foregroundStyle(.primary)
                        .padding(8)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open fullscreen gallery for \(theme.name) \(variant.orientation.badgeText)")
            } else if isLoading {
                VStack(spacing: 8) {
                    ProgressView()
                        .tint(Color(meekerHex: theme.accentHex))
                    Text("Loading \(theme.shortName) infographic...")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(theme.isDark ? Color.white.opacity(0.85) : Color.secondary)
                }
                .frame(maxWidth: .infinity)
                .frame(height: variant.orientation == .portrait ? 210 : 145)
                .background(
                    Color(meekerHex: theme.canvasBgHex).opacity(theme.isDark ? 0.88 : 0.65),
                    in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 13, style: .continuous)
                        .stroke(Color(meekerHex: theme.accentHex).opacity(0.32), lineWidth: 1)
                )
            } else {
                VStack(spacing: 8) {
                    ThemePaletteDot(theme: theme, size: 22)
                    Text(loadError ?? "Tap to load \(theme.name) preview")
                        .font(.caption2)
                        .foregroundStyle(loadError == nil ? Color.secondary : MeekerTheme.coral)
                        .multilineTextAlignment(.center)
                    Button {
                        Task { await fetchImage(forceRefresh: true) }
                    } label: {
                        Label("Load Image", systemImage: "arrow.clockwise")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(accent.opacity(0.14), in: Capsule())
                            .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                }
                .padding(14)
                .frame(maxWidth: .infinity)
                .frame(minHeight: 140)
                .background(accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            }
        }
        .task(id: assetTaskKey) {
            localImageData = appModel?.cachedInfographicImageData(reportId: reportId, assetId: variant.assetId)
            if activeData == nil {
                await fetchImage(forceRefresh: false)
            }
            if let data = activeData {
                let key = "infoprev::\(reportId)::\(variant.assetId)::\(data.count)"
                let img = await DecodedImageCache.shared.image(forKey: key, data: data, maxPixelDimension: 1400)
                if !Task.isCancelled {
                    decodedPreviewImage = img
                }
            }
        }
    }

    @MainActor
    private func fetchImage(forceRefresh: Bool) async {
        guard !isLoading, let appModel else { return }
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        do {
            let data = try await appModel.loadInfographicImageData(
                reportId: reportId,
                assetId: variant.assetId,
                forceRefresh: forceRefresh
            )
            localImageData = data
            let key = "infoprev::\(reportId)::\(variant.assetId)::\(data.count)"
            let img = await DecodedImageCache.shared.image(forKey: key, data: data, maxPixelDimension: 1400)
            if !Task.isCancelled {
                decodedPreviewImage = img
            }
        } catch {
            loadError = error.localizedDescription
        }
    }
}

// MARK: - Filmstrip Variant Thumbnail

private struct InfographicVariantThumb: View {
    let reportId: String
    let variant: InfographicVariant
    let isSelected: Bool
    let accent: Color

    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?
    @State private var localImageData: Data?
    @State private var decodedThumbImage: UIImage?
    @State private var isLoading = false

    private var theme: VisualThemePreset { variant.visualTheme }

    private var thumbSize: CGSize {
        variant.orientation == .portrait
            ? CGSize(width: 72, height: 92)
            : CGSize(width: 100, height: 68)
    }

    private var imageData: Data? {
        appModel?.cachedInfographicImageData(reportId: reportId, assetId: variant.assetId) ?? localImageData
    }

    private var thumbCacheKey: String {
        "infothumb::\(reportId)::\(variant.assetId)::\(imageData?.count ?? 0)"
    }

    var body: some View {
        let resolvedThumb = decodedThumbImage ?? DecodedImageCache.shared.cachedImage(forKey: thumbCacheKey)
        VStack(spacing: 5) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let uiImage = resolvedThumb {
                        Image(uiImage: uiImage)
                            .resizable()
                            .scaledToFill()
                    } else {
                        ZStack {
                            Color(meekerHex: theme.canvasBgHex)
                            if isLoading {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(Color(meekerHex: theme.accentHex))
                            } else {
                                Image(systemName: theme.iconName)
                                    .font(.caption)
                                    .foregroundStyle(Color(meekerHex: theme.accentHex))
                            }
                        }
                    }
                }
                .frame(width: thumbSize.width, height: thumbSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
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

                if isSelected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(.white, accent)
                        .padding(4)
                }
            }

            HStack(spacing: 3.5) {
                ThemePaletteDot(theme: theme, size: 8)
                Text(theme.shortName)
                    .font(.caption2.weight(isSelected ? .bold : .semibold))
                    .foregroundStyle(isSelected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: thumbSize.width + 6)

            Text(variant.orientation.ratioText)
                .font(.caption2.weight(.semibold).monospacedDigit())
                .padding(.horizontal, 5)
                .padding(.vertical, 1.5)
                .background(
                    isSelected ? accent.opacity(0.16) : Color.primary.opacity(0.06),
                    in: Capsule()
                )
                .foregroundStyle(isSelected ? accent : .secondary)
        }
        .task(id: "\(reportId)|\(variant.assetId)") {
            if imageData == nil, let appModel, !isLoading {
                isLoading = true
                defer { isLoading = false }
                if let fetched = try? await appModel.loadInfographicImageData(
                    reportId: reportId,
                    assetId: variant.assetId,
                    forceRefresh: false
                ) {
                    localImageData = fetched
                }
            }
            if let data = imageData {
                let key = "infothumb::\(reportId)::\(variant.assetId)::\(data.count)"
                let img = await DecodedImageCache.shared.image(forKey: key, data: data, maxPixelDimension: 320)
                if !Task.isCancelled {
                    decodedThumbImage = img
                }
            }
        }
    }
}

// MARK: - 2. Fullscreen Multi-Variant Infographic Lightbox

struct MultiVariantInfographicLightbox: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let reportId: String
    let variants: [InfographicVariant]
    let initialVariantId: String?
    let fallbackDriveUrl: String?
    let accent: Color
    let onRenderAnotherStyle: () -> Void
    let onDeleteVariant: (_ variant: InfographicVariant) async -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?

    @State private var selectedVariantId: String
    @State private var currentZoomScale: CGFloat = 1.0
    @State private var zoomResetToken = UUID()
    @State private var shareFileURL: URL?
    @State private var isSavingToPhotos = false
    @State private var savedToPhotosVariantId: String?
    @State private var statusError: String?
    @State private var pendingDeleteVariant: InfographicVariant?
    @State private var isDeleting = false
    @State private var isExportingVectorPDF = false
    @State private var isSavingCarousel = false
    @State private var carouselCardIndex = 0
    @State private var editingPlanVariant: InfographicVariant?
    @State private var savedToPhotosResetTask: Task<Void, Never>?

    init(
        reportId: String,
        variants: [InfographicVariant],
        initialVariantId: String?,
        fallbackDriveUrl: String?,
        accent: Color,
        onRenderAnotherStyle: @escaping () -> Void,
        onDeleteVariant: @escaping (_ variant: InfographicVariant) async -> Void
    ) {
        self.reportId = reportId
        self.variants = variants
        self.initialVariantId = initialVariantId
        self.fallbackDriveUrl = fallbackDriveUrl
        self.accent = accent
        self.onRenderAnotherStyle = onRenderAnotherStyle
        self.onDeleteVariant = onDeleteVariant

        let initial = initialVariantId
            .flatMap { targetId in variants.first(where: { $0.id == targetId })?.id }
            ?? variants.last?.id
            ?? variants.first?.id
            ?? ""
        _selectedVariantId = State(initialValue: initial)
    }

    private var activeVariant: InfographicVariant? {
        variants.first(where: { $0.id == selectedVariantId }) ?? variants.last ?? variants.first
    }

    private var activeIndex: Int {
        guard let active = activeVariant,
              let idx = variants.firstIndex(where: { $0.id == active.id }) else {
            return 0
        }
        return idx
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 0) {
                topBar

                if !variants.isEmpty {
                    TabView(selection: $selectedVariantId) {
                        ForEach(variants) { variant in
                            if variant.isCarousel, let cardIds = variant.carouselAssetIds, !cardIds.isEmpty {
                                LightboxCarouselPageView(
                                    reportId: reportId,
                                    cardAssetIds: cardIds,
                                    accent: accent,
                                    currentCardIndex: $carouselCardIndex
                                )
                                .tag(variant.id)
                            } else {
                                LightboxVariantZoomPage(
                                    reportId: reportId,
                                    variant: variant,
                                    isActive: variant.id == selectedVariantId,
                                    resetToken: zoomResetToken,
                                    accent: accent,
                                    activeZoomScale: $currentZoomScale
                                )
                                .tag(variant.id)
                            }
                        }
                    }
                    .tabViewStyle(.page(indexDisplayMode: variants.count > 1 ? .automatic : .never))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .sheet(item: $editingPlanVariant) { targetVariant in
                        InfographicInlineCopyEditorSheet(
                            reportId: reportId,
                            variant: targetVariant,
                            onSaved: {
                                zoomResetToken = UUID()
                            }
                        )
                        .environment(appModel)
                    }
                } else {
                    ContentUnavailableView(
                        "No Variants",
                        systemImage: "photo.on.rectangle.angled",
                        description: Text("Render a new infographic style to view it here.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if let active = activeVariant {
                    bottomActionBar(for: active)
                }
            }

            if variants.count > 1 {
                ZStack {
                    Button("Previous infographic style") { stepVariant(by: -1) }
                        .keyboardShortcut(.leftArrow, modifiers: [])
                    Button("Next infographic style") { stepVariant(by: 1) }
                        .keyboardShortcut(.rightArrow, modifiers: [])
                }
                .frame(width: 0, height: 0)
                .opacity(0.001)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .preferredColorScheme(.dark)
        .onDisappear {
            savedToPhotosResetTask?.cancel()
            savedToPhotosResetTask = nil
        }
        .onChange(of: selectedVariantId) { _, _ in
            currentZoomScale = 1.0
            zoomResetToken = UUID()
            statusError = nil
        }
        .onChange(of: variants.map(\.id)) { _, newIds in
            if newIds.isEmpty {
                dismiss()
            } else if !newIds.contains(selectedVariantId), let fallback = newIds.last {
                selectedVariantId = fallback
            }
        }
        .sheet(item: Binding(
            get: { shareFileURL.map { IdentifiableURL(url: $0) } },
            set: { if $0 == nil { shareFileURL = nil } }
        )) { wrapped in
            PDFActivityShareSheet(url: wrapped.url)
                .presentationDetents([.medium, .large])
        }
        .confirmationDialog(
            "Delete Infographic Variant?",
            isPresented: Binding(
                get: { pendingDeleteVariant != nil },
                set: { if !$0 { pendingDeleteVariant = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = pendingDeleteVariant {
                Button("Delete \(target.visualTheme.shortName) (\(target.orientation.ratioText))", role: .destructive) {
                    performDelete(target)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteVariant = nil
            }
        } message: {
            Text("This removes the variant from your gallery without affecting other styles.")
        }
    }

    private var topBar: some View {
        let activeTheme = activeVariant?.visualTheme
        let orientationLabel = activeVariant?.orientation.badgeText ?? ""

        return HStack(spacing: 10) {
            if let activeTheme {
                HStack(spacing: 7) {
                    ThemePaletteDot(theme: activeTheme, size: 12)
                    Text("Style \(activeIndex + 1) of \(max(1, variants.count)) · \(activeTheme.name) · \(orientationLabel)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                }
            } else {
                Text("Infographic Gallery")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
            }

            Spacer(minLength: 6)

            if currentZoomScale > 1.05 {
                Button {
                    resetActiveZoom()
                } label: {
                    Text("Reset \(Int((currentZoomScale * 100).rounded()))%")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.white.opacity(0.16), in: Capsule())
                        .foregroundStyle(.white)
                        .higTouchTarget()
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .keyboardShortcut("0", modifiers: [])
                .accessibilityLabel("Reset zoom to 100 percent")
            }

            Button {
                dismiss()
            } label: {
                Text("Done")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(.white.opacity(0.16), in: Capsule())
                    .foregroundStyle(.white)
                    .higTouchTarget()
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("Close fullscreen gallery")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.black.opacity(0.75))
    }

    private func resetActiveZoom() {
        withAnimation(reduceMotion ? nil : .snappy) {
            currentZoomScale = 1.0
            zoomResetToken = UUID()
        }
    }

    private func stepVariant(by delta: Int) {
        guard shareFileURL == nil, pendingDeleteVariant == nil,
              let nextIndex = LightboxZoomGeometry.stepVariantIndex(
                  current: activeIndex,
                  delta: delta,
                  count: variants.count
              ) else {
            return
        }
        MeekerHaptics.lightTap()
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
            selectedVariantId = variants[nextIndex].id
        }
    }

    private func bottomActionBar(for variant: InfographicVariant) -> some View {
        let driveURL = ExternalWebURL.validated(variant.driveUrl) ?? ExternalWebURL.validated(fallbackDriveUrl)
        let isSaved = savedToPhotosVariantId == variant.id

        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(variant.title)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)

                HStack(spacing: 6) {
                    Text(variant.visualTheme.tagline)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Text("Pinch or double-tap to zoom")
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.5))
                }
            }

            if let statusError, !statusError.isEmpty {
                Label(statusError, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(MeekerTheme.coral)
                    .lineLimit(2)
            }

            HStack(spacing: 8) {
                Button {
                    shareVariant(variant)
                } label: {
                    Label("Share", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .foregroundStyle(.white)
                        .higTouchTarget(minWidth: nil)
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)

                Button {
                    saveToPhotos(variant)
                } label: {
                    HStack(spacing: 5) {
                        if isSavingToPhotos {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.white)
                        } else {
                            Image(systemName: isSaved ? "checkmark.circle.fill" : "square.and.arrow.down")
                        }
                        Text(isSaved ? "Saved" : "Save to Photos")
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .font(.caption.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(
                        isSaved ? MeekerTheme.sage.opacity(0.32) : Color.white.opacity(0.14),
                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                    )
                    .foregroundStyle(isSaved ? Color(red: 0.48, green: 0.92, blue: 0.72) : .white)
                    .higTouchTarget(minWidth: nil)
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .disabled(isSavingToPhotos)

                if let driveURL {
                    Link(destination: driveURL) {
                        Label("Drive", systemImage: "folder.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .foregroundStyle(.white)
                            .higTouchTarget(minWidth: nil)
                    }
                    .hoverEffect(.highlight)
                    .accessibilityLabel("Open variant in Google Drive")
                }
            }

                if variant.isHybridVector {
                    HStack(spacing: 8) {
                        Button {
                            MeekerHaptics.lightTap()
                            exportVectorPDF(variant)
                        } label: {
                            HStack(spacing: 5) {
                                if isExportingVectorPDF {
                                    ProgressView().controlSize(.mini).tint(.white)
                                } else {
                                    Image(systemName: "doc.richtext")
                                }
                                Text("Vector PDF")
                            }
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)
                        .disabled(isExportingVectorPDF)

                        Button {
                            MeekerHaptics.lightTap()
                            editingPlanVariant = variant
                        } label: {
                            Label("Edit Copy", systemImage: "pencil.line")
                                .font(.caption.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(Color.white.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .foregroundStyle(.white)
                        }
                        .buttonStyle(.plain)

                        if variant.isCarousel, let cards = variant.carouselAssetIds, !cards.isEmpty {
                            Button {
                                MeekerHaptics.lightTap()
                                saveAllCarouselCards(variant, cardAssetIds: cards)
                            } label: {
                                HStack(spacing: 4) {
                                    if isSavingCarousel {
                                        ProgressView().controlSize(.mini).tint(.white)
                                    } else {
                                        Image(systemName: "square.stack.3d.down.right")
                                    }
                                    Text("Save \(cards.count)")
                                }
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(accent.opacity(0.26), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)
                            .disabled(isSavingCarousel)
                        }
                    }
                }

                HStack(spacing: 8) {
                Button {
                    MeekerHaptics.lightTap()
                    onRenderAnotherStyle()
                } label: {
                    Label("Render Another Style", systemImage: "paintpalette.fill")
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9.5)
                        .background(accent.opacity(0.28), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .foregroundStyle(.white)
                        .higTouchTarget(minWidth: nil)
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)

                Button {
                    MeekerHaptics.lightTap()
                    pendingDeleteVariant = variant
                } label: {
                    HStack(spacing: 4) {
                        if isDeleting {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(MeekerTheme.coral)
                        } else {
                            Image(systemName: "trash")
                        }
                        Text("Delete")
                    }
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9.5)
                    .background(MeekerTheme.coral.opacity(0.22), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .foregroundStyle(Color(red: 1.0, green: 0.56, blue: 0.54))
                    .higTouchTarget(minWidth: nil)
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .disabled(isDeleting)

                Button {
                    dismiss()
                } label: {
                    Text("Done")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9.5)
                        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .foregroundStyle(.white)
                        .higTouchTarget(minWidth: nil)
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 16)
        .background(Color(white: 0.11))
    }

    private func loadBytes(for variant: InfographicVariant) async throws -> Data {
        if let cached = appModel?.cachedInfographicImageData(reportId: reportId, assetId: variant.assetId),
           !cached.isEmpty {
            return cached
        }
        guard let appModel else { throw InfographicPhotoSaver.SaveError.invalidImage }
        return try await appModel.loadInfographicImageData(
            reportId: reportId,
            assetId: variant.assetId,
            forceRefresh: false
        )
    }

    private func shareVariant(_ variant: InfographicVariant) {
        statusError = nil
        Task {
            do {
                let data = try await loadBytes(for: variant)
                if let url = InfographicPhotoSaver.writeTempFile(
                    data: data,
                    title: variant.title,
                    themeShortName: variant.visualTheme.shortName
                ) {
                    MeekerHaptics.lightTap()
                    shareFileURL = url
                }
            } catch {
                MeekerHaptics.warning()
                statusError = error.localizedDescription
            }
        }
    }

    private func saveToPhotos(_ variant: InfographicVariant) {
        guard !isSavingToPhotos else { return }
        statusError = nil
        isSavingToPhotos = true
        Task {
            defer { isSavingToPhotos = false }
            do {
                let data = try await loadBytes(for: variant)
                try await InfographicPhotoSaver.saveToPhotos(data: data)
                MeekerHaptics.actionApproved()
                savedToPhotosVariantId = variant.id
                savedToPhotosResetTask?.cancel()
                savedToPhotosResetTask = Task {
                    try? await Task.sleep(for: .seconds(2.4))
                    guard !Task.isCancelled else { return }
                    if savedToPhotosVariantId == variant.id {
                        savedToPhotosVariantId = nil
                    }
                }
            } catch {
                MeekerHaptics.warning()
                statusError = error.localizedDescription
            }
        }
    }

    private func performDelete(_ variant: InfographicVariant) {
        guard !isDeleting else { return }
        pendingDeleteVariant = nil
        isDeleting = true
        Task {
            defer { isDeleting = false }
            await onDeleteVariant(variant)
        }
    }

    private func exportVectorPDF(_ variant: InfographicVariant) {
        guard let appModel, !isExportingVectorPDF else { return }
        statusError = nil
        isExportingVectorPDF = true
        Task {
            defer { isExportingVectorPDF = false }
            do {
                let svg = try await appModel.fetchInfographicSVG(reportId: reportId, variantId: variant.id)
                let html = """
                <!DOCTYPE html><html><head><meta charset="utf-8"><style>@page{margin:0.2in;}body{margin:0;background:#fff;}svg{display:block;width:100%;height:auto;}</style></head><body>\(svg)</body></html>
                """
                let pdfURL = try await ResearchPDFExporter.exportRawHTMLToPDF(
                    html: html,
                    documentTitle: variant.title,
                    headerLabel: "Meeker Vector Infographic"
                )
                MeekerHaptics.actionApproved()
                shareFileURL = pdfURL
            } catch {
                MeekerHaptics.warning()
                statusError = "Could not export Vector PDF: \(error.localizedDescription)"
            }
        }
    }

    private func saveAllCarouselCards(_ variant: InfographicVariant, cardAssetIds: [String]) {
        guard let appModel, !isSavingCarousel else { return }
        statusError = nil
        isSavingCarousel = true
        Task {
            defer { isSavingCarousel = false }
            do {
                var savedCount = 0
                for cid in cardAssetIds {
                    let data = try await appModel.loadInfographicImageData(
                        reportId: reportId,
                        assetId: cid,
                        forceRefresh: false
                    )
                    if UIImage(data: data) != nil {
                        try await InfographicPhotoSaver.saveToPhotos(data: data)
                        savedCount += 1
                    }
                }
                MeekerHaptics.actionApproved()
                savedToPhotosVariantId = variant.id
                appModel.showToast("Saved \(savedCount) carousel cards to Photos!")
            } catch {
                MeekerHaptics.warning()
                statusError = error.localizedDescription
            }
        }
    }
}

private struct LightboxCarouselPageView: View {
    let reportId: String
    let cardAssetIds: [String]
    let accent: Color
    @Binding var currentCardIndex: Int

    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?
    @State private var cardImages: [String: UIImage] = [:]

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Carousel Card \(min(currentCardIndex + 1, max(1, cardAssetIds.count))) of \(cardAssetIds.count)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                Text("Swipe cards ↔")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.55))
            }
            .padding(.horizontal, 18)

            TabView(selection: $currentCardIndex) {
                ForEach(Array(cardAssetIds.enumerated()), id: \.element) { idx, assetId in
                    Group {
                        if let img = cardImages[assetId] {
                            Image(uiImage: img)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                                .padding(.horizontal, 16)
                        } else {
                            ProgressView().tint(accent)
                        }
                    }
                    .tag(idx)
                    .task(id: assetId) {
                        guard cardImages[assetId] == nil, let appModel else { return }
                        if let data = try? await appModel.loadInfographicImageData(reportId: reportId, assetId: assetId, forceRefresh: false),
                           let uiImg = UIImage(data: data) {
                            cardImages[assetId] = uiImg
                        }
                    }
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
        }
    }
}

private struct InfographicInlineCopyEditorSheet: View {
    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?
    @Environment(\.dismiss) private var dismiss

    let reportId: String
    let variant: InfographicVariant
    let onSaved: () -> Void

    @State private var titleText: String = ""
    @State private var subtitleText: String = ""
    @State private var footerText: String = ""
    @State private var sections: [InfographicSectionPlan] = []
    @State private var isLoading = true
    @State private var isSaving = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Group {
                if isLoading {
                    ProgressView("Loading vector copy…")
                } else {
                    Form {
                        Section("Headline") {
                            TextField("Title", text: $titleText)
                            TextField("Subtitle", text: $subtitleText, axis: .vertical)
                                .lineLimit(2...4)
                            TextField("Sources footer", text: $footerText)
                        }
                        ForEach(sections.indices, id: \.self) { idx in
                            Section("Section \(idx + 1)") {
                                TextField("Heading", text: $sections[idx].heading)
                                TextField("Key Stat (e.g. 42%)", text: Binding(
                                    get: { sections[idx].stat ?? "" },
                                    set: { sections[idx].stat = $0.isEmpty ? nil : $0 }
                                ))
                                TextField("Stat Label", text: Binding(
                                    get: { sections[idx].statLabel ?? "" },
                                    set: { sections[idx].statLabel = $0.isEmpty ? nil : $0 }
                                ))
                                ForEach(sections[idx].bullets.indices, id: \.self) { bIdx in
                                    TextField("Bullet \(bIdx + 1)", text: $sections[idx].bullets[bIdx], axis: .vertical)
                                        .lineLimit(1...3)
                                }
                            }
                        }
                        if let errorMessage {
                            Section {
                                Text(errorMessage).foregroundStyle(.red).font(.caption)
                            }
                        }
                    }
                }
            }
            .navigationTitle("Edit Infographic Copy")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSaving ? "Updating…" : "Apply") {
                        savePatch()
                    }
                    .disabled(isLoading || isSaving || titleText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .fontWeight(.semibold)
                }
            }
            .task {
                await loadPlan()
            }
        }
    }

    private func loadPlan() async {
        guard let appModel else { isLoading = false; return }
        do {
            let plan = try await appModel.fetchInfographicPlan(reportId: reportId, variantId: variant.id)
            titleText = plan.title
            subtitleText = plan.subtitle
            footerText = plan.footerSourceLine ?? ""
            sections = plan.sections
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func savePatch() {
        guard let appModel, !isSaving else { return }
        isSaving = true
        errorMessage = nil
        Task {
            defer { isSaving = false }
            do {
                _ = try await appModel.patchInfographicVariantText(
                    reportId: reportId,
                    variantId: variant.id,
                    assetId: variant.assetId,
                    carouselAssetIds: variant.carouselAssetIds,
                    title: titleText,
                    subtitle: subtitleText,
                    footerSourceLine: footerText,
                    sections: sections
                )
                onSaved()
                dismiss()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct LightboxVariantZoomPage: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let reportId: String
    let variant: InfographicVariant
    let isActive: Bool
    let resetToken: UUID
    let accent: Color
    @Binding var activeZoomScale: CGFloat

    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?

    @State private var localImageData: Data?
    @State private var isLoading = false
    @State private var loadError: String?
    @State private var decodedFullImage: UIImage?
    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero
    @State private var viewportSize: CGSize = .zero

    private var activeData: Data? {
        appModel?.cachedInfographicImageData(reportId: reportId, assetId: variant.assetId) ?? localImageData
    }

    private var fullCacheKey: String {
        "infofull::\(reportId)::\(variant.assetId)::\(activeData?.count ?? 0)"
    }

    private func clampedOffset(_ proposed: CGSize, for targetScale: CGFloat, image: UIImage) -> CGSize {
        let aspect: Double? = (image.size.width > 0 && image.size.height > 0)
            ? Double(image.size.width / image.size.height)
            : nil
        let bounded = LightboxZoomGeometry.clampedOffset(
            width: Double(proposed.width),
            height: Double(proposed.height),
            scale: Double(targetScale),
            containerWidth: Double(viewportSize.width),
            containerHeight: Double(viewportSize.height),
            imageAspectRatio: aspect
        )
        return CGSize(width: bounded.width, height: bounded.height)
    }

    private func applyZoomScale(_ targetScale: CGFloat, image: UIImage, animated: Bool) {
        let clamped = CGFloat(LightboxZoomGeometry.clampedScale(Double(targetScale)))
        let boundedOffset = clampedOffset(offset, for: clamped, image: image)
        let apply = {
            scale = clamped
            lastScale = clamped
            offset = boundedOffset
            lastOffset = boundedOffset
            if isActive { activeZoomScale = clamped }
        }
        if animated {
            withAnimation(reduceMotion ? nil : .snappy) { apply() }
        } else {
            apply()
        }
    }

    var body: some View {
        let resolvedImage = decodedFullImage ?? DecodedImageCache.shared.cachedImage(forKey: fullCacheKey)
        ZStack {
            if let uiImage = resolvedImage {
                let baseImage = Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFit()
                    .scaleEffect(scale)
                    .offset(offset)
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isImage)
                    .accessibilityLabel("\(variant.title), \(variant.visualTheme.name), \(variant.orientation.badgeText)")
                    .accessibilityValue("Zoom \(Int((scale * 100).rounded())) percent")
                    .accessibilityAction(named: "Zoom In") {
                        applyZoomScale(
                            CGFloat(LightboxZoomGeometry.nextZoomInScale(from: Double(scale))),
                            image: uiImage,
                            animated: true
                        )
                    }
                    .accessibilityAction(named: "Zoom Out") {
                        let next = CGFloat(LightboxZoomGeometry.nextZoomOutScale(from: Double(scale)))
                        if next <= 1.04 {
                            resetZoom(animated: true)
                        } else {
                            applyZoomScale(next, image: uiImage, animated: true)
                        }
                    }
                    .accessibilityAction(named: "Reset Zoom") {
                        resetZoom(animated: true)
                    }
                    .gesture(
                        MagnificationGesture()
                            .onChanged { value in
                                let nextScale = CGFloat(LightboxZoomGeometry.clampedScale(Double(lastScale * value)))
                                scale = nextScale
                                offset = clampedOffset(offset, for: nextScale, image: uiImage)
                                if isActive { activeZoomScale = scale }
                            }
                            .onEnded { _ in
                                lastScale = scale
                                if scale <= 1.04 {
                                    resetZoom(animated: true)
                                } else {
                                    let bounded = clampedOffset(offset, for: scale, image: uiImage)
                                    withAnimation(reduceMotion ? nil : .snappy) {
                                        offset = bounded
                                    }
                                    lastOffset = bounded
                                    if isActive { activeZoomScale = scale }
                                }
                            }
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(reduceMotion ? nil : .snappy) {
                            if scale > 1.1 {
                                resetZoom(animated: false)
                            } else {
                                let target = CGFloat(LightboxZoomGeometry.doubleTapScale)
                                scale = target
                                lastScale = target
                                offset = .zero
                                lastOffset = .zero
                                if isActive { activeZoomScale = scale }
                            }
                        }
                    }

                // Attach pan gesture only while zoomed so horizontal page swipes stay fluid at 1x.
                if scale > 1.04 {
                    baseImage.simultaneousGesture(
                        DragGesture()
                            .onChanged { value in
                                let proposed = CGSize(
                                    width: lastOffset.width + value.translation.width,
                                    height: lastOffset.height + value.translation.height
                                )
                                offset = clampedOffset(proposed, for: scale, image: uiImage)
                            }
                            .onEnded { _ in
                                let bounded = clampedOffset(offset, for: scale, image: uiImage)
                                offset = bounded
                                lastOffset = bounded
                            }
                    )
                } else {
                    baseImage
                }
            } else if isLoading {
                VStack(spacing: 10) {
                    ProgressView()
                        .tint(.white)
                    Text("Loading \(variant.visualTheme.name)...")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                }
            } else {
                VStack(spacing: 10) {
                    Image(systemName: "photo.badge.exclamationmark")
                        .font(.title2)
                        .foregroundStyle(.white.opacity(0.7))
                    Text(loadError ?? "Could not load infographic")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.center)
                    Button("Retry") {
                        Task { await loadImage(forceRefresh: true) }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(accent)
                }
                .padding(20)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { _, newSize in
            viewportSize = newSize
            if let uiImage = resolvedImage, scale > 1.01 {
                let bounded = clampedOffset(offset, for: scale, image: uiImage)
                offset = bounded
                lastOffset = bounded
            }
        }
        .task(id: "\(reportId)|\(variant.assetId)") {
            if activeData == nil {
                await loadImage(forceRefresh: false)
            }
            if let data = activeData {
                let key = "infofull::\(reportId)::\(variant.assetId)::\(data.count)"
                let img = await DecodedImageCache.shared.image(forKey: key, data: data, maxPixelDimension: 2800)
                if !Task.isCancelled {
                    decodedFullImage = img
                }
            }
        }
        .onChange(of: resetToken) { _, _ in
            if scale > 1.01 {
                resetZoom(animated: true)
            }
        }
        .onChange(of: isActive) { _, nowActive in
            if !nowActive && scale > 1.01 {
                resetZoom(animated: false)
            }
        }
    }

    private func resetZoom(animated: Bool) {
        let apply = {
            scale = 1.0
            lastScale = 1.0
            offset = .zero
            lastOffset = .zero
            if isActive { activeZoomScale = 1.0 }
        }
        if animated {
            withAnimation(reduceMotion ? nil : .snappy) { apply() }
        } else {
            apply()
        }
    }

    @MainActor
    private func loadImage(forceRefresh: Bool) async {
        guard !isLoading, let appModel else { return }
        isLoading = true
        loadError = nil
        defer { isLoading = false }
        do {
            let data = try await appModel.loadInfographicImageData(
                reportId: reportId,
                assetId: variant.assetId,
                forceRefresh: forceRefresh
            )
            localImageData = data
            let key = "infofull::\(reportId)::\(variant.assetId)::\(data.count)"
            let img = await DecodedImageCache.shared.image(forKey: key, data: data, maxPixelDimension: 2800)
            if !Task.isCancelled {
                decodedFullImage = img
            }
        } catch {
            loadError = error.localizedDescription
        }
    }
}

// MARK: - 3. Google Slides Theme Picker & Multi-Variant Decks Bar

struct SlidesThemeAndVariantsBar: View {
    let selectedTheme: VisualThemePreset
    let variants: [SlidesVariant]
    let isGenerating: Bool
    let accent: Color
    let onOpenThemePicker: () -> Void
    let onRenderNewStyledDeck: (_ themeId: String) -> Void

    @State private var qaInspectVariant: SlidesVariant?

    private var latestQaVariant: SlidesVariant? {
        variants.last(where: { $0.qa != nil })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VisualThemeSwatchChip(
                theme: selectedTheme,
                labelPrefix: "Deck Theme",
                compact: false
            ) {
                onOpenThemePicker()
            }

            if !variants.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Label("RENDERED DECKS (\(variants.count))", systemImage: "rectangle.stack.fill")
                            .font(.caption2.weight(.bold))
                            .tracking(0.8)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let qaVar = latestQaVariant, let qa = qaVar.qa {
                            VisualQaPillBadge(qa: qa, compact: true) {
                                qaInspectVariant = qaVar
                            }
                        } else {
                            Text("Tap to open")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(variants) { variant in
                                slidesVariantChip(variant)
                            }
                        }
                        .padding(.vertical, 1)
                    }
                }

                VStack(alignment: .leading, spacing: 4) {
                    Button {
                        MeekerHaptics.lightTap()
                        onRenderNewStyledDeck(selectedTheme.id)
                    } label: {
                        HStack(spacing: 6) {
                            ThemePaletteDot(theme: selectedTheme, size: 11)
                            Image(systemName: "plus.rectangle.on.rectangle")
                                .font(.caption2.weight(.bold))
                            Text("Re-render in \(selectedTheme.shortName)")
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(accent.opacity(0.15), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 11, style: .continuous)
                                .stroke(accent.opacity(0.38), lineWidth: 1)
                        )
                        .foregroundStyle(accent)
                    }
                    .buttonStyle(.plain)
                    .disabled(isGenerating)
                    .accessibilityLabel("Re-render a new styled Google Slides deck in \(selectedTheme.name)")

                    Text("Creates a new styled deck alongside your \(variants.count == 1 ? "current deck" : "\(variants.count) decks") · Refine & Critique edit in place.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .sheet(item: $qaInspectVariant) { variant in
            if let qa = variant.qa {
                VisualQaInspectorSheet(
                    title: variant.title,
                    subtitle: "\(variant.visualTheme.name)\(variant.slideCount.map { " · \($0) slides" } ?? "") · PaperViz & SVG Chart QA",
                    qa: qa
                )
            }
        }
    }

    @ViewBuilder
    private func slidesVariantChip(_ variant: SlidesVariant) -> some View {
        let theme = variant.visualTheme
        let chipContent = HStack(spacing: 5) {
            ThemePaletteDot(theme: theme, size: 9.5)
            Text(theme.shortName)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            if let count = variant.slideCount, count > 0 {
                Text("\(count)s")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 4.5)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.07), in: Capsule())
                    .foregroundStyle(.secondary)
            }
            if let qa = variant.qa {
                Text("QA \(qa.score)")
                    .font(.caption2.weight(.bold).monospacedDigit())
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background((qa.needsPolish ? Color.orange : MeekerTheme.sage).opacity(0.16), in: Capsule())
                    .foregroundStyle(qa.needsPolish ? Color.orange : MeekerTheme.sage)
            }
            Image(systemName: "arrow.up.right")
                .font(.caption2.weight(.bold))
                .foregroundStyle(accent)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.04), in: Capsule())
        .overlay(
            Capsule()
                .stroke(Color(meekerHex: theme.accentHex).opacity(0.42), lineWidth: 1)
        )

        if let url = ExternalWebURL.validated(variant.slidesUrl) {
            Link(destination: url) {
                chipContent
                    .higTouchTarget(minWidth: nil)
            }
            .hoverEffect(.highlight)
            .accessibilityLabel("Open \(theme.name) Google Slides deck")
        } else {
            chipContent
        }
    }
}

// MARK: - 4. Google Docs Theme Picker & Multi-Variant Export Section

struct GoogleDocsThemeAndVariantsSection: View {
    let selectedTheme: VisualThemePreset
    let variants: [GoogleDocVariant]
    let latestDocURL: URL?
    let folderURL: URL?
    let isExporting: Bool
    let accent: Color
    let onOpenThemePicker: () -> Void
    let onExportDoc: (_ themeId: String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            VisualThemeSwatchChip(
                theme: selectedTheme,
                labelPrefix: "Doc Theme",
                compact: false
            ) {
                onOpenThemePicker()
            }

            if !variants.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Label("STYLED DOCS (\(variants.count))", systemImage: "doc.on.doc.fill")
                            .font(.caption2.weight(.bold))
                            .tracking(0.8)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("Tap to open")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }

                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 7) {
                            ForEach(variants) { variant in
                                docVariantPill(variant)
                            }
                        }
                        .padding(.vertical, 1)
                    }
                }

                HStack(spacing: 8) {
                    Button {
                        MeekerHaptics.lightTap()
                        onExportDoc(selectedTheme.id)
                    } label: {
                        HStack(spacing: 6) {
                            if isExporting {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                                Text("Exporting Doc...")
                            } else {
                                ThemePaletteDot(theme: selectedTheme, size: 11)
                                Text("Export in \(selectedTheme.shortName)")
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.85)
                            }
                        }
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 9)
                        .background(accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(isExporting)
                    .accessibilityLabel("Export a new Google Doc styled in \(selectedTheme.name)")

                    if let safeFolderURL = ExternalWebURL.validated(folderURL) {
                        Link(destination: safeFolderURL) {
                            Label("Assets", systemImage: "folder.fill")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .foregroundStyle(accent)
                        }
                        .accessibilityLabel("Open Google Drive assets folder")
                    } else if let safeLatestDocURL = ExternalWebURL.validated(latestDocURL) {
                        Link(destination: safeLatestDocURL) {
                            Image(systemName: "arrow.up.right.square.fill")
                                .font(.caption.weight(.semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 9)
                                .background(accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                .foregroundStyle(accent)
                        }
                        .accessibilityLabel("Open latest Google Doc")
                    }
                }
            } else {
                Button {
                    MeekerHaptics.lightTap()
                    onExportDoc(selectedTheme.id)
                } label: {
                    HStack(spacing: 6) {
                        if isExporting {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                            Text("Saving Doc & Visuals to Drive...")
                        } else {
                            Image(systemName: "doc.badge.arrow.up.fill")
                            Text("Save to Google Docs")
                        }
                    }
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9.5)
                    .background(accent, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(isExporting)
                .accessibilityLabel("Save white paper to Google Docs in \(selectedTheme.name) theme")
            }
        }
    }

    @ViewBuilder
    private func docVariantPill(_ variant: GoogleDocVariant) -> some View {
        let theme = variant.visualTheme
        let pillContent = HStack(spacing: 5) {
            ThemePaletteDot(theme: theme, size: 9.5)
            Text(theme.shortName)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.primary)
                .lineLimit(1)
            Image(systemName: "arrow.up.right")
                .font(.caption2.weight(.bold))
                .foregroundStyle(accent)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(Color.primary.opacity(0.04), in: Capsule())
        .overlay(
            Capsule()
                .stroke(Color(meekerHex: theme.accentHex).opacity(0.42), lineWidth: 1)
        )

        if let url = ExternalWebURL.validated(variant.docUrl) {
            Link(destination: url) {
                pillContent
                    .higTouchTarget(minWidth: nil)
            }
            .hoverEffect(.highlight)
            .accessibilityLabel("Open \(theme.name) Google Doc")
        } else {
            pillContent
        }
    }
}
