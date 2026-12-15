import MeekerCore
import SwiftUI
import UIKit

// MARK: - Per-Artifact Visual Identity & Formatting Helpers

private enum PeerArtifactPalette {
    static let infographicAccent = Color(red: 0.48, green: 0.32, blue: 0.82)
    static let audioAccent = Color(red: 0.88, green: 0.50, blue: 0.12)
    static let shareTeal = Color(red: 0.11, green: 0.54, blue: 0.58)

    static let orderedKinds: [PeerArtifactKind] = [
        .whitePaper,
        .parallaxStory,
        .video,
        .infographic,
        .slides,
        .audio,
        .googleDoc,
        .googleSheet,
    ]

    static func accent(for kind: PeerArtifactKind) -> Color {
        switch kind {
        case .whitePaper: return MeekerTheme.amber
        case .video: return VideoStudioCardView.videoAccent
        case .parallaxStory: return ParallaxStoryStudioCard.parallaxAccent
        case .audio: return audioAccent
        case .infographic: return infographicAccent
        case .slides: return MeekerTheme.slidesGold
        case .googleDoc: return MeekerTheme.cobalt
        case .googleSheet: return MeekerTheme.sheetsGreen
        }
    }

    static func gradientColors(for kind: PeerArtifactKind, visualThemeId: String?) -> [Color] {
        if let themeId = visualThemeId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !themeId.isEmpty,
           let preset = VisualThemePreset.find(themeId) {
            return [
                Color(meekerHex: preset.darkBgHex),
                Color(meekerHex: preset.accentHex).opacity(0.84),
            ]
        }
        switch kind {
        case .whitePaper:
            return [Color(red: 0.19, green: 0.14, blue: 0.10), Color(red: 0.54, green: 0.31, blue: 0.09)]
        case .video:
            return [Color(red: 0.22, green: 0.08, blue: 0.13), Color(red: 0.58, green: 0.15, blue: 0.26)]
        case .parallaxStory:
            return [Color(red: 0.12, green: 0.09, blue: 0.26), Color(red: 0.34, green: 0.22, blue: 0.66)]
        case .audio:
            return [Color(red: 0.20, green: 0.13, blue: 0.08), Color(red: 0.58, green: 0.32, blue: 0.10)]
        case .infographic:
            return [Color(red: 0.15, green: 0.10, blue: 0.26), Color(red: 0.38, green: 0.24, blue: 0.64)]
        case .slides:
            return [Color(red: 0.22, green: 0.16, blue: 0.06), Color(red: 0.56, green: 0.38, blue: 0.05)]
        case .googleDoc:
            return [Color(red: 0.08, green: 0.15, blue: 0.27), Color(red: 0.14, green: 0.34, blue: 0.62)]
        case .googleSheet:
            return [Color(red: 0.06, green: 0.20, blue: 0.13), Color(red: 0.09, green: 0.42, blue: 0.24)]
        }
    }

    static func originBadge(for origin: ProjectOriginKind) -> (text: String, icon: String, color: Color) {
        switch origin {
        case .webResearch:
            return ("WEB RESEARCH", "globe", MeekerTheme.cobalt)
        case .userSources:
            return ("USER SOURCES ONLY · NO WEB RESEARCH", "lock.doc.fill", MeekerTheme.sage)
        case .hybrid:
            return ("RESEARCH + SOURCES", "sparkles", MeekerTheme.amber)
        }
    }

    static func userSourceBadge(for kind: UserSourceKind) -> (label: String, icon: String, color: Color) {
        switch kind {
        case .pdf: return ("PDF", "doc.fill", MeekerTheme.coral)
        case .youtube: return ("YouTube", "play.rectangle.fill", Color(red: 0.86, green: 0.14, blue: 0.14))
        case .url: return ("Web", "globe", MeekerTheme.cobalt)
        case .image: return ("Photo", "photo.fill", MeekerTheme.sage)
        case .text, .markdown: return ("Note", "note.text", MeekerTheme.amber)
        }
    }
}

private struct WorkspaceTakeaway: Identifiable, Sendable, Hashable {
    let id: Int
    let heading: String?
    let detail: String
}

private enum WorkspaceFormatters {
    static func distillKeyTakeaways(
        markdown: String,
        fallbackAnswer: String?,
        abstract: String?
    ) -> [WorkspaceTakeaway] {
        let sourceText: String = {
            let trimmedMd = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedMd.isEmpty { return trimmedMd }
            return fallbackAnswer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        }()
        guard !sourceText.isEmpty else { return [] }

        let normalizedAbstract = (abstract ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()

        var results: [WorkspaceTakeaway] = []
        var seen = Set<String>()
        var currentHeading: String? = nil

        let lines = sourceText.components(separatedBy: .newlines)
        for rawLine in lines {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("![") || line.hasPrefix("|") || line.hasPrefix("```") || line.hasPrefix("---") {
                continue
            }

            if line.hasPrefix("## ") || line.hasPrefix("### ") {
                let heading = stripMarkdownNoise(
                    line.replacingOccurrences(of: #"^#{2,3}\s+"#, with: "", options: .regularExpression)
                )
                let lower = heading.lowercased()
                if lower.contains("reference") || lower.contains("source") || lower.contains("bibliography") {
                    currentHeading = nil
                    continue
                }
                if !heading.isEmpty {
                    currentHeading = heading
                }
                continue
            }

            let isBullet = line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ")
                || line.range(of: #"^\d+\.\s+"#, options: .regularExpression) != nil
            guard isBullet else { continue }

            let cleanedBullet = stripMarkdownNoise(
                line.replacingOccurrences(of: #"^([-*•]|\d+\.)\s+"#, with: "", options: .regularExpression)
            )
            guard cleanedBullet.count >= 18 else { continue }
            let dedupeKey = cleanedBullet.lowercased()
            if !normalizedAbstract.isEmpty && normalizedAbstract.contains(dedupeKey) {
                continue
            }
            if seen.insert(dedupeKey).inserted {
                let split = splitBoldLead(cleanedBullet, fallbackHeading: currentHeading)
                results.append(WorkspaceTakeaway(id: results.count, heading: split.heading, detail: split.detail))
                if results.count >= 6 { break }
            }
        }

        if results.count < 3 {
            let sections = ResearchMarkdownHTMLConverter.splitSections(sourceText)
            for section in sections {
                guard let heading = section.heading?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !heading.isEmpty else { continue }
                let lower = heading.lowercased()
                if lower.contains("reference") || lower.contains("source") || lower.contains("bibliography") {
                    continue
                }
                let firstSentence = extractLeadSentence(from: section.markdown)
                let detail = firstSentence.isEmpty ? heading : firstSentence
                let dedupeKey = detail.lowercased()
                if seen.insert(dedupeKey).inserted {
                    results.append(
                        WorkspaceTakeaway(
                            id: results.count,
                            heading: firstSentence.isEmpty ? nil : heading,
                            detail: detail
                        )
                    )
                    if results.count >= 6 { break }
                }
            }
        }

        return results
    }

    private static func splitBoldLead(_ text: String, fallbackHeading: String?) -> (heading: String?, detail: String) {
        if let colonRange = text.range(of: ": "),
           text.distance(from: text.startIndex, to: colonRange.lowerBound) <= 52 {
            let lead = String(text[..<colonRange.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let rest = String(text[colonRange.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !lead.isEmpty && rest.count >= 12 {
                return (lead, rest)
            }
        }
        return (fallbackHeading, text)
    }

    private static func extractLeadSentence(from sectionMarkdown: String) -> String {
        let lines = sectionMarkdown.components(separatedBy: .newlines)
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty
                || trimmed.hasPrefix("#")
                || trimmed.hasPrefix("![")
                || trimmed.hasPrefix("|")
                || trimmed.hasPrefix("```")
                || trimmed.hasPrefix(">") {
                continue
            }
            let cleaned = stripMarkdownNoise(trimmed)
            if cleaned.count >= 24 {
                if cleaned.count <= 185 { return cleaned }
                return String(cleaned.prefix(182)).trimmingCharacters(in: .whitespacesAndNewlines) + "…"
            }
        }
        return ""
    }

    private static func stripMarkdownNoise(_ raw: String) -> String {
        var text = raw
        text = text.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: "**", with: "")
        text = text.replacingOccurrences(of: "__", with: "")
        text = text.replacingOccurrences(of: "`", with: "")
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func cleanHost(for urlString: String) -> String {
        guard let url = URL(string: urlString), let host = url.host else { return urlString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    static func formatAudioTime(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }

    static func formatRate(_ rate: Float) -> String {
        if abs(rate - Float(Int(rate))) < 0.05 {
            return "\(Int(rate))×"
        }
        return String(format: "%.2g×", rate)
    }

    static func byteCountLabel(_ bytes: Int) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: Int64(max(0, bytes)))
    }

    static func storyShareURL(from baseShareUrl: String) -> URL? {
        let trimmed = baseShareUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed.hasSuffix("/") ? String(trimmed.dropLast()) : trimmed
        let storyString = normalized.hasSuffix("/story") ? normalized : "\(normalized)/story"
        return URL(string: storyString)
    }
}

// MARK: - 1. Today Jump-Back Shelf (Exported)

struct RecentArtifactsShelfView: View {
    let artifacts: [UnifiedArtifactDescriptor]
    let onTapArtifact: (UnifiedArtifactDescriptor) -> Void
    let loadThumbnail: (_ reportId: String, _ assetId: String) async -> UIImage?

    @AppStorage("meeker.recentArtifactsCollapsed") private var isCollapsed: Bool = false

    init(
        artifacts: [UnifiedArtifactDescriptor],
        onTapArtifact: @escaping (UnifiedArtifactDescriptor) -> Void,
        loadThumbnail: @escaping (_ reportId: String, _ assetId: String) async -> UIImage? = { _, _ in nil }
    ) {
        self.artifacts = artifacts
        self.onTapArtifact = onTapArtifact
        self.loadThumbnail = loadThumbnail
    }

    var body: some View {
        if artifacts.isEmpty {
            EmptyView()
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Button {
                    MeekerHaptics.lightTap()
                    withAnimation(.snappy(duration: 0.22)) {
                        isCollapsed.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles.rectangle.stack.fill")
                            .font(.system(size: 10.5, weight: .bold))
                            .foregroundStyle(MeekerTheme.amber)

                        Text("JUMP BACK INTO ARTIFACTS")
                            .font(.system(size: 10.5, weight: .bold))
                            .tracking(0.8)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Text("1-tap open")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)

                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(
                    isCollapsed
                        ? "Expand jump back into artifacts shelf, \(artifacts.count) recent artifacts"
                        : "Collapse jump back into artifacts shelf"
                )

                if !isCollapsed {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: 10) {
                            ForEach(artifacts) { artifact in
                                RecentArtifactShelfCard(
                                    artifact: artifact,
                                    loadThumbnail: loadThumbnail,
                                    onTap: {
                                        MeekerHaptics.lightTap()
                                        onTapArtifact(artifact)
                                    }
                                )
                            }
                        }
                        .padding(.vertical, 2)
                        .padding(.horizontal, 1)
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }
}

private struct RecentArtifactShelfCard: View {
    let artifact: UnifiedArtifactDescriptor
    let loadThumbnail: (_ reportId: String, _ assetId: String) async -> UIImage?
    let onTap: () -> Void

    @State private var thumbnail: UIImage?

    private var accent: Color {
        PeerArtifactPalette.accent(for: artifact.kind)
    }

    private var gradientColors: [Color] {
        PeerArtifactPalette.gradientColors(for: artifact.kind, visualThemeId: artifact.visualThemeId)
    }

    private var showDistinctBadge: Bool {
        let trimmed = artifact.badge.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.lowercased() != artifact.kind.shortLabel.lowercased()
    }

    var body: some View {
        Button(action: onTap) {
            ZStack {
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                } else {
                    LinearGradient(
                        colors: gradientColors,
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )

                    Image(systemName: artifact.kind.iconName)
                        .font(.system(size: 28, weight: .light))
                        .foregroundStyle(.white.opacity(0.14))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .trailing)
                        .padding(.trailing, 8)
                }

                LinearGradient(
                    colors: [
                        Color.black.opacity(0.32),
                        Color.black.opacity(0.16),
                        Color.black.opacity(0.84),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )

                VStack(alignment: .leading, spacing: 0) {
                    HStack(spacing: 4) {
                        HStack(spacing: 3) {
                            Image(systemName: artifact.kind.iconName)
                                .font(.system(size: 8.5, weight: .bold))
                            Text(artifact.kind.shortLabel)
                                .font(.system(size: 9, weight: .bold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(accent.opacity(0.88), in: Capsule())
                        .foregroundStyle(.white)

                        if showDistinctBadge {
                            Text(artifact.badge)
                                .font(.system(size: 8.5, weight: .bold))
                                .lineLimit(1)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 2.5)
                                .background(Color.black.opacity(0.55), in: Capsule())
                                .foregroundStyle(.white.opacity(0.92))
                        }

                        Spacer(minLength: 0)
                    }

                    Spacer(minLength: 4)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(artifact.title)
                            .font(.system(size: 11.5, weight: .bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Text(artifact.projectTitle)
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.76))
                            .lineLimit(1)
                    }
                }
                .padding(8)
            }
            .frame(width: 132, height: 80)
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(Color.white.opacity(0.18), lineWidth: 0.9)
            )
            .shadow(color: Color.black.opacity(0.12), radius: 4, y: 2)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(artifact.kind.displayName): \(artifact.title), from \(artifact.projectTitle)")
        .task(id: "\(artifact.id)|\(artifact.thumbnailAssetId ?? "")") {
            guard let assetId = artifact.thumbnailAssetId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !assetId.isEmpty else {
                thumbnail = nil
                return
            }
            thumbnail = await loadThumbnail(artifact.reportId, assetId)
        }
    }
}

// MARK: - Lightweight Flat Workspace Snapshots (Zero Release Stack Bloat)

private struct WorkspaceRunningJob: Identifiable, Sendable {
    let id: String
    let kind: PeerArtifactKind?
    let title: String
    let stage: String
    let progress: Int

    var accent: Color {
        if let kind {
            return PeerArtifactPalette.accent(for: kind)
        }
        return MeekerTheme.amber
    }

    var iconName: String {
        kind?.iconName ?? "sparkles"
    }
}

private struct WorkspaceProjectSnapshot: Sendable {
    let reportId: String?
    let title: String
    let subtitle: String?
    let originKind: ProjectOriginKind
    let abstract: String
    let keyMetrics: [WhitePaperMetric]
    let takeaways: [WorkspaceTakeaway]
    let updatedDateLabel: String
    let isResearchRunning: Bool
    let researchProgress: Int
    let researchStage: String
    let isEnrichingResearch: Bool
    let enrichStage: String
    let enrichError: String?
    let runningJobs: [WorkspaceRunningJob]
    let userSources: [UserSourceAttachment]
    let webSources: [GroundingSource]
    let shareUrl: String?
    let shareExpiresAt: String?
    let listenScript: String
    let fullAudioTitle: String
    let fullAudioSubtitle: String
    let fullAudioFormat: AudioProductionFormat
    let fullAudioReportId: String?

    var totalSourcesCount: Int {
        userSources.count + webSources.count
    }
}

private struct VideoLaunchInfo: Sendable {
    let reportId: String
    let assetId: String
    let title: String
    let subtitle: String
    let driveUrl: String?
    let chapters: [VideoChapter]
    let mode: VideoProductionMode
}

private struct VideoRefinePresentation: Identifiable, Sendable {
    let id: String
    let reportId: String
    let variantId: String?
    let title: String
    let mode: VideoProductionMode
    let theme: VisualThemePreset
    let aspectRatio: VideoAspectRatio
}

private struct ParallaxPlayerPresentation: Identifiable, Sendable {
    let id: String
    let reportId: String
    let variant: ParallaxStoryVariant
}

private struct InfographicLightboxPresentation: Identifiable, Sendable {
    let id: String
    let reportId: String
    let variants: [InfographicVariant]
    let initialVariantId: String?
    let fallbackDriveUrl: String?
}

private struct ArtifactCreatorPresentation: Identifiable {
    let id = UUID()
    let report: WhitePaperReport
    let initialKind: PeerArtifactKind
}

private struct WhitePaperReaderPresentation: Identifiable {
    let id = UUID()
    let report: WhitePaperReport
    let initialVariantId: String?
}

private struct AudioPlayerPresentation: Identifiable, Sendable {
    let id: String
    let reportId: String
    let title: String
    let subtitle: String
    let format: AudioProductionFormat
}

// MARK: - Single-Report @inline(never) Resolver (Zero Multi-Report Stack Frames)

@MainActor
private enum WorkspaceReportResolver {
    @inline(never)
    static func whitePaperReportId(for item: ActionItem, in model: MeekerAppModel) -> String? {
        model.whitePaperReport(for: item)?.id
    }

    @inline(never)
    static func videoReportId(for item: ActionItem, in model: MeekerAppModel) -> String? {
        model.videoReport(for: item)?.id
    }

    @inline(never)
    static func parallaxReportId(for item: ActionItem, in model: MeekerAppModel) -> String? {
        model.parallaxStoryReport(for: item)?.id
    }

    @inline(never)
    static func infographicReportId(for item: ActionItem, in model: MeekerAppModel) -> String? {
        model.infographicReport(for: item)?.id
    }

    @inline(never)
    static func slidesReportId(for item: ActionItem, in model: MeekerAppModel) -> String? {
        model.googleSlidesReport(for: item)?.id
    }

    @inline(never)
    static func sheetReportId(for item: ActionItem, in model: MeekerAppModel) -> String? {
        model.googleSheetReport(for: item)?.id
    }

    @inline(never)
    static func resolveWorkspaceReportId(for item: ActionItem, in model: MeekerAppModel) -> String? {
        if let id = whitePaperReportId(for: item, in: model) { return id }
        if let id = videoReportId(for: item, in: model) { return id }
        if let id = parallaxReportId(for: item, in: model) { return id }
        if let id = infographicReportId(for: item, in: model) { return id }
        if let id = slidesReportId(for: item, in: model) { return id }
        if let id = sheetReportId(for: item, in: model) { return id }
        if let raw = item.whitePaperId?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return raw
        }
        return nil
    }

    @inline(never)
    static func cachedWorkspaceReportId(
        for item: ActionItem,
        preferredReportId: String? = nil,
        in model: MeekerAppModel
    ) -> String? {
        if let preferred = preferredReportId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !preferred.isEmpty,
           model.whitePaperReports.index(forKey: preferred) != nil {
            return preferred
        }
        guard let reportId = resolveWorkspaceReportId(for: item, in: model),
              model.whitePaperReports.index(forKey: reportId) != nil else {
            return nil
        }
        return reportId
    }

    @inline(never)
    static func resolveWorkspaceReport(
        for item: ActionItem,
        preferredReportId: String? = nil,
        in model: MeekerAppModel
    ) -> WhitePaperReport? {
        guard let reportId = cachedWorkspaceReportId(
            for: item,
            preferredReportId: preferredReportId,
            in: model
        ) else {
            return nil
        }
        return model.whitePaperReports[reportId]
    }

    @inline(never)
    private static func synthesizeFallbackReport(
        for item: ActionItem,
        preferredReportId: String?,
        in model: MeekerAppModel
    ) -> WhitePaperReport {
        let safeId = item.id.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        let fallbackId = preferredReportId ?? item.whitePaperId ?? String("wp_\(safeId)".prefix(64))
        let markdown = item.detailedAnswer ?? item.condensedAnswer ?? item.notes
        let wordCount = MarkdownExporter.wordCount(markdown)
        let webSources = item.sources ?? []
        let userCount = item.userSourceCount ?? 0
        let inferredOrigin: String
        if userCount > 0 && webSources.isEmpty {
            inferredOrigin = ProjectOriginKind.userSources.rawValue
        } else if userCount > 0 && !webSources.isEmpty {
            inferredOrigin = ProjectOriginKind.hybrid.rawValue
        } else {
            inferredOrigin = ProjectOriginKind.webResearch.rawValue
        }
        return WhitePaperReport(
            id: fallbackId,
            userId: model.cloudSettings.userId,
            actionItemId: item.id,
            query: item.title,
            title: item.title,
            abstract: item.condensedAnswer ?? item.notes,
            markdown: markdown,
            sources: webSources,
            style: model.preferences.reportStyle,
            status: item.whitePaperStatus ?? .completed,
            stageLabel: item.whitePaperStage ?? "Complete",
            progressPercent: item.whitePaperProgress ?? 100,
            wordCount: wordCount,
            estimatedReadMinutes: max(1, Int((Double(max(1, wordCount)) / 220.0).rounded(.up))),
            originKind: inferredOrigin,
            createdAt: item.createdAt,
            updatedAt: item.updatedAt
        )
    }

    @inline(never)
    static func resolveOrSynthesizeReport(
        for item: ActionItem,
        preferredReportId: String? = nil,
        in model: MeekerAppModel
    ) -> WhitePaperReport {
        if let cachedId = cachedWorkspaceReportId(
            for: item,
            preferredReportId: preferredReportId,
            in: model
        ), let existing = model.whitePaperReports[cachedId] {
            return existing
        }
        return synthesizeFallbackReport(
            for: item,
            preferredReportId: preferredReportId,
            in: model
        )
    }

    @inline(never)
    static func combineReportObservation(reportId: String?, in model: MeekerAppModel, into hasher: inout Hasher) {
        guard let reportId, let r = model.whitePaperReports[reportId] else { return }
        hasher.combine(r.id)
        hasher.combine(r.updatedAt)
        hasher.combine(r.status.rawValue)
        hasher.combine(r.progressPercent)
        hasher.combine(r.stageLabel)
        hasher.combine(r.originKind)
        hasher.combine(r.enrichStatus)
        hasher.combine(r.enrichStage)
        hasher.combine(r.enrichError)
        hasher.combine(r.whitePaperVariantStatus)
        hasher.combine(r.whitePaperVariantProgress)
        hasher.combine(r.whitePaperVariantStage)
        let wpVars = r.whitePaperVariants ?? []
        hasher.combine(wpVars.count)
        hasher.combine(wpVars.last?.id)
        hasher.combine(r.videoStatus?.rawValue)
        hasher.combine(r.videoProgress)
        hasher.combine(r.videoStage)
        let vidVars = r.videoVariants ?? []
        hasher.combine(vidVars.count)
        hasher.combine(vidVars.last?.id)
        hasher.combine(r.parallaxStoryStatus)
        hasher.combine(r.parallaxStoryProgress)
        hasher.combine(r.parallaxStoryStage)
        let psVars = r.parallaxStoryVariants ?? []
        hasher.combine(psVars.count)
        hasher.combine(psVars.last?.id)
        hasher.combine(r.infographicStatus?.rawValue)
        hasher.combine(r.infographicProgress)
        hasher.combine(r.infographicStage)
        let infVars = r.infographicVariants ?? []
        hasher.combine(infVars.count)
        hasher.combine(infVars.last?.id)
        hasher.combine(r.googleSlidesStatus?.rawValue)
        hasher.combine(r.googleSlidesProgress)
        hasher.combine(r.googleSlidesStage)
        let slVars = r.slidesVariants ?? []
        hasher.combine(slVars.count)
        hasher.combine(slVars.last?.id)
        hasher.combine(r.googleSheetStatus?.rawValue)
        hasher.combine(r.googleSheetProgress)
        hasher.combine(r.googleSheetStage)
        hasher.combine(r.googleSheetUrl)
        let docVars = r.googleDocVariants ?? []
        hasher.combine(docVars.count)
        hasher.combine(r.googleDocUrl)
        hasher.combine(r.fullAudioStatus?.rawValue)
        hasher.combine(r.fullAudioProgress)
        hasher.combine(r.fullAudioStage)
        let uSources = r.userSources ?? []
        hasher.combine(uSources.count)
        hasher.combine(uSources.last?.id)
        hasher.combine(r.sources.count)
        hasher.combine(r.shareUrl)
    }

    @inline(never)
    static func computeLiveFingerprint(for item: ActionItem, in model: MeekerAppModel?) -> Int {
        var hasher = Hasher()
        hasher.combine(item.updatedAt)
        hasher.combine(item.status.rawValue)
        hasher.combine(item.whitePaperId)
        hasher.combine(item.whitePaperStatus?.rawValue)
        hasher.combine(item.whitePaperProgress)
        hasher.combine(item.videoStatus?.rawValue)
        hasher.combine(item.videoProgress)
        hasher.combine(item.videoVariantCount)
        hasher.combine(item.parallaxStoryStatus)
        hasher.combine(item.parallaxStoryCount)
        hasher.combine(item.infographicStatus?.rawValue)
        hasher.combine(item.infographicProgress)
        hasher.combine(item.infographicVariantCount)
        hasher.combine(item.googleSlidesStatus?.rawValue)
        hasher.combine(item.googleSlidesProgress)
        hasher.combine(item.slidesVariantCount)
        hasher.combine(item.googleSheetStatus?.rawValue)
        hasher.combine(item.googleSheetProgress)
        hasher.combine(item.googleDocVariantCount)
        hasher.combine(item.fullAudioStatus?.rawValue)
        hasher.combine(item.fullAudioProgress)
        hasher.combine(item.userSourceCount)
        if let model {
            let ids: [String?] = [
                whitePaperReportId(for: item, in: model),
                videoReportId(for: item, in: model),
                parallaxReportId(for: item, in: model),
                infographicReportId(for: item, in: model),
                slidesReportId(for: item, in: model),
                sheetReportId(for: item, in: model),
            ]
            var seen = Set<String>()
            for id in ids {
                if let id, seen.insert(id).inserted {
                    combineReportObservation(reportId: id, in: model, into: &hasher)
                }
            }
            hasher.combine(model.infographicImageCache.count)
            hasher.combine(model.videoThumbnailCache.count)
        }
        return hasher.finalize()
    }

    @inline(never)
    private static func collectRunningJobs(
        from reportId: String,
        in model: MeekerAppModel,
        into jobs: inout [WorkspaceRunningJob],
        seenKinds: inout Set<String>
    ) {
        guard let r = model.whitePaperReports[reportId] else { return }

        if r.isWhitePaperVariantRunning, seenKinds.insert("wp_variant").inserted {
            let pct = max(4, min(99, r.whitePaperVariantProgress ?? 12))
            let stage = r.whitePaperVariantStage?.trimmingCharacters(in: .whitespacesAndNewlines)
            jobs.append(
                WorkspaceRunningJob(
                    id: "\(reportId)-wpv",
                    kind: .whitePaper,
                    title: "Writing White Paper",
                    stage: (stage?.isEmpty == false) ? stage! : "Drafting illustrated White Paper...",
                    progress: pct
                )
            )
        } else if r.status.isInProgress, seenKinds.insert("wp_primary").inserted {
            let pct = max(4, min(99, r.progressPercent))
            let stage = r.stageLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            jobs.append(
                WorkspaceRunningJob(
                    id: "\(reportId)-wp",
                    kind: .whitePaper,
                    title: "Researching & Writing",
                    stage: stage.isEmpty ? "Building grounded project brief..." : stage,
                    progress: pct
                )
            )
        }

        if r.isGeneratingVideo, seenKinds.insert("video").inserted {
            let pct = max(4, min(99, r.videoProgress ?? 10))
            let stage = r.videoStage?.trimmingCharacters(in: .whitespacesAndNewlines)
            jobs.append(
                WorkspaceRunningJob(
                    id: "\(reportId)-video",
                    kind: .video,
                    title: "Rendering Video",
                    stage: (stage?.isEmpty == false) ? stage! : "Scripting & rendering video scenes...",
                    progress: pct
                )
            )
        }

        if r.isParallaxStoryRunning, seenKinds.insert("parallax").inserted {
            let pct = max(4, min(99, r.parallaxStoryProgress ?? 10))
            let stage = r.parallaxStoryStage?.trimmingCharacters(in: .whitespacesAndNewlines)
            jobs.append(
                WorkspaceRunningJob(
                    id: "\(reportId)-parallax",
                    kind: .parallaxStory,
                    title: "Building 2.5D Story",
                    stage: (stage?.isEmpty == false) ? stage! : "Rendering 3-plane 4K RGBA depth layers...",
                    progress: pct
                )
            )
        }

        if r.isGeneratingInfographic, seenKinds.insert("infographic").inserted {
            let pct = max(4, min(99, r.infographicProgress ?? 10))
            let stage = r.infographicStage?.trimmingCharacters(in: .whitespacesAndNewlines)
            jobs.append(
                WorkspaceRunningJob(
                    id: "\(reportId)-infographic",
                    kind: .infographic,
                    title: "Designing 4K Poster",
                    stage: (stage?.isEmpty == false) ? stage! : "Rendering 4K Nano Banana infographic...",
                    progress: pct
                )
            )
        }

        if r.isGeneratingGoogleSlides, seenKinds.insert("slides").inserted {
            let pct = max(4, min(99, r.googleSlidesProgress ?? 10))
            let stage = r.googleSlidesStage?.trimmingCharacters(in: .whitespacesAndNewlines)
            jobs.append(
                WorkspaceRunningJob(
                    id: "\(reportId)-slides",
                    kind: .slides,
                    title: "Building Slides Deck",
                    stage: (stage?.isEmpty == false) ? stage! : "Designing slides & speaker notes...",
                    progress: pct
                )
            )
        }

        if r.isGeneratingFullAudio, seenKinds.insert("audio").inserted {
            let pct = max(4, min(99, r.fullAudioProgress ?? 8))
            let stage = r.fullAudioStage?.trimmingCharacters(in: .whitespacesAndNewlines)
            let isPodcast = r.fullAudioFormat == .podcast
            jobs.append(
                WorkspaceRunningJob(
                    id: "\(reportId)-audio",
                    kind: .audio,
                    title: isPodcast ? "Producing 2-Host Podcast" : "Narrating Audiobook",
                    stage: (stage?.isEmpty == false)
                        ? stage!
                        : (isPodcast ? "Recording studio podcast hosts..." : "Narrating audio chapters..."),
                    progress: pct
                )
            )
        }

        if r.isEnrichingResearch, seenKinds.insert("enrich").inserted {
            let stage = r.enrichStage?.trimmingCharacters(in: .whitespacesAndNewlines)
            jobs.append(
                WorkspaceRunningJob(
                    id: "\(reportId)-enrich",
                    kind: nil,
                    title: "Enriching with Web Research",
                    stage: (stage?.isEmpty == false) ? stage! : "Adding grounded Google Search citations...",
                    progress: 38
                )
            )
        }

        if r.isGeneratingGoogleSheet, seenKinds.insert("sheet").inserted {
            let pct = max(4, min(99, r.googleSheetProgress ?? 10))
            let stage = r.googleSheetStage?.trimmingCharacters(in: .whitespacesAndNewlines)
            jobs.append(
                WorkspaceRunningJob(
                    id: "\(reportId)-sheet",
                    kind: .googleSheet,
                    title: "Building Google Sheet",
                    stage: (stage?.isEmpty == false) ? stage! : "Structuring workbook tabs & formulas...",
                    progress: pct
                )
            )
        }
    }

    @inline(never)
    private static func buildListenScript(
        title: String,
        abstract: String,
        fallbackItem: ActionItem
    ) -> String {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanAbstract = abstract.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanAbstract.isEmpty {
            return cleanTitle.isEmpty ? cleanAbstract : "\(cleanTitle). \(cleanAbstract)"
        }
        return AudioBriefPlayer.researchScript(for: fallbackItem, whitePaper: nil)
    }

    @inline(never)
    private static func buildSnapshotFromCachedReport(
        reportId: String,
        item: ActionItem,
        runningJobs: [WorkspaceRunningJob],
        in model: MeekerAppModel
    ) -> WorkspaceProjectSnapshot? {
        guard let report = model.whitePaperReports[reportId] else { return nil }
        let title = report.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? item.title
            : report.title
        let subtitle: String? = {
            let raw = report.subtitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return raw.isEmpty ? nil : raw
        }()
        let abstract: String = {
            let repAbs = report.abstract.trimmingCharacters(in: .whitespacesAndNewlines)
            if !repAbs.isEmpty { return repAbs }
            let condensed = item.condensedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !condensed.isEmpty { return condensed }
            return item.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        }()
        let metrics = report.keyMetrics ?? []
        let takeaways = WorkspaceFormatters.distillKeyTakeaways(
            markdown: report.markdown,
            fallbackAnswer: item.detailedAnswer ?? item.condensedAnswer,
            abstract: abstract
        )
        let uSources = report.userSources ?? []
        let webSources = report.sources.isEmpty ? (item.sources ?? []) : report.sources
        let originKind = report.effectiveOriginKind
        let isResearchRunning = report.status.isInProgress || item.isBackgroundResearching
        let researchPct = max(4, min(99, report.progressPercent > 0 ? report.progressPercent : (item.whitePaperProgress ?? 12)))
        let researchStage: String = {
            let raw = report.stageLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            if !raw.isEmpty { return raw }
            return item.whitePaperStage ?? "Researching grounded facts & sources..."
        }()
        let isEnriching = report.isEnrichingResearch
        let enrichStage: String = {
            let raw = report.enrichStage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return raw.isEmpty ? "Running grounded Google Search enrichment..." : raw
        }()

        let audioFormat = report.fullAudioFormat ?? item.fullAudioFormat ?? .audiobook
        let audioSubtitle: String = {
            var parts: [String] = [audioFormat.displayName]
            if let voice = report.fullAudioVoiceName, !voice.isEmpty {
                if audioFormat == .podcast, let cohost = report.fullAudioCohostVoiceName, !cohost.isEmpty {
                    parts.append("\(voice) & \(cohost)")
                } else {
                    parts.append(voice)
                }
            }
            if let dur = report.formattedFullAudioDuration {
                parts.append(dur)
            }
            return parts.joined(separator: " · ")
        }()
        let listenScript = buildListenScript(title: title, abstract: abstract, fallbackItem: item)

        return WorkspaceProjectSnapshot(
            reportId: report.id,
            title: title,
            subtitle: subtitle,
            originKind: originKind,
            abstract: abstract,
            keyMetrics: metrics,
            takeaways: takeaways,
            updatedDateLabel: String(report.updatedAt.prefix(10)),
            isResearchRunning: isResearchRunning,
            researchProgress: researchPct,
            researchStage: researchStage,
            isEnrichingResearch: isEnriching,
            enrichStage: enrichStage,
            enrichError: report.enrichError,
            runningJobs: runningJobs,
            userSources: uSources,
            webSources: webSources,
            shareUrl: report.shareUrl,
            shareExpiresAt: report.shareExpiresAt,
            listenScript: listenScript,
            fullAudioTitle: title,
            fullAudioSubtitle: audioSubtitle,
            fullAudioFormat: audioFormat,
            fullAudioReportId: report.hasCompletedFullAudio ? report.id : nil
        )
    }

    @inline(never)
    static func buildSnapshot(for item: ActionItem, in model: MeekerAppModel?) -> WorkspaceProjectSnapshot {
        var jobs: [WorkspaceRunningJob] = []
        var seenKinds = Set<String>()

        if let model {
            let candidateIds: [String?] = [
                whitePaperReportId(for: item, in: model),
                videoReportId(for: item, in: model),
                parallaxReportId(for: item, in: model),
                infographicReportId(for: item, in: model),
                slidesReportId(for: item, in: model),
                sheetReportId(for: item, in: model),
            ]
            var seenIds = Set<String>()
            for id in candidateIds {
                if let id, seenIds.insert(id).inserted {
                    collectRunningJobs(from: id, in: model, into: &jobs, seenKinds: &seenKinds)
                }
            }
        }

        // Fallback job indicators directly from ActionItem metadata before report hydration finishes
        if item.isGeneratingVideo, seenKinds.insert("video").inserted {
            jobs.append(WorkspaceRunningJob(id: "\(item.id)-vid", kind: .video, title: "Rendering Video", stage: "Generating narrated video...", progress: max(4, min(99, item.videoProgress ?? 10))))
        }
        if item.isGeneratingParallaxStory, seenKinds.insert("parallax").inserted {
            jobs.append(WorkspaceRunningJob(id: "\(item.id)-ps", kind: .parallaxStory, title: "Building 2.5D Story", stage: "Rendering 3-plane depth chapters...", progress: 18))
        }
        if item.isGeneratingInfographic, seenKinds.insert("infographic").inserted {
            jobs.append(WorkspaceRunningJob(id: "\(item.id)-inf", kind: .infographic, title: "Designing 4K Poster", stage: "Rendering 4K Nano Banana infographic...", progress: max(4, min(99, item.infographicProgress ?? 10))))
        }
        if item.isGeneratingGoogleSlides, seenKinds.insert("slides").inserted {
            jobs.append(WorkspaceRunningJob(id: "\(item.id)-sl", kind: .slides, title: "Building Slides Deck", stage: "Designing slides & speaker notes...", progress: max(4, min(99, item.googleSlidesProgress ?? 10))))
        }
        if item.isGeneratingFullAudio, seenKinds.insert("audio").inserted {
            jobs.append(WorkspaceRunningJob(id: "\(item.id)-aud", kind: .audio, title: "Rendering Audio", stage: "Synthesizing full studio narration...", progress: max(4, min(99, item.fullAudioProgress ?? 10))))
        }
        if item.isGeneratingGoogleSheet, seenKinds.insert("sheet").inserted {
            jobs.append(WorkspaceRunningJob(id: "\(item.id)-sh", kind: .googleSheet, title: "Building Google Sheet", stage: "Structuring workbook & formulas...", progress: max(4, min(99, item.googleSheetProgress ?? 10))))
        }

        if let model, let cachedId = cachedWorkspaceReportId(for: item, in: model) {
            if let snap = buildSnapshotFromCachedReport(
                reportId: cachedId,
                item: item,
                runningJobs: jobs,
                in: model
            ) {
                return snap
            }
        }

        let abstract: String = {
            let condensed = item.condensedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !condensed.isEmpty { return condensed }
            return item.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        }()
        let webSources = item.sources ?? []
        let uCount = item.userSourceCount ?? 0
        let originKind: ProjectOriginKind
        if uCount > 0 && webSources.isEmpty {
            originKind = .userSources
        } else if uCount > 0 && !webSources.isEmpty {
            originKind = .hybrid
        } else {
            originKind = .webResearch
        }
        let takeaways = WorkspaceFormatters.distillKeyTakeaways(
            markdown: item.detailedAnswer ?? "",
            fallbackAnswer: item.condensedAnswer,
            abstract: abstract
        )
        let isRunning = item.isBackgroundResearching || item.isWhitePaperGenerating
        let listenScript = AudioBriefPlayer.researchScript(for: item, whitePaper: nil)
        let audioFormat = item.fullAudioFormat ?? .audiobook

        return WorkspaceProjectSnapshot(
            reportId: item.whitePaperId,
            title: item.title,
            subtitle: nil,
            originKind: originKind,
            abstract: abstract,
            keyMetrics: [],
            takeaways: takeaways,
            updatedDateLabel: String(item.updatedAt.prefix(10)),
            isResearchRunning: isRunning,
            researchProgress: max(5, min(99, item.whitePaperProgress ?? 12)),
            researchStage: item.whitePaperStage ?? "Researching grounded sources...",
            isEnrichingResearch: false,
            enrichStage: "",
            enrichError: nil,
            runningJobs: jobs,
            userSources: [],
            webSources: webSources,
            shareUrl: nil,
            shareExpiresAt: nil,
            listenScript: listenScript,
            fullAudioTitle: item.title,
            fullAudioSubtitle: audioFormat.displayName,
            fullAudioFormat: audioFormat,
            fullAudioReportId: nil
        )
    }

    @inline(never)
    static func resolveVideoLaunchInfo(
        for artifact: UnifiedArtifactDescriptor,
        fallbackTitle: String,
        in model: MeekerAppModel
    ) -> VideoLaunchInfo {
        if let r = model.whitePaperReports[artifact.reportId] {
            let variants = r.resolvedVideoVariants
            if let matched = variants.first(where: { $0.id == artifact.variantId || $0.assetId == artifact.variantId })
                ?? variants.last {
                var parts: [String] = [matched.visualTheme.shortName, matched.mode.shortName, matched.aspectRatio.shortName]
                if let dur = matched.formattedDuration { parts.append(dur) }
                let matchedChapters = matched.chapters ?? []
                let chapters = !matchedChapters.isEmpty ? matchedChapters : (r.videoChapters ?? [])
                return VideoLaunchInfo(
                    reportId: r.id,
                    assetId: matched.assetId,
                    title: matched.title.isEmpty ? fallbackTitle : matched.title,
                    subtitle: parts.joined(separator: " · "),
                    driveUrl: matched.driveUrl ?? r.videoDriveUrl,
                    chapters: chapters,
                    mode: matched.mode
                )
            }
            return VideoLaunchInfo(
                reportId: r.id,
                assetId: r.videoAssetId ?? artifact.variantId,
                title: artifact.title.isEmpty ? fallbackTitle : artifact.title,
                subtitle: artifact.subtitle,
                driveUrl: r.videoDriveUrl ?? artifact.externalURL,
                chapters: r.videoChapters ?? [],
                mode: r.videoMode ?? .explainer
            )
        }
        return VideoLaunchInfo(
            reportId: artifact.reportId,
            assetId: artifact.variantId,
            title: artifact.title.isEmpty ? fallbackTitle : artifact.title,
            subtitle: artifact.subtitle,
            driveUrl: artifact.externalURL,
            chapters: [],
            mode: .explainer
        )
    }

    @inline(never)
    private static func extractVideoRefineData(
        reportId: String,
        in model: MeekerAppModel
    ) -> (variants: [VideoVariant], fallbackTitle: String?, mode: VideoProductionMode?, themeId: String?, style: ReportStyle, aspect: VideoAspectRatio?)? {
        guard let r = model.whitePaperReports[reportId] else { return nil }
        return (r.resolvedVideoVariants, r.videoTitle, r.videoMode, r.videoThemeId, r.videoStyle ?? r.style, r.videoAspectRatio)
    }

    @inline(never)
    static func resolveVideoRefinePresentation(
        for artifact: UnifiedArtifactDescriptor,
        fallbackTitle: String,
        in model: MeekerAppModel
    ) -> VideoRefinePresentation {
        if let data = extractVideoRefineData(reportId: artifact.reportId, in: model) {
            if let matched = data.variants.first(where: { $0.id == artifact.variantId || $0.assetId == artifact.variantId })
                ?? data.variants.last {
                return VideoRefinePresentation(
                    id: "\(artifact.reportId)-\(matched.id)",
                    reportId: artifact.reportId,
                    variantId: matched.id,
                    title: matched.title.isEmpty ? fallbackTitle : matched.title,
                    mode: matched.mode,
                    theme: matched.visualTheme,
                    aspectRatio: matched.aspectRatio
                )
            }
            let theme = VisualThemePreset.resolve(data.themeId, fallbackStyle: data.style)
            return VideoRefinePresentation(
                id: "\(artifact.reportId)-\(artifact.variantId)",
                reportId: artifact.reportId,
                variantId: artifact.variantId,
                title: data.fallbackTitle ?? fallbackTitle,
                mode: data.mode ?? .explainer,
                theme: theme,
                aspectRatio: data.aspect ?? .landscape
            )
        }
        let theme = VisualThemePreset.resolve(artifact.visualThemeId, fallbackStyle: .editorial)
        return VideoRefinePresentation(
            id: artifact.id,
            reportId: artifact.reportId,
            variantId: artifact.variantId,
            title: artifact.title.isEmpty ? fallbackTitle : artifact.title,
            mode: .explainer,
            theme: theme,
            aspectRatio: .landscape
        )
    }

    @inline(never)
    private static func extractParallaxVariants(
        reportId: String,
        in model: MeekerAppModel
    ) -> (variants: [ParallaxStoryVariant], activeId: String?)? {
        guard let r = model.whitePaperReports[reportId] else { return nil }
        return (r.parallaxStoryVariants ?? [], r.parallaxStoryActiveVariantId)
    }

    @inline(never)
    static func resolveParallaxPresentation(
        for artifact: UnifiedArtifactDescriptor,
        in model: MeekerAppModel
    ) -> ParallaxPlayerPresentation? {
        guard let data = extractParallaxVariants(reportId: artifact.reportId, in: model) else { return nil }
        let matched: ParallaxStoryVariant? = {
            if let exact = data.variants.first(where: { $0.id == artifact.variantId }) {
                return exact
            }
            if let activeId = data.activeId, let active = data.variants.first(where: { $0.id == activeId }) {
                return active
            }
            return data.variants.last
        }()
        guard let matched else { return nil }
        return ParallaxPlayerPresentation(
            id: "\(artifact.reportId)-\(matched.id)",
            reportId: artifact.reportId,
            variant: matched
        )
    }

    @inline(never)
    static func resolveAudioPlayerMeta(
        for item: ActionItem,
        preferredReportId: String?,
        in model: MeekerAppModel
    ) -> AudioPlayerPresentation {
        let fallbackId = preferredReportId ?? resolveWorkspaceReportId(for: item, in: model) ?? item.whitePaperId ?? "wp_\(item.id)"
        guard let cachedId = cachedWorkspaceReportId(for: item, preferredReportId: preferredReportId, in: model),
              let report = model.whitePaperReports[cachedId] else {
            let format = item.fullAudioFormat ?? .audiobook
            return AudioPlayerPresentation(
                id: fallbackId,
                reportId: fallbackId,
                title: item.title,
                subtitle: format.displayName,
                format: format
            )
        }
        let format = report.fullAudioFormat ?? item.fullAudioFormat ?? .audiobook
        var subtitleParts: [String] = [format.displayName]
        if let voice = report.fullAudioVoiceName, !voice.isEmpty {
            if format == .podcast, let cohost = report.fullAudioCohostVoiceName, !cohost.isEmpty {
                subtitleParts.append("\(voice) & \(cohost)")
            } else {
                subtitleParts.append(voice)
            }
        }
        if let dur = report.formattedFullAudioDuration {
            subtitleParts.append(dur)
        }
        let title = report.title.isEmpty ? item.title : report.title
        return AudioPlayerPresentation(
            id: report.id,
            reportId: report.id,
            title: title,
            subtitle: subtitleParts.joined(separator: " · "),
            format: format
        )
    }

    @inline(never)
    static func resolveInfographicLightbox(
        for artifact: UnifiedArtifactDescriptor,
        in model: MeekerAppModel
    ) -> InfographicLightboxPresentation? {
        guard let r = model.whitePaperReports[artifact.reportId] else { return nil }
        let variants = r.resolvedInfographicVariants
        guard !variants.isEmpty else { return nil }
        return InfographicLightboxPresentation(
            id: "\(r.id)-\(artifact.variantId)",
            reportId: r.id,
            variants: variants,
            initialVariantId: artifact.variantId,
            fallbackDriveUrl: r.infographicDriveUrl ?? artifact.externalURL
        )
    }

    @inline(never)
    static func loadWhitePaperCoverImage(
        reportId: String,
        assetId: String,
        in model: MeekerAppModel
    ) -> UIImage? {
        guard let r = model.whitePaperReports[reportId] else { return nil }
        if let asset = r.assets.first(where: { $0.id == assetId }) ?? r.coverAsset,
           let payload = model.whitePaperAssetPayload(reportId: reportId, asset: asset),
           let image = UIImage(data: payload.data) {
            return image
        }
        return nil
    }

    static func loadThumbnail(
        kind: PeerArtifactKind,
        reportId: String,
        assetId: String,
        in model: MeekerAppModel
    ) async -> UIImage? {
        let trimmedAsset = assetId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAsset.isEmpty else { return nil }
        switch kind {
        case .video:
            if let data = model.cachedVideoThumbnailData(reportId: reportId, assetId: trimmedAsset),
               let img = UIImage(data: data) {
                return img
            }
            if let data = try? await model.loadVideoThumbnailData(reportId: reportId, assetId: trimmedAsset, forceRefresh: false),
               let img = UIImage(data: data) {
                return img
            }
            return nil
        case .parallaxStory:
            return await model.loadParallaxStoryThumbnail(reportId: reportId, assetId: trimmedAsset)
        case .infographic:
            let cacheKey = MeekerAppModel.infographicCacheKey(reportId: reportId, assetId: trimmedAsset)
            if let data = model.infographicImageCache[cacheKey], let img = UIImage(data: data) {
                return img
            }
            if let data = try? await model.loadInfographicImageData(reportId: reportId, assetId: trimmedAsset, forceRefresh: false),
               let img = UIImage(data: data) {
                return img
            }
            return nil
        case .whitePaper:
            return loadWhitePaperCoverImage(reportId: reportId, assetId: trimmedAsset, in: model)
        case .audio, .slides, .googleDoc, .googleSheet:
            return nil
        }
    }
}

// MARK: - 2. Unified Project Workspace Sheet (Exported)

struct ProjectWorkspaceSheet: View {
    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    let item: ActionItem
    let initialLaunch: ProjectWorkspaceInitialLaunch
    var onRerunResearch: ((ResearchDepth) async -> Void)? = nil

    @State private var selectedTab: ProjectWorkspaceTab = .brief
    @State private var didApplyInitialLaunch = false
    @State private var pendingCreateKind: PeerArtifactKind?
    @State private var pendingOpenArtifact: UnifiedArtifactDescriptor?
    @State private var selectedStudioFilter: PeerArtifactKind? = nil
    @State private var loadingArtifactId: String? = nil
    @State private var isStartingEnrich = false
    @State private var isRefreshing = false
    @State private var workspaceError: String? = nil

    @State private var creatorPresentation: ArtifactCreatorPresentation?
    @State private var readerPresentation: WhitePaperReaderPresentation?
    @State private var videoPlayerPresentation: VideoPlayerPresentation?
    @State private var videoPlayerArtifact: UnifiedArtifactDescriptor?
    @State private var videoRefinePresentation: VideoRefinePresentation?
    @State private var parallaxPresentation: ParallaxPlayerPresentation?
    @State private var infographicLightboxPresentation: InfographicLightboxPresentation?
    @State private var audioPlayerPresentation: AudioPlayerPresentation?
    @State private var showImportSourceSheet = false
    @State private var showShareWebReaderSheet = false
    @State private var shareFileURL: URL?
    @State private var parallaxPlayerShareURL: URL?
    @State private var pendingDeleteArtifact: UnifiedArtifactDescriptor?

    init(
        item: ActionItem,
        initialLaunch: ProjectWorkspaceInitialLaunch = .defaultTab,
        onRerunResearch: ((ResearchDepth) async -> Void)? = nil
    ) {
        self.item = item
        self.initialLaunch = initialLaunch
        self.onRerunResearch = onRerunResearch
    }

    private var liveItem: ActionItem {
        appModel?.actionItems.first(where: { $0.id == item.id }) ?? item
    }

    private var hydrationTaskId: String {
        let current = liveItem
        let wpPhase = current.isWhitePaperGenerating ? "run" : (current.hasCompletedWhitePaper ? "done" : "none")
        let vidPhase = current.isGeneratingVideo ? "run" : (current.hasCompletedVideo ? "done" : "none")
        let psPhase = current.isGeneratingParallaxStory ? "run" : (current.hasCompletedParallaxStory ? "done" : "none")
        let infPhase = current.isGeneratingInfographic ? "run" : (current.hasCompletedInfographic ? "done" : "none")
        let slPhase = current.isGeneratingGoogleSlides ? "run" : (current.hasCompletedGoogleSlides ? "done" : "none")
        let shPhase = current.isGeneratingGoogleSheet ? "run" : (current.hasCompletedGoogleSheet ? "done" : "none")
        let audPhase = current.isGeneratingFullAudio ? "run" : (current.hasCompletedFullAudio ? "done" : "none")
        return "\(current.id)|\(current.whitePaperId ?? "")|\(wpPhase)|\(vidPhase)|\(psPhase)|\(infPhase)|\(slPhase)|\(shPhase)|\(audPhase)"
    }

    @inline(never)
    private func resolveUnifiedArtifacts(for current: ActionItem) -> [UnifiedArtifactDescriptor] {
        guard let appModel else { return [] }
        return appModel.unifiedArtifacts(for: current)
    }

    var body: some View {
        let current = liveItem
        let _ = WorkspaceReportResolver.computeLiveFingerprint(for: current, in: appModel)
        let snapshot = WorkspaceReportResolver.buildSnapshot(for: current, in: appModel)
        let artifacts = resolveUnifiedArtifacts(for: current)

        NavigationStack {
            VStack(spacing: 0) {
                WorkspaceSegmentedTabBar(
                    selectedTab: $selectedTab,
                    studioCount: artifacts.count,
                    sourcesCount: snapshot.totalSourcesCount,
                    hasRunningJobs: !snapshot.runningJobs.isEmpty
                )
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 10)
                .background(MeekerTheme.groupedBackground)

                Divider()
                    .opacity(0.45)

                workspaceTabBody(snapshot: snapshot, artifacts: artifacts)
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle(snapshot.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        MeekerHaptics.lightTap()
                        showShareWebReaderSheet = true
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.subheadline.weight(.semibold))
                    }
                    .accessibilityLabel("Share Web Reader link")

                    Menu {
                        Button {
                            MeekerHaptics.lightTap()
                            showImportSourceSheet = true
                        } label: {
                            Label("Import Source", systemImage: "paperclip.badge.ellipsis")
                        }

                        Button {
                            MeekerHaptics.lightTap()
                            refreshWorkspace()
                        } label: {
                            Label(isRefreshing ? "Refreshing..." : "Refresh", systemImage: "arrow.clockwise")
                        }
                        .disabled(isRefreshing)

                        if onRerunResearch != nil {
                            Button {
                                MeekerHaptics.lightTap()
                                rerunWebResearch()
                            } label: {
                                Label("Re-run Web Research", systemImage: "globe")
                            }
                            .disabled(isRefreshing)
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.subheadline.weight(.semibold))
                    }
                    .accessibilityLabel("More project options")
                }
            }
            .task(id: hydrationTaskId) {
                await hydrateWorkspace()
            }
            .onAppear {
                MeekerNotificationManager.shared.activeVisibleResearchItemId = item.id
                let hasEmptyAbstract = snapshot.abstract.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                applyInitialLaunchIfNeeded(
                    originKind: snapshot.originKind,
                    hasEmptyAbstract: hasEmptyAbstract,
                    hasArtifacts: !artifacts.isEmpty
                )
            }
            .onDisappear {
                if MeekerNotificationManager.shared.activeVisibleResearchItemId == item.id {
                    MeekerNotificationManager.shared.activeVisibleResearchItemId = nil
                }
                if AudioBriefPlayer.shared.activeItemId == "research-\(item.id)" {
                    AudioBriefPlayer.shared.stop()
                }
            }
            .modifier(
                WorkspacePrimaryModalsModifier(
                    appModel: appModel,
                    liveItem: liveItem,
                    snapshot: snapshot,
                    creatorPresentation: $creatorPresentation,
                    readerPresentation: $readerPresentation,
                    videoRefinePresentation: $videoRefinePresentation,
                    audioPlayerPresentation: $audioPlayerPresentation,
                    showImportSourceSheet: $showImportSourceSheet,
                    showShareWebReaderSheet: $showShareWebReaderSheet,
                    shareFileURL: $shareFileURL,
                    pendingDeleteArtifact: $pendingDeleteArtifact,
                    onPresentCreator: { kind in presentArtifactCreator(initialKind: kind) },
                    onPerformVideoRefinement: { target, req in try await performVideoRefinement(target: target, request: req) },
                    onConfirmDelete: { artifact in confirmDeleteArtifact(artifact) }
                )
            )
            .modifier(
                WorkspaceMediaCoversModifier(
                    appModel: appModel,
                    liveItem: liveItem,
                    videoPlayerPresentation: $videoPlayerPresentation,
                    videoPlayerArtifact: $videoPlayerArtifact,
                    parallaxPresentation: $parallaxPresentation,
                    parallaxPlayerShareURL: $parallaxPlayerShareURL,
                    infographicLightboxPresentation: $infographicLightboxPresentation,
                    onPresentCreator: { kind in presentArtifactCreator(initialKind: kind) },
                    onPresentVideoRefine: { artifact in presentVideoRefine(for: artifact) },
                    onShareParallaxStory: { reportId in shareParallaxStory(reportId: reportId) }
                )
            )
        }
    }

    @ViewBuilder
    private func workspaceTabBody(
        snapshot: WorkspaceProjectSnapshot,
        artifacts: [UnifiedArtifactDescriptor]
    ) -> some View {
        switch selectedTab {
        case .brief:
            WorkspaceBriefTabView(
                itemId: liveItem.id,
                snapshot: snapshot,
                firstWhitePaperArtifact: artifacts.first(where: { $0.kind == .whitePaper }),
                isStartingEnrich: isStartingEnrich,
                errorBanner: workspaceError,
                onTapQuickCreate: { kind in
                    presentArtifactCreator(initialKind: kind)
                },
                onTapEnrichWebResearch: {
                    triggerEnrichWebResearch(reportId: snapshot.reportId)
                },
                onTapOpenWhitePaper: { wpArtifact in
                    openArtifact(wpArtifact)
                }
            )
        case .studio:
            WorkspaceStudioTabView(
                snapshot: snapshot,
                artifacts: artifacts,
                selectedFilter: $selectedStudioFilter,
                loadingArtifactId: loadingArtifactId,
                errorBanner: workspaceError,
                loadThumbnail: { artifact in
                    guard let appModel, let assetId = artifact.thumbnailAssetId else { return nil }
                    return await WorkspaceReportResolver.loadThumbnail(
                        kind: artifact.kind,
                        reportId: artifact.reportId,
                        assetId: assetId,
                        in: appModel
                    )
                },
                onOpenArtifact: { artifact in
                    openArtifact(artifact)
                },
                onCreateArtifact: { kind in
                    presentArtifactCreator(initialKind: kind)
                },
                onRefineVideo: { artifact in
                    presentVideoRefine(for: artifact)
                },
                onDeleteArtifact: { artifact in
                    pendingDeleteArtifact = artifact
                },
                onOpenAudioPlayer: {
                    openAudioPlayer(preferredReportId: snapshot.fullAudioReportId ?? snapshot.reportId)
                }
            )
        case .sources:
            WorkspaceSourcesTabView(
                snapshot: snapshot,
                isStartingEnrich: isStartingEnrich,
                onTapImportSource: {
                    MeekerHaptics.lightTap()
                    showImportSourceSheet = true
                },
                onDeleteUserSource: { sourceId in
                    deleteUserSource(sourceId: sourceId, reportId: snapshot.reportId)
                },
                onTapEnrichWebResearch: {
                    triggerEnrichWebResearch(reportId: snapshot.reportId)
                }
            )
        }
    }

    // MARK: - Lifecycle & Launch Routing

    @inline(never)
    private func applyInitialLaunchIfNeeded(
        originKind: ProjectOriginKind,
        hasEmptyAbstract: Bool,
        hasArtifacts: Bool
    ) {
        guard !didApplyInitialLaunch else { return }
        didApplyInitialLaunch = true

        switch initialLaunch {
        case .tab(let tab):
            selectedTab = tab
        case .createArtifact(let kind):
            selectedTab = .studio
            if appModel != nil {
                presentArtifactCreator(initialKind: kind)
            } else {
                pendingCreateKind = kind
            }
        case .openArtifact(let artifact):
            selectedTab = .studio
            let isReady = (appModel?.whitePaperReports.index(forKey: artifact.reportId) != nil)
                || (artifact.externalURL != nil)
            if isReady {
                openArtifact(artifact)
            } else {
                pendingOpenArtifact = artifact
            }
        case .defaultTab:
            if hasArtifacts && originKind == .userSources && hasEmptyAbstract {
                selectedTab = .studio
            } else {
                selectedTab = .brief
            }
        }
    }

    private func hydrateWorkspace() async {
        guard let appModel else { return }
        let current = liveItem
        await appModel.loadWhitePaperReport(for: current)

        if let pendingKind = pendingCreateKind {
            pendingCreateKind = nil
            presentArtifactCreator(initialKind: pendingKind)
        } else if let pendingArtifact = pendingOpenArtifact {
            pendingOpenArtifact = nil
            openArtifact(pendingArtifact)
        }
    }

    private func refreshWorkspace() {
        guard !isRefreshing, let appModel else { return }
        isRefreshing = true
        workspaceError = nil
        let target = liveItem
        Task {
            defer { isRefreshing = false }
            await appModel.loadWhitePaperReport(for: target)
        }
    }

    private func rerunWebResearch() {
        guard !isRefreshing, let onRerunResearch else { return }
        isRefreshing = true
        workspaceError = nil
        Task {
            defer { isRefreshing = false }
            await onRerunResearch(.brief)
        }
    }

    // MARK: - Actions & Launchers

    @inline(never)
    private func presentArtifactCreator(initialKind: PeerArtifactKind) {
        guard let appModel else { return }
        MeekerHaptics.lightTap()
        let report = WorkspaceReportResolver.resolveOrSynthesizeReport(for: liveItem, in: appModel)
        creatorPresentation = ArtifactCreatorPresentation(report: report, initialKind: initialKind)
    }

    @inline(never)
    private func openArtifact(_ artifact: UnifiedArtifactDescriptor) {
        workspaceError = nil
        appModel?.recordArtifactOpened(artifact)

        switch artifact.kind {
        case .whitePaper:
            guard let appModel else { return }
            let report = WorkspaceReportResolver.resolveOrSynthesizeReport(
                for: liveItem,
                preferredReportId: artifact.reportId,
                in: appModel
            )
            readerPresentation = WhitePaperReaderPresentation(
                report: report,
                initialVariantId: artifact.variantId
            )

        case .video:
            launchVideoArtifact(artifact)

        case .parallaxStory:
            guard let appModel else { return }
            if let presentation = WorkspaceReportResolver.resolveParallaxPresentation(for: artifact, in: appModel) {
                parallaxPresentation = presentation
            } else {
                Task {
                    await appModel.loadWhitePaperReport(for: liveItem)
                    if let loaded = WorkspaceReportResolver.resolveParallaxPresentation(for: artifact, in: appModel) {
                        parallaxPresentation = loaded
                    } else {
                        MeekerHaptics.warning()
                        workspaceError = "2.5D Story is still syncing — try again in a moment."
                    }
                }
            }

        case .audio:
            openAudioPlayer(preferredReportId: artifact.reportId)

        case .infographic:
            guard let appModel else { return }
            if let payload = WorkspaceReportResolver.resolveInfographicLightbox(for: artifact, in: appModel) {
                infographicLightboxPresentation = payload
            } else {
                Task {
                    await appModel.loadWhitePaperReport(for: liveItem)
                    if let loaded = WorkspaceReportResolver.resolveInfographicLightbox(for: artifact, in: appModel) {
                        infographicLightboxPresentation = loaded
                    } else {
                        MeekerHaptics.warning()
                        workspaceError = "4K Infographic is still syncing — try again in a moment."
                    }
                }
            }

        case .slides, .googleDoc, .googleSheet:
            if let raw = artifact.externalURL?.trimmingCharacters(in: .whitespacesAndNewlines),
               !raw.isEmpty,
               let url = URL(string: raw) {
                openURL(url)
            } else {
                MeekerHaptics.warning()
                workspaceError = "Link for \(artifact.kind.displayName) is not ready yet."
            }
        }
    }

    @inline(never)
    private func launchVideoArtifact(_ artifact: UnifiedArtifactDescriptor) {
        guard let appModel, loadingArtifactId == nil else { return }
        loadingArtifactId = artifact.id
        AudioBriefPlayer.shared.stop()

        let info = WorkspaceReportResolver.resolveVideoLaunchInfo(
            for: artifact,
            fallbackTitle: liveItem.title,
            in: appModel
        )

        Task {
            defer {
                if loadingArtifactId == artifact.id {
                    loadingArtifactId = nil
                }
            }
            do {
                let localURL: URL
                if let cached = appModel.cachedVideoFileURL(reportId: info.reportId, assetId: info.assetId),
                   FileManager.default.fileExists(atPath: cached.path) {
                    localURL = cached
                } else {
                    localURL = try await appModel.loadVideoFileURL(
                        reportId: info.reportId,
                        assetId: info.assetId,
                        forceRefresh: false
                    )
                }
                videoPlayerArtifact = artifact
                videoPlayerPresentation = VideoPlayerPresentation(
                    id: "\(info.reportId)-\(artifact.variantId)",
                    url: localURL,
                    title: info.title,
                    subtitle: info.subtitle,
                    driveUrl: info.driveUrl,
                    chapters: info.chapters,
                    mode: info.mode
                )
            } catch {
                MeekerHaptics.warning()
                workspaceError = "Could not open video: \(error.localizedDescription)"
            }
        }
    }

    @inline(never)
    private func openAudioPlayer(preferredReportId: String?) {
        guard let appModel else { return }
        let currentItem = liveItem
        let presentation = WorkspaceReportResolver.resolveAudioPlayerMeta(
            for: currentItem,
            preferredReportId: preferredReportId,
            in: appModel
        )
        let targetReportId = presentation.reportId
        let audioId = "full-audio-\(targetReportId)"

        if !AudioBriefPlayer.shared.isActive(id: audioId) {
            AudioBriefPlayer.shared.togglePlayFile(id: audioId) { @MainActor @Sendable in
                let report = WorkspaceReportResolver.resolveOrSynthesizeReport(
                    for: currentItem,
                    preferredReportId: targetReportId,
                    in: appModel
                )
                return try await appModel.downloadFullWhitePaperAudioFile(report: report)
            }
        }
        audioPlayerPresentation = presentation
    }

    @inline(never)
    private func presentVideoRefine(for artifact: UnifiedArtifactDescriptor) {
        guard let appModel else { return }
        videoRefinePresentation = WorkspaceReportResolver.resolveVideoRefinePresentation(
            for: artifact,
            fallbackTitle: liveItem.title,
            in: appModel
        )
    }

    @inline(never)
    private func performVideoRefinement(
        target: VideoRefinePresentation,
        request: VideoRefinementRequest
    ) async throws {
        guard let appModel else { throw ResearchPDFExporter.ExportError.renderFailed }
        _ = try await appModel.refineVideo(
            for: liveItem,
            reportId: target.reportId,
            instructions: request.instructions,
            mode: request.mode,
            aspectRatio: nil,
            narrationFormat: request.narrationFormat,
            burnCaptions: request.burnCaptions,
            style: nil,
            visualTheme: nil,
            sourceVariantId: target.variantId,
            createNewVariant: request.createNewVariant
        )
    }

    private func triggerEnrichWebResearch(reportId: String?) {
        guard let appModel, !isStartingEnrich else { return }
        let resolvedId = reportId ?? WorkspaceReportResolver.resolveWorkspaceReportId(for: liveItem, in: appModel)
        guard let resolvedId, !resolvedId.isEmpty else {
            MeekerHaptics.warning()
            workspaceError = "Syncing project before running web research — try again shortly."
            return
        }
        MeekerHaptics.lightTap()
        isStartingEnrich = true
        workspaceError = nil
        Task {
            defer { isStartingEnrich = false }
            await appModel.enrichProjectWithWebResearch(for: resolvedId, instructions: nil)
        }
    }

    private func deleteUserSource(sourceId: String, reportId: String?) {
        guard let appModel else { return }
        guard let resolvedId = reportId ?? WorkspaceReportResolver.resolveWorkspaceReportId(for: liveItem, in: appModel) else {
            return
        }
        let targetItem = liveItem
        Task {
            await appModel.deleteUserSource(for: targetItem, reportId: resolvedId, sourceId: sourceId)
        }
    }

    private func confirmDeleteArtifact(_ artifact: UnifiedArtifactDescriptor) {
        pendingDeleteArtifact = nil
        guard let appModel else { return }
        let targetItem = liveItem
        Task {
            switch artifact.kind {
            case .video:
                await appModel.deleteVideoVariant(
                    for: targetItem,
                    reportId: artifact.reportId,
                    variantId: artifact.variantId
                )
            case .infographic:
                await appModel.deleteInfographicVariant(
                    for: targetItem,
                    reportId: artifact.reportId,
                    variantId: artifact.variantId
                )
            default:
                break
            }
        }
    }

    // MARK: - Parallax Story Share Helper

    @inline(never)
    private func shareParallaxStory(reportId: String) {
        guard let appModel else { return }
        let report = WorkspaceReportResolver.resolveOrSynthesizeReport(
            for: liveItem,
            preferredReportId: reportId,
            in: appModel
        )
        if let existing = report.shareUrl,
           let storyURL = WorkspaceFormatters.storyShareURL(from: existing) {
            UIPasteboard.general.string = storyURL.absoluteString
            MeekerHaptics.actionApproved()
            appModel.showToast("2.5D Story link copied to clipboard!")
            parallaxPlayerShareURL = storyURL
            return
        }
        Task {
            do {
                let link = try await appModel.createShareLink(
                    for: report,
                    ttlDays: 14,
                    includeVideo: true,
                    includeParallaxStory: true
                )
                if let base = link.shareUrl,
                   let storyURL = WorkspaceFormatters.storyShareURL(from: base) {
                    UIPasteboard.general.string = storyURL.absoluteString
                    MeekerHaptics.actionApproved()
                    appModel.showToast("2.5D Story link copied to clipboard!")
                    parallaxPlayerShareURL = storyURL
                }
            } catch {
                MeekerHaptics.warning()
                appModel.showToast("Could not create share link: \(error.localizedDescription)")
            }
        }
    }
}

// MARK: - Split Modal Modifiers (Keeps ProjectWorkspaceSheet.body Frame Slim)

private struct WorkspacePrimaryModalsModifier: ViewModifier {
    let appModel: MeekerAppModel?
    let liveItem: ActionItem
    let snapshot: WorkspaceProjectSnapshot
    @Binding var creatorPresentation: ArtifactCreatorPresentation?
    @Binding var readerPresentation: WhitePaperReaderPresentation?
    @Binding var videoRefinePresentation: VideoRefinePresentation?
    @Binding var audioPlayerPresentation: AudioPlayerPresentation?
    @Binding var showImportSourceSheet: Bool
    @Binding var showShareWebReaderSheet: Bool
    @Binding var shareFileURL: URL?
    @Binding var pendingDeleteArtifact: UnifiedArtifactDescriptor?
    let onPresentCreator: (PeerArtifactKind) -> Void
    let onPerformVideoRefinement: (VideoRefinePresentation, VideoRefinementRequest) async throws -> Void
    let onConfirmDelete: (UnifiedArtifactDescriptor) -> Void

    func body(content: Content) -> some View {
        content
            .sheet(item: $creatorPresentation) { presentation in
                ArtifactCreatorSheet(
                    report: presentation.report,
                    initialKind: presentation.initialKind,
                    onDismiss: { creatorPresentation = nil }
                )
                .environment(appModel)
            }
            .fullScreenCover(item: $readerPresentation) { presentation in
                WhitePaperReaderSheet(
                    report: presentation.report,
                    initialVariantId: presentation.initialVariantId,
                    onCreateNewStyle: {
                        readerPresentation = nil
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(280))
                            onPresentCreator(.whitePaper)
                        }
                    },
                    onShareWebReader: {
                        readerPresentation = nil
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(280))
                            showShareWebReaderSheet = true
                        }
                    }
                )
                .environment(appModel)
            }
            .sheet(item: $videoRefinePresentation) { target in
                RefineVideoSheet(
                    videoTitle: target.title,
                    currentMode: target.mode,
                    currentTheme: target.theme,
                    currentAspectRatio: target.aspectRatio
                ) { request in
                    try await onPerformVideoRefinement(target, request)
                }
                .presentationDetents([.medium, .large])
            }
            .sheet(item: $audioPlayerPresentation) { payload in
                let currentItem = liveItem
                let modelRef = appModel
                let targetReportId = payload.reportId
                WorkspaceAudioPlayerSheet(
                    reportId: targetReportId,
                    title: payload.title,
                    subtitle: payload.subtitle,
                    format: payload.format,
                    loadAudioFile: { @MainActor @Sendable in
                        guard let modelRef else { throw ResearchPDFExporter.ExportError.renderFailed }
                        let report = WorkspaceReportResolver.resolveOrSynthesizeReport(
                            for: currentItem,
                            preferredReportId: targetReportId,
                            in: modelRef
                        )
                        return try await modelRef.downloadFullWhitePaperAudioFile(report: report)
                    },
                    onShareFile: { url in
                        audioPlayerPresentation = nil
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(260))
                            shareFileURL = url
                        }
                    }
                )
                .presentationDetents([.medium])
            }
            .sheet(isPresented: $showImportSourceSheet) {
                if let appModel {
                    let resolvedId = WorkspaceReportResolver.resolveWorkspaceReportId(for: liveItem, in: appModel)
                    ImportSourceSheet(
                        model: appModel,
                        targetItem: liveItem,
                        targetReportId: resolvedId
                    )
                }
            }
            .sheet(isPresented: $showShareWebReaderSheet) {
                if let appModel {
                    let resolvedId = snapshot.reportId
                        ?? WorkspaceReportResolver.resolveWorkspaceReportId(for: liveItem, in: appModel)
                        ?? liveItem.whitePaperId
                        ?? "wp_\(liveItem.id)"
                    let currentItem = liveItem
                    WorkspaceShareSheet(
                        reportId: resolvedId,
                        fallbackShareUrl: snapshot.shareUrl,
                        fallbackExpiresAt: snapshot.shareExpiresAt,
                        onCreateLink: {
                            let target = WorkspaceReportResolver.resolveOrSynthesizeReport(
                                for: currentItem,
                                preferredReportId: resolvedId,
                                in: appModel
                            )
                            return try await appModel.createShareLink(
                                for: target,
                                ttlDays: 14,
                                includeVideo: true,
                                includeParallaxStory: true
                            )
                        },
                        onRevokeLink: {
                            let target = WorkspaceReportResolver.resolveOrSynthesizeReport(
                                for: currentItem,
                                preferredReportId: resolvedId,
                                in: appModel
                            )
                            try await appModel.revokeShareLink(for: target)
                        },
                        onPresentSystemShare: { url in
                            showShareWebReaderSheet = false
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(260))
                                shareFileURL = url
                            }
                        }
                    )
                    .environment(appModel)
                    .presentationDetents([.medium])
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
                "Delete Artifact Variant?",
                isPresented: Binding(
                    get: { pendingDeleteArtifact != nil },
                    set: { if !$0 { pendingDeleteArtifact = nil } }
                ),
                titleVisibility: .visible
            ) {
                if let target = pendingDeleteArtifact {
                    Button("Delete \(target.title)", role: .destructive) {
                        onConfirmDelete(target)
                    }
                }
                Button("Cancel", role: .cancel) {
                    pendingDeleteArtifact = nil
                }
            } message: {
                Text("This permanently removes the selected variant from this project's Studio.")
            }
    }
}

private struct WorkspaceMediaCoversModifier: ViewModifier {
    let appModel: MeekerAppModel?
    let liveItem: ActionItem
    @Binding var videoPlayerPresentation: VideoPlayerPresentation?
    @Binding var videoPlayerArtifact: UnifiedArtifactDescriptor?
    @Binding var parallaxPresentation: ParallaxPlayerPresentation?
    @Binding var parallaxPlayerShareURL: URL?
    @Binding var infographicLightboxPresentation: InfographicLightboxPresentation?
    let onPresentCreator: (PeerArtifactKind) -> Void
    let onPresentVideoRefine: (UnifiedArtifactDescriptor) -> Void
    let onShareParallaxStory: (String) -> Void

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $videoPlayerPresentation, onDismiss: {
                videoPlayerArtifact = nil
            }) { presentation in
                WorkspaceVideoPlayerCover(
                    presentation: presentation,
                    onRefine: videoPlayerArtifact.map { artifact in
                        {
                            videoPlayerPresentation = nil
                            Task { @MainActor in
                                try? await Task.sleep(for: .milliseconds(280))
                                onPresentVideoRefine(artifact)
                            }
                        }
                    }
                )
                .environment(appModel)
            }
            .fullScreenCover(item: $parallaxPresentation) { presentation in
                if let appModel {
                    ParallaxStoryPlayerSheet(
                        reportId: presentation.reportId,
                        variant: presentation.variant,
                        prepareBundle: {
                            try await appModel.prepareLocalParallaxStoryBundle(
                                reportId: presentation.reportId,
                                variant: presentation.variant
                            )
                        },
                        onShare: {
                            onShareParallaxStory(presentation.reportId)
                        }
                    )
                    .sheet(item: Binding(
                        get: { parallaxPlayerShareURL.map { IdentifiableURL(url: $0) } },
                        set: { if $0 == nil { parallaxPlayerShareURL = nil } }
                    )) { wrapped in
                        PDFActivityShareSheet(url: wrapped.url)
                            .presentationDetents([.medium, .large])
                    }
                }
            }
            .fullScreenCover(item: $infographicLightboxPresentation) { payload in
                MultiVariantInfographicLightbox(
                    reportId: payload.reportId,
                    variants: payload.variants,
                    initialVariantId: payload.initialVariantId,
                    fallbackDriveUrl: payload.fallbackDriveUrl,
                    accent: PeerArtifactPalette.infographicAccent,
                    onRenderAnotherStyle: {
                        infographicLightboxPresentation = nil
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(280))
                            onPresentCreator(.infographic)
                        }
                    },
                    onDeleteVariant: { variant in
                        await appModel?.deleteInfographicVariant(
                            for: liveItem,
                            reportId: payload.reportId,
                            variantId: variant.id
                        )
                    }
                )
                .environment(appModel)
            }
    }
}

// MARK: - Pinned 3-Tab Segmented Bar ([Brief] · [Studio (N)] · [Sources (M)])

private struct WorkspaceSegmentedTabBar: View {
    @Binding var selectedTab: ProjectWorkspaceTab
    let studioCount: Int
    let sourcesCount: Int
    let hasRunningJobs: Bool

    private static let exactTabOrder: [ProjectWorkspaceTab] = [.brief, .studio, .sources]

    private func label(for tab: ProjectWorkspaceTab) -> String {
        switch tab {
        case .brief:
            return "Brief"
        case .studio:
            return studioCount > 0 ? "Studio (\(studioCount))" : "Studio"
        case .sources:
            return sourcesCount > 0 ? "Sources (\(sourcesCount))" : "Sources"
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Self.exactTabOrder, id: \.self) { tab in
                let isSelected = selectedTab == tab
                Button {
                    guard selectedTab != tab else { return }
                    MeekerHaptics.lightTap()
                    withAnimation(.snappy(duration: 0.22)) {
                        selectedTab = tab
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(label(for: tab))
                            .font(.caption.weight(isSelected ? .bold : .semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)

                        if tab == .studio && hasRunningJobs {
                            Circle()
                                .fill(isSelected ? MeekerTheme.amber : MeekerTheme.amber.opacity(0.85))
                                .frame(width: 6, height: 6)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .padding(.horizontal, 6)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(isSelected ? MeekerTheme.cardBackground : Color.clear)
                            .shadow(
                                color: isSelected ? Color.black.opacity(0.08) : .clear,
                                radius: 2,
                                y: 1
                            )
                    )
                    .foregroundStyle(isSelected ? .primary : .secondary)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
                .accessibilityLabel(label(for: tab))
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

// MARK: - Tab 1: Brief (Grounded Knowledge Layer)

private struct WorkspaceBriefTabView: View {
    let itemId: String
    let snapshot: WorkspaceProjectSnapshot
    let firstWhitePaperArtifact: UnifiedArtifactDescriptor?
    let isStartingEnrich: Bool
    let errorBanner: String?
    let onTapQuickCreate: (PeerArtifactKind) -> Void
    let onTapEnrichWebResearch: () -> Void
    let onTapOpenWhitePaper: (UnifiedArtifactDescriptor) -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                WorkspaceBriefHeroCard(
                    itemId: itemId,
                    snapshot: snapshot
                )

                if snapshot.isResearchRunning || snapshot.isEnrichingResearch || isStartingEnrich {
                    WorkspaceResearchProgressCard(
                        title: (snapshot.isEnrichingResearch || isStartingEnrich)
                            ? "Enriching with Web Research"
                            : "Building Knowledge Brief",
                        stage: (snapshot.isEnrichingResearch || isStartingEnrich)
                            ? snapshot.enrichStage
                            : snapshot.researchStage,
                        progress: (snapshot.isEnrichingResearch || isStartingEnrich)
                            ? 35
                            : snapshot.researchProgress,
                        isIndeterminate: snapshot.isEnrichingResearch || isStartingEnrich
                    )
                }

                if let errorBanner, !errorBanner.isEmpty {
                    WorkspaceInlineErrorBanner(message: errorBanner)
                }

                if let enrichErr = snapshot.enrichError, !enrichErr.isEmpty, !snapshot.isEnrichingResearch {
                    WorkspaceInlineErrorBanner(message: enrichErr)
                }

                if snapshot.originKind == .userSources {
                    WorkspaceBYOSActionCard(
                        isEnriching: snapshot.isEnrichingResearch || isStartingEnrich,
                        onWriteWhitePaper: { onTapQuickCreate(.whitePaper) },
                        onEnrichWebResearch: onTapEnrichWebResearch
                    )
                }

                if !snapshot.keyMetrics.isEmpty {
                    WorkspaceKeyMetricsGrid(metrics: snapshot.keyMetrics)
                }

                if !snapshot.takeaways.isEmpty {
                    WorkspaceKeyTakeawaysCard(
                        takeaways: snapshot.takeaways,
                        firstWhitePaperArtifact: firstWhitePaperArtifact,
                        onTapOpenWhitePaper: onTapOpenWhitePaper
                    )
                } else if !snapshot.isResearchRunning && snapshot.abstract.isEmpty {
                    WorkspaceBriefEmptyStateCard(
                        originKind: snapshot.originKind,
                        onTapQuickCreate: onTapQuickCreate
                    )
                }

                WorkspaceQuickCreateStrip(onTapCreate: onTapQuickCreate)
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 32)
        }
    }
}

private struct WorkspaceBriefHeroCard: View {
    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?

    let itemId: String
    let snapshot: WorkspaceProjectSnapshot

    private var originMeta: (text: String, icon: String, color: Color) {
        PeerArtifactPalette.originBadge(for: snapshot.originKind)
    }

    private var listenId: String { "research-\(itemId)" }

    var body: some View {
        let audioPlayer = AudioBriefPlayer.shared
        let isSpeaking = audioPlayer.isActive(id: listenId)
        let _ = audioPlayer.cacheGeneration
        let activeVoice = appModel?.preferences.voiceName ?? SharedStore.shared.load().preferences.voiceName

        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: originMeta.icon)
                        .font(.system(size: 9.5, weight: .bold))
                    Text(originMeta.text)
                        .font(.system(size: 9.5, weight: .bold))
                        .tracking(0.6)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                .padding(.horizontal, 8.5)
                .padding(.vertical, 4)
                .background(originMeta.color.opacity(0.14), in: Capsule())
                .foregroundStyle(originMeta.color)

                Spacer(minLength: 4)

                if !snapshot.listenScript.isEmpty {
                    Button {
                        MeekerHaptics.lightTap()
                        let modelRef = appModel
                        let settings = appModel?.cloudSettings ?? SharedStore.shared.load().cloudSettings
                        audioPlayer.togglePlay(
                            id: listenId,
                            script: snapshot.listenScript,
                            style: "research",
                            voiceName: activeVoice
                        ) { text, voiceName, style in
                            if let modelRef {
                                return try await modelRef.synthesizeResearchSpeech(
                                    text: text,
                                    voiceName: voiceName,
                                    style: style
                                )
                            }
                            let client = MeekerAPIClient(settings: settings)
                            return try await client.synthesizeSpeech(text: text, voiceName: voiceName, style: style)
                        }
                    } label: {
                        HStack(spacing: 4) {
                            if isSpeaking && audioPlayer.isLoading {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(isSpeaking ? .white : MeekerTheme.amber)
                            } else {
                                Image(systemName: isSpeaking ? "stop.fill" : "speaker.wave.2.fill")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            Text(isSpeaking ? "Stop" : "Listen")
                                .font(.caption2.weight(.bold))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(
                            isSpeaking ? MeekerTheme.amber : MeekerTheme.amber.opacity(0.13),
                            in: Capsule()
                        )
                        .foregroundStyle(isSpeaking ? .white : MeekerTheme.amber)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(isSpeaking ? "Stop executive summary audio" : "Listen to executive summary")
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(snapshot.title)
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)

                if let subtitle = snapshot.subtitle {
                    Text(subtitle)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            if !snapshot.abstract.isEmpty {
                Text(snapshot.abstract)
                    .font(.subheadline)
                    .foregroundStyle(.primary.opacity(0.88))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack(spacing: 10) {
                Label("Knowledge Brief", systemImage: "brain.head.profile")
                if snapshot.totalSourcesCount > 0 {
                    Text("·")
                    Text("\(snapshot.totalSourcesCount) \(snapshot.totalSourcesCount == 1 ? "source" : "sources")")
                }
                if !snapshot.updatedDateLabel.isEmpty {
                    Text("·")
                    Text(snapshot.updatedDateLabel)
                }
            }
            .font(.caption2.weight(.medium))
            .foregroundStyle(.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(originMeta.color.opacity(0.24), lineWidth: 1)
        )
    }
}

private struct WorkspaceResearchProgressCard: View {
    let title: String
    let stage: String
    let progress: Int
    let isIndeterminate: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                    .tint(MeekerTheme.amber)
                Text(title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                Spacer()
                if !isIndeterminate {
                    Text("\(progress)%")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(MeekerTheme.amber)
                }
            }

            if !isIndeterminate {
                ProgressView(value: Double(progress), total: 100)
                    .tint(MeekerTheme.amber)
            }

            Text(stage)
                .font(.caption)
                .foregroundStyle(.primary.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)

            Text("Running in the cloud — safe to leave.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.amber.opacity(0.09), in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(MeekerTheme.amber.opacity(0.32), lineWidth: 1)
        )
    }
}

private struct WorkspaceBYOSActionCard: View {
    let isEnriching: Bool
    let onWriteWhitePaper: () -> Void
    let onEnrichWebResearch: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .top, spacing: 9) {
                Image(systemName: "lock.doc.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(MeekerTheme.sage)
                    .frame(width: 28, height: 28)
                    .background(MeekerTheme.sage.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 2.5) {
                    Text("Private Sources Only")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                    Text("Private Sources Only — grounded strictly in your uploaded files (zero web search).")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 9) {
                Button {
                    MeekerHaptics.lightTap()
                    onWriteWhitePaper()
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.richtext.fill")
                            .font(.caption2.weight(.bold))
                        Text("Write White Paper")
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.84)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 10)
                    .background(MeekerTheme.amber, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)

                Button {
                    MeekerHaptics.lightTap()
                    onEnrichWebResearch()
                } label: {
                    HStack(spacing: 5) {
                        if isEnriching {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(MeekerTheme.cobalt)
                        } else {
                            Image(systemName: "globe")
                                .font(.caption2.weight(.bold))
                        }
                        Text(isEnriching ? "Enriching..." : "+ Web Research")
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.84)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .padding(.horizontal, 10)
                    .background(MeekerTheme.cobalt.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(MeekerTheme.cobalt.opacity(0.32), lineWidth: 1)
                    )
                    .foregroundStyle(MeekerTheme.cobalt)
                }
                .buttonStyle(.plain)
                .disabled(isEnriching)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(MeekerTheme.sage.opacity(0.30), lineWidth: 1)
        )
    }
}

private struct WorkspaceKeyMetricsGrid: View {
    let metrics: [WhitePaperMetric]

    private let columns = [
        GridItem(.flexible(), spacing: 10),
        GridItem(.flexible(), spacing: 10),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("KEY METRICS", systemImage: "chart.bar.xaxis")
                .font(.system(size: 10, weight: .bold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(metrics.prefix(6)) { metric in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(metric.value)
                            .font(.title3.weight(.bold))
                            .foregroundStyle(MeekerTheme.amber)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)

                        Text(metric.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)

                        if let note = metric.note, !note.isEmpty {
                            Text(note)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(MeekerTheme.amber.opacity(0.20), lineWidth: 1)
                    )
                }
            }
        }
    }
}

private struct WorkspaceKeyTakeawaysCard: View {
    let takeaways: [WorkspaceTakeaway]
    let firstWhitePaperArtifact: UnifiedArtifactDescriptor?
    let onTapOpenWhitePaper: (UnifiedArtifactDescriptor) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("KEY TAKEAWAYS", systemImage: "list.bullet.rectangle.portrait")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(takeaways.count) findings")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }

            VStack(alignment: .leading, spacing: 10) {
                ForEach(takeaways) { point in
                    HStack(alignment: .top, spacing: 9) {
                        Circle()
                            .fill(MeekerTheme.amber)
                            .frame(width: 6, height: 6)
                            .padding(.top, 6)

                        VStack(alignment: .leading, spacing: 2) {
                            if let heading = point.heading, !heading.isEmpty {
                                Text(heading)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(.primary)
                            }
                            Text(point.detail)
                                .font(.footnote)
                                .foregroundStyle(.primary.opacity(0.84))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }

            if let wpArtifact = firstWhitePaperArtifact {
                Divider().opacity(0.45)

                Button {
                    MeekerHaptics.lightTap()
                    onTapOpenWhitePaper(wpArtifact)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.richtext.fill")
                            .font(.caption.weight(.bold))
                        Text("Read Full White Paper")
                            .font(.caption.weight(.bold))
                        Spacer()
                        Image(systemName: "arrow.right")
                            .font(.caption2.weight(.bold))
                    }
                    .foregroundStyle(MeekerTheme.amber)
                    .padding(.top, 2)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 1)
        )
    }
}

private struct WorkspaceBriefEmptyStateCard: View {
    let originKind: ProjectOriginKind
    let onTapQuickCreate: (PeerArtifactKind) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Grounded Knowledge Ready", systemImage: "sparkles")
                .font(.caption.weight(.bold))
                .foregroundStyle(MeekerTheme.amber)

            Text(
                originKind == .userSources
                    ? "Your sources are indexed and ready. Pick any format below to create a White Paper, Video, 2.5D Story, 4K Poster, Slides, or Audio."
                    : "Choose any format below to turn this project into a White Paper, Video, 2.5D Story, 4K Poster, Slides, Audio, Doc, or Sheet."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
    }
}

private struct WorkspaceQuickCreateStrip: View {
    let onTapCreate: (PeerArtifactKind) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                Text("Turn this knowledge into any artifact →")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                Spacer()
            }
            .padding(.horizontal, 2)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(PeerArtifactPalette.orderedKinds) { kind in
                        let accent = PeerArtifactPalette.accent(for: kind)
                        Button {
                            MeekerHaptics.lightTap()
                            onTapCreate(kind)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: kind.iconName)
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(accent)
                                Text(kind.displayName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(MeekerTheme.cardBackground, in: Capsule())
                            .overlay(
                                Capsule()
                                    .stroke(accent.opacity(0.32), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Create \(kind.displayName)")
                    }
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 1)
            }
        }
    }
}

// MARK: - Tab 2: Studio (All 8 Peer Artifact Types)

private struct WorkspaceStudioTabView: View {
    let snapshot: WorkspaceProjectSnapshot
    let artifacts: [UnifiedArtifactDescriptor]
    @Binding var selectedFilter: PeerArtifactKind?
    let loadingArtifactId: String?
    let errorBanner: String?
    let loadThumbnail: (UnifiedArtifactDescriptor) async -> UIImage?
    let onOpenArtifact: (UnifiedArtifactDescriptor) -> Void
    let onCreateArtifact: (PeerArtifactKind) -> Void
    let onRefineVideo: (UnifiedArtifactDescriptor) -> Void
    let onDeleteArtifact: (UnifiedArtifactDescriptor) -> Void
    let onOpenAudioPlayer: () -> Void

    private let gridColumns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    private var presentKinds: [PeerArtifactKind] {
        let present = Set(artifacts.map(\.kind))
        return PeerArtifactPalette.orderedKinds.filter { present.contains($0) }
    }

    private var missingKinds: [PeerArtifactKind] {
        let present = Set(artifacts.map(\.kind))
        return PeerArtifactPalette.orderedKinds.filter { !present.contains($0) }
    }

    private var filteredArtifacts: [UnifiedArtifactDescriptor] {
        guard let selectedFilter else { return artifacts }
        return artifacts.filter { $0.kind == selectedFilter }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !snapshot.runningJobs.isEmpty {
                    StudioLiveProgressStrip(jobs: snapshot.runningJobs)
                }

                if let audioReportId = snapshot.fullAudioReportId,
                   AudioBriefPlayer.shared.isActive(id: "full-audio-\(audioReportId)") {
                    StudioActiveAudioMiniBar(
                        audioId: "full-audio-\(audioReportId)",
                        title: snapshot.fullAudioTitle,
                        subtitle: snapshot.fullAudioSubtitle,
                        onExpand: onOpenAudioPlayer
                    )
                }

                if let errorBanner, !errorBanner.isEmpty {
                    WorkspaceInlineErrorBanner(message: errorBanner)
                }

                if !artifacts.isEmpty {
                    StudioFilterChipBar(
                        artifacts: artifacts,
                        presentKinds: presentKinds,
                        selectedFilter: $selectedFilter
                    )

                    LazyVGrid(columns: gridColumns, spacing: 12) {
                        ForEach(filteredArtifacts) { artifact in
                            StudioArtifactGridCard(
                                artifact: artifact,
                                isLoading: loadingArtifactId == artifact.id,
                                isPlayingAudio: artifact.kind == .audio
                                    && AudioBriefPlayer.shared.isCurrentlyPlaying(id: "full-audio-\(artifact.reportId)"),
                                loadThumbnail: { await loadThumbnail(artifact) },
                                onTap: { onOpenArtifact(artifact) },
                                onCreateAnother: { onCreateArtifact(artifact.kind) },
                                onRefineVideo: artifact.kind == .video ? { onRefineVideo(artifact) } : nil,
                                onDeleteVariant: (artifact.kind == .video || artifact.kind == .infographic)
                                    ? { onDeleteArtifact(artifact) }
                                    : nil
                            )
                        }
                    }
                }

                if selectedFilter == nil && !missingKinds.isEmpty {
                    WorkspaceEmptyFormatsSection(
                        missingKinds: missingKinds,
                        hasExistingArtifacts: !artifacts.isEmpty,
                        onSelectKind: onCreateArtifact
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 92)
        }
        .overlay(alignment: .bottomTrailing) {
            Button {
                MeekerHaptics.lightTap()
                onCreateArtifact(selectedFilter ?? .whitePaper)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "plus")
                        .font(.subheadline.weight(.bold))
                    Text("Create Artifact")
                        .font(.subheadline.weight(.bold))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(MeekerTheme.amber, in: Capsule())
                .foregroundStyle(.white)
                .shadow(color: MeekerTheme.amber.opacity(0.38), radius: 10, y: 4)
            }
            .buttonStyle(.plain)
            .padding(.trailing, 18)
            .padding(.bottom, 18)
            .accessibilityLabel("Create Artifact")
        }
        .onChange(of: presentKinds) { _, newKinds in
            if let currentFilter = selectedFilter, !newKinds.contains(currentFilter) {
                selectedFilter = nil
            }
        }
    }
}

private struct StudioLiveProgressStrip: View {
    let jobs: [WorkspaceRunningJob]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(MeekerTheme.amber)
                Text("LIVE CLOUD JOBS (\(jobs.count))")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Safe to leave")
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(MeekerTheme.amber.opacity(0.14), in: Capsule())
                    .foregroundStyle(MeekerTheme.amber)
            }

            ForEach(jobs) { job in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: job.iconName)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(job.accent)
                        Text(job.title)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer()
                        Text("\(job.progress)%")
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(job.accent)
                    }

                    ProgressView(value: Double(job.progress), total: 100)
                        .tint(job.accent)
                        .animation(.easeInOut(duration: 0.3), value: job.progress)

                    Text(job.stage)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                .padding(10)
                .background(job.accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(job.accent.opacity(0.24), lineWidth: 1)
                )
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(MeekerTheme.amber.opacity(0.28), lineWidth: 1)
        )
    }
}

private struct StudioActiveAudioMiniBar: View {
    let audioId: String
    let title: String
    let subtitle: String
    let onExpand: () -> Void

    var body: some View {
        let player = AudioBriefPlayer.shared
        let isPlaying = player.isCurrentlyPlaying(id: audioId)

        Button(action: onExpand) {
            HStack(spacing: 10) {
                Image(systemName: isPlaying ? "waveform" : "headphones")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(PeerArtifactPalette.audioAccent, in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                VStack(alignment: .leading, spacing: 1.5) {
                    Text(title)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(
                        player.duration > 0
                            ? "\(WorkspaceFormatters.formatAudioTime(player.currentTime)) / \(WorkspaceFormatters.formatAudioTime(player.duration)) · \(subtitle)"
                            : subtitle
                    )
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.up.circle.fill")
                    .font(.title3)
                    .foregroundStyle(PeerArtifactPalette.audioAccent)
            }
            .padding(10)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(PeerArtifactPalette.audioAccent.opacity(0.35), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

private struct StudioFilterChipBar: View {
    let artifacts: [UnifiedArtifactDescriptor]
    let presentKinds: [PeerArtifactKind]
    @Binding var selectedFilter: PeerArtifactKind?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                filterChip(
                    title: "All (\(artifacts.count))",
                    icon: nil,
                    accent: MeekerTheme.amber,
                    isSelected: selectedFilter == nil
                ) {
                    MeekerHaptics.lightTap()
                    withAnimation(.snappy(duration: 0.2)) {
                        selectedFilter = nil
                    }
                }

                ForEach(presentKinds) { kind in
                    let count = artifacts.filter { $0.kind == kind }.count
                    filterChip(
                        title: "\(kind.shortLabel) (\(count))",
                        icon: kind.iconName,
                        accent: PeerArtifactPalette.accent(for: kind),
                        isSelected: selectedFilter == kind
                    ) {
                        MeekerHaptics.lightTap()
                        withAnimation(.snappy(duration: 0.2)) {
                            selectedFilter = (selectedFilter == kind) ? nil : kind
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func filterChip(
        title: String,
        icon: String?,
        accent: Color,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                if let icon {
                    Image(systemName: icon)
                        .font(.system(size: 10, weight: .bold))
                }
                Text(title)
                    .font(.caption2.weight(.bold))
                    .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6.5)
            .background(isSelected ? accent : MeekerTheme.cardBackground, in: Capsule())
            .overlay(
                Capsule()
                    .stroke(isSelected ? accent : Color.primary.opacity(0.11), lineWidth: 1)
            )
            .foregroundStyle(isSelected ? .white : .primary)
        }
        .buttonStyle(.plain)
    }
}

private struct StudioArtifactCardHeader: View {
    let kind: PeerArtifactKind
    let badge: String
    let accent: Color
    let gradientColors: [Color]
    let thumbnail: UIImage?
    let isLoading: Bool
    let isPlayingAudio: Bool

    private var showDistinctBadge: Bool {
        let trimmed = badge.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.lowercased() != kind.shortLabel.lowercased()
    }

    var body: some View {
        ZStack {
            if let thumbnail {
                Image(uiImage: thumbnail)
                    .resizable()
                    .scaledToFill()
            } else {
                LinearGradient(
                    colors: gradientColors,
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                Image(systemName: kind.iconName)
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(.white.opacity(0.24))
            }

            LinearGradient(
                colors: [
                    Color.black.opacity(0.32),
                    Color.black.opacity(0.08),
                    Color.black.opacity(0.55),
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            if isLoading {
                ProgressView()
                    .controlSize(.regular)
                    .tint(.white)
                    .padding(10)
                    .background(Color.black.opacity(0.56), in: Circle())
            } else if kind == .video || kind == .audio {
                Image(systemName: isPlayingAudio ? "waveform.circle.fill" : "play.circle.fill")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
            } else if kind == .parallaxStory {
                Image(systemName: "gyroscope")
                    .font(.system(size: 22, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.86))
                    .padding(7)
                    .background(Color.black.opacity(0.38), in: Circle())
            }

            VStack {
                HStack(spacing: 4) {
                    HStack(spacing: 3.5) {
                        Image(systemName: kind.iconName)
                            .font(.system(size: 8.5, weight: .bold))
                        Text(kind.shortLabel)
                            .font(.system(size: 9.5, weight: .bold))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 3)
                    .background(accent.opacity(0.90), in: Capsule())
                    .foregroundStyle(.white)

                    Spacer(minLength: 2)

                    if showDistinctBadge {
                        Text(badge)
                            .font(.system(size: 9, weight: .bold))
                            .lineLimit(1)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3)
                            .background(Color.black.opacity(0.56), in: Capsule())
                            .foregroundStyle(.white)
                    }
                }
                Spacer()
            }
            .padding(8)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 108)
        .clipped()
    }
}

private struct StudioArtifactCardSurface: View {
    let artifact: UnifiedArtifactDescriptor
    let accent: Color
    let gradientColors: [Color]
    let thumbnail: UIImage?
    let isLoading: Bool
    let isPlayingAudio: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StudioArtifactCardHeader(
                kind: artifact.kind,
                badge: artifact.badge,
                accent: accent,
                gradientColors: gradientColors,
                thumbnail: thumbnail,
                isLoading: isLoading,
                isPlayingAudio: isPlayingAudio
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(artifact.title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text(artifact.subtitle.isEmpty ? artifact.kind.displayName : artifact.subtitle)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
            .background(MeekerTheme.cardBackground)
        }
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(accent.opacity(isPlayingAudio ? 0.65 : 0.20), lineWidth: isPlayingAudio ? 1.8 : 1)
        )
        .shadow(color: Color.black.opacity(0.06), radius: 4, y: 2)
    }
}

private struct StudioArtifactGridCard: View {
    let artifact: UnifiedArtifactDescriptor
    let isLoading: Bool
    let isPlayingAudio: Bool
    let loadThumbnail: () async -> UIImage?
    let onTap: () -> Void
    let onCreateAnother: () -> Void
    let onRefineVideo: (() -> Void)?
    let onDeleteVariant: (() -> Void)?

    @State private var thumbnail: UIImage?

    private var accent: Color {
        PeerArtifactPalette.accent(for: artifact.kind)
    }

    private var gradientColors: [Color] {
        PeerArtifactPalette.gradientColors(for: artifact.kind, visualThemeId: artifact.visualThemeId)
    }

    var body: some View {
        Button {
            MeekerHaptics.lightTap()
            onTap()
        } label: {
            StudioArtifactCardSurface(
                artifact: artifact,
                accent: accent,
                gradientColors: gradientColors,
                thumbnail: thumbnail,
                isLoading: isLoading,
                isPlayingAudio: isPlayingAudio
            )
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button(action: onTap) {
                Label("Open \(artifact.kind.displayName)", systemImage: artifact.kind.iconName)
            }
            Button(action: onCreateAnother) {
                Label("Create Another \(artifact.kind.displayName) Variant", systemImage: "plus.square.on.square")
            }
            if let onRefineVideo {
                Button(action: onRefineVideo) {
                    Label("Refine Video", systemImage: "wand.and.stars")
                }
            }
            if let onDeleteVariant {
                Divider()
                Button(role: .destructive, action: onDeleteVariant) {
                    Label("Delete Variant", systemImage: "trash")
                }
            }
        }
        .accessibilityLabel("\(artifact.kind.displayName): \(artifact.title). \(artifact.subtitle)")
        .task(id: "\(artifact.id)|\(artifact.thumbnailAssetId ?? "")") {
            guard let assetId = artifact.thumbnailAssetId, !assetId.isEmpty else {
                thumbnail = nil
                return
            }
            thumbnail = await loadThumbnail()
        }
    }
}

private struct WorkspaceEmptyFormatsSection: View {
    let missingKinds: [PeerArtifactKind]
    let hasExistingArtifacts: Bool
    let onSelectKind: (PeerArtifactKind) -> Void

    private let columns = [
        GridItem(.flexible(), spacing: 11),
        GridItem(.flexible(), spacing: 11),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Available Formats — Create from This Project")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)

                if !hasExistingArtifacts {
                    Text("Every format is a first-class peer — create any artifact directly from your project's grounded knowledge.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 2)

            LazyVGrid(columns: columns, spacing: 11) {
                ForEach(missingKinds) { kind in
                    WorkspaceEmptyFormatTile(kind: kind) {
                        MeekerHaptics.lightTap()
                        onSelectKind(kind)
                    }
                }
            }
        }
    }
}

private struct WorkspaceEmptyFormatTile: View {
    let kind: PeerArtifactKind
    let onTap: () -> Void

    private var accent: Color {
        PeerArtifactPalette.accent(for: kind)
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 6) {
                    Image(systemName: kind.iconName)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(accent)
                        .frame(width: 26, height: 26)
                        .background(accent.opacity(0.14), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                    Spacer(minLength: 2)

                    Image(systemName: "plus.circle.fill")
                        .font(.subheadline)
                        .foregroundStyle(accent.opacity(0.85))
                }

                Text("+ \(kind.displayName)")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                Text(kind.summaryDescription)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(11)
            .frame(maxWidth: .infinity, minHeight: 100, alignment: .topLeading)
            .background(MeekerTheme.cardBackground.opacity(0.75), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        accent.opacity(0.36),
                        style: StrokeStyle(lineWidth: 1.2, dash: [5, 4])
                    )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Create \(kind.displayName): \(kind.summaryDescription)")
    }
}

// MARK: - Tab 3: Sources (User-Attached Sources + Web Research Citations)

private struct WorkspaceSourcesTabView: View {
    let snapshot: WorkspaceProjectSnapshot
    let isStartingEnrich: Bool
    let onTapImportSource: () -> Void
    let onDeleteUserSource: (String) -> Void
    let onTapEnrichWebResearch: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                WorkspaceUserSourcesSection(
                    sources: snapshot.userSources,
                    onTapImportSource: onTapImportSource,
                    onDeleteSource: onDeleteUserSource
                )

                WorkspaceWebCitationsSection(
                    webSources: snapshot.webSources,
                    isEnriching: snapshot.isEnrichingResearch || isStartingEnrich,
                    onTapEnrichWebResearch: onTapEnrichWebResearch
                )
            }
            .padding(.horizontal, 16)
            .padding(.top, 14)
            .padding(.bottom, 32)
        }
    }
}

private struct WorkspaceUserSourcesSection: View {
    let sources: [UserSourceAttachment]
    let onTapImportSource: () -> Void
    let onDeleteSource: (String) -> Void

    @State private var expandedIds: Set<String> = []
    @State private var pendingDelete: UserSourceAttachment?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("USER-ATTACHED SOURCES (\(sources.count))", systemImage: "doc.on.doc.fill")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)

                Spacer()

                if sources.count < 10 {
                    Button(action: onTapImportSource) {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.system(size: 10, weight: .bold))
                            Text("Import Source")
                                .font(.caption2.weight(.bold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5.5)
                        .background(MeekerTheme.amber.opacity(0.15), in: Capsule())
                        .foregroundStyle(MeekerTheme.amber)
                    }
                    .buttonStyle(.plain)
                }
            }

            if sources.isEmpty {
                Button(action: onTapImportSource) {
                    HStack(spacing: 10) {
                        Image(systemName: "paperclip.badge.ellipsis")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(MeekerTheme.amber)
                            .frame(width: 32, height: 32)
                            .background(MeekerTheme.amber.opacity(0.13), in: RoundedRectangle(cornerRadius: 9, style: .continuous))

                        VStack(alignment: .leading, spacing: 2) {
                            Text("+ Import PDF, YouTube, Web Article, Photo, or Notes")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(.leading)
                            Text("Every Studio artifact on this project will ground directly against your sources.")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                        }

                        Spacer(minLength: 4)

                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                            .foregroundStyle(MeekerTheme.amber)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .strokeBorder(
                                MeekerTheme.amber.opacity(0.32),
                                style: StrokeStyle(lineWidth: 1.1, dash: [5, 4])
                            )
                    )
                }
                .buttonStyle(.plain)
            } else {
                VStack(spacing: 9) {
                    ForEach(sources) { source in
                        WorkspaceUserSourceRow(
                            source: source,
                            isExpanded: expandedIds.contains(source.id),
                            onToggleExpand: {
                                MeekerHaptics.lightTap()
                                withAnimation(.snappy(duration: 0.22)) {
                                    if expandedIds.contains(source.id) {
                                        expandedIds.remove(source.id)
                                    } else {
                                        expandedIds.insert(source.id)
                                    }
                                }
                            },
                            onRequestDelete: {
                                MeekerHaptics.lightTap()
                                pendingDelete = source
                            }
                        )
                    }
                }
            }
        }
        .confirmationDialog(
            "Remove Attached Source?",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            titleVisibility: .visible
        ) {
            if let target = pendingDelete {
                Button("Remove \"\(target.title)\"", role: .destructive) {
                    let targetId = target.id
                    pendingDelete = nil
                    expandedIds.remove(targetId)
                    onDeleteSource(targetId)
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDelete = nil
            }
        } message: {
            Text("This removes the source from this project's knowledge base.")
        }
    }
}

private struct WorkspaceUserSourceRow: View {
    let source: UserSourceAttachment
    let isExpanded: Bool
    let onToggleExpand: () -> Void
    let onRequestDelete: () -> Void

    private var badge: (label: String, icon: String, color: Color) {
        PeerArtifactPalette.userSourceBadge(for: source.kind)
    }

    private var keyPoints: [String] {
        (source.keyPoints ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var hasDetails: Bool {
        !source.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !keyPoints.isEmpty
    }

    private var externalURL: URL? {
        guard let raw = source.url?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return nil
        }
        return url
    }

    private var metaLine: String {
        var parts: [String] = []
        if source.wordCount > 0 {
            parts.append("\(source.wordCount) words")
        }
        if let bytes = source.byteSize, bytes > 0 {
            parts.append(WorkspaceFormatters.byteCountLabel(bytes))
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 10) {
                Button {
                    if hasDetails { onToggleExpand() }
                } label: {
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: badge.icon)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(badge.color)
                            .frame(width: 30, height: 30)
                            .background(badge.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                        VStack(alignment: .leading, spacing: 2.5) {
                            HStack(spacing: 5) {
                                Text(badge.label)
                                    .font(.system(size: 9, weight: .bold))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(badge.color.opacity(0.14), in: Capsule())
                                    .foregroundStyle(badge.color)

                                if !metaLine.isEmpty {
                                    Text(metaLine)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }

                            Text(source.title)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if let externalURL {
                    Link(destination: externalURL) {
                        Image(systemName: "arrow.up.right.square")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(MeekerTheme.cobalt)
                            .padding(5)
                    }
                }

                if hasDetails {
                    Button(action: onToggleExpand) {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .padding(5)
                    }
                    .buttonStyle(.plain)
                }

                Button(action: onRequestDelete) {
                    Image(systemName: "trash")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(MeekerTheme.coral.opacity(0.85))
                        .padding(5)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Remove \(source.title)")
            }

            if isExpanded && hasDetails {
                VStack(alignment: .leading, spacing: 6) {
                    let summary = source.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !summary.isEmpty {
                        Text(summary)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    ForEach(Array(keyPoints.enumerated()), id: \.offset) { _, point in
                        HStack(alignment: .top, spacing: 6) {
                            Circle()
                                .fill(MeekerTheme.amber)
                                .frame(width: 4.5, height: 4.5)
                                .padding(.top, 5)
                            Text(point)
                                .font(.caption2)
                                .foregroundStyle(.primary.opacity(0.88))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.leading, 40)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(12)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.primary.opacity(0.07), lineWidth: 1)
        )
        .contextMenu {
            if let externalURL {
                Link(destination: externalURL) {
                    Label("Open Link", systemImage: "safari")
                }
            }
            Button(role: .destructive, action: onRequestDelete) {
                Label("Remove Source", systemImage: "trash")
            }
        }
    }
}

private struct WorkspaceWebCitationsSection: View {
    let webSources: [GroundingSource]
    let isEnriching: Bool
    let onTapEnrichWebResearch: () -> Void

    @State private var copiedCitations = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("WEB RESEARCH CITATIONS (\(webSources.count))", systemImage: "safari.fill")
                    .font(.system(size: 10, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)

                Spacer()

                if !webSources.isEmpty {
                    Button {
                        let list = webSources.enumerated().map { idx, src in
                            "[\(idx + 1)] \(src.title) — \(src.uri)"
                        }.joined(separator: "\n")
                        UIPasteboard.general.string = list
                        MeekerHaptics.lightTap()
                        copiedCitations = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.8))
                            copiedCitations = false
                        }
                    } label: {
                        Label(copiedCitations ? "Copied" : "Copy All", systemImage: copiedCitations ? "checkmark" : "doc.on.doc")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(MeekerTheme.amber)
                    }
                    .buttonStyle(.plain)
                }
            }

            if webSources.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text("No web research citations yet.")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.primary)

                    Text("Enrich this project with live Google Search citations to supplement your sources with up-to-date benchmarks, figures, and web references.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button(action: onTapEnrichWebResearch) {
                        HStack(spacing: 6) {
                            if isEnriching {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                            } else {
                                Image(systemName: "globe")
                                    .font(.caption.weight(.bold))
                            }
                            Text(isEnriching ? "Enriching with Web Research..." : "+ Enrich with Web Research")
                                .font(.caption.weight(.bold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(MeekerTheme.cobalt, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(isEnriching)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 15, style: .continuous)
                        .stroke(MeekerTheme.cobalt.opacity(0.24), lineWidth: 1)
                )
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(webSources.enumerated()), id: \.element.id) { idx, source in
                        if let url = URL(string: source.uri) {
                            Link(destination: url) {
                                citationRow(index: idx + 1, title: source.title, host: WorkspaceFormatters.cleanHost(for: source.uri))
                            }
                            .buttonStyle(.plain)
                        } else {
                            citationRow(index: idx + 1, title: source.title, host: source.uri)
                        }
                    }
                }
            }
        }
    }

    private func citationRow(index: Int, title: String, host: String) -> some View {
        HStack(spacing: 10) {
            Text("\(index)")
                .font(.caption2.monospacedDigit().weight(.bold))
                .foregroundStyle(MeekerTheme.amber)
                .frame(width: 22, height: 22)
                .background(MeekerTheme.amber.opacity(0.14), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                Text(title.isEmpty ? host : title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text(host)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Image(systemName: "arrow.up.right")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.tertiary)
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(Color.primary.opacity(0.06), lineWidth: 1)
        )
    }
}

// MARK: - Helper Subviews & Modals (Audio Player, Share Web Reader, Video Wrapper)

private struct WorkspaceInlineErrorBanner: View {
    let message: String

    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .font(.caption.weight(.medium))
            .foregroundStyle(MeekerTheme.coral)
            .fixedSize(horizontal: false, vertical: true)
            .padding(11)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MeekerTheme.coral.opacity(0.10), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(MeekerTheme.coral.opacity(0.28), lineWidth: 1)
            )
    }
}

private struct WorkspaceVideoPlayerCover: View {
    let presentation: VideoPlayerPresentation
    let onRefine: (() -> Void)?

    var body: some View {
        VStack(spacing: 0) {
            MeekerVideoPlayerSheet(presentation: presentation)

            if let onRefine {
                HStack(spacing: 10) {
                    Image(systemName: "wand.and.stars")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(MeekerTheme.warmGold)

                    Text("Want a different hook, pacing, or mode?")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.76))
                        .lineLimit(1)

                    Spacer(minLength: 4)

                    Button {
                        MeekerHaptics.lightTap()
                        onRefine()
                    } label: {
                        Text("Refine Video")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 6)
                            .background(VideoStudioCardView.videoAccent, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color.black)
                .overlay(alignment: .top) {
                    Rectangle()
                        .fill(Color.white.opacity(0.12))
                        .frame(height: 0.5)
                }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}

private struct WorkspaceAudioPlayerSheet: View {
    @Environment(\.dismiss) private var dismiss

    let reportId: String
    let title: String
    let subtitle: String
    let format: AudioProductionFormat
    let loadAudioFile: @MainActor @Sendable () async throws -> URL
    let onShareFile: (URL) -> Void

    @State private var isDownloading = false
    @State private var errorMessage: String?

    private var audioId: String { "full-audio-\(reportId)" }

    var body: some View {
        let player = AudioBriefPlayer.shared
        let isThisActive = player.isActive(id: audioId)
        let isPlaying = player.isCurrentlyPlaying(id: audioId)

        NavigationStack {
            VStack(spacing: 18) {
                HStack(spacing: 12) {
                    Image(systemName: format == .podcast ? "person.2.wave.2.fill" : "headphones.circle.fill")
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 52)
                        .background(
                            LinearGradient(
                                colors: PeerArtifactPalette.gradientColors(for: .audio, visualThemeId: nil),
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )

                    VStack(alignment: .leading, spacing: 3) {
                        Text(title)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)

                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)
                }

                VStack(spacing: 4) {
                    Slider(
                        value: Binding(
                            get: { isThisActive ? player.currentTime : 0 },
                            set: { if isThisActive { player.seek(to: $0) } }
                        ),
                        in: 0...max(1, isThisActive ? player.duration : 1)
                    )
                    .tint(PeerArtifactPalette.audioAccent)
                    .disabled(!isThisActive || player.duration <= 0)

                    HStack {
                        Text(WorkspaceFormatters.formatAudioTime(isThisActive ? player.currentTime : 0))
                        Spacer()
                        Text(WorkspaceFormatters.formatAudioTime(isThisActive ? player.duration : 0))
                    }
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(.secondary)
                }

                HStack(spacing: 22) {
                    Button {
                        player.skip(by: -15)
                    } label: {
                        Image(systemName: "gobackward.15")
                            .font(.title3.weight(.semibold))
                            .frame(width: 44, height: 44)
                            .background(Color.primary.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!isThisActive)

                    Button {
                        MeekerHaptics.lightTap()
                        let loader = loadAudioFile
                        player.togglePlayFile(id: audioId) {
                            try await loader()
                        }
                    } label: {
                        ZStack {
                            Circle()
                                .fill(PeerArtifactPalette.audioAccent)
                                .frame(width: 60, height: 60)
                            if isThisActive && player.isLoading {
                                ProgressView().tint(.white)
                            } else {
                                Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                                    .font(.title2.weight(.bold))
                                    .foregroundStyle(.white)
                            }
                        }
                    }
                    .buttonStyle(.plain)

                    Button {
                        player.skip(by: 15)
                    } label: {
                        Image(systemName: "goforward.15")
                            .font(.title3.weight(.semibold))
                            .frame(width: 44, height: 44)
                            .background(Color.primary.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!isThisActive)
                }

                HStack(spacing: 10) {
                    Button {
                        MeekerHaptics.lightTap()
                        player.cyclePlaybackRate()
                    } label: {
                        Text("Speed \(WorkspaceFormatters.formatRate(player.playbackRate))")
                            .font(.caption.monospacedDigit().weight(.bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Spacer()

                    Button {
                        downloadAndShare()
                    } label: {
                        HStack(spacing: 5) {
                            if isDownloading {
                                ProgressView().controlSize(.mini)
                            } else {
                                Image(systemName: "square.and.arrow.up")
                            }
                            Text(isDownloading ? "Preparing..." : "Share Audio")
                        }
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 13)
                        .padding(.vertical, 8)
                        .background(PeerArtifactPalette.audioAccent.opacity(0.15), in: Capsule())
                        .foregroundStyle(PeerArtifactPalette.audioAccent)
                    }
                    .buttonStyle(.plain)
                    .disabled(isDownloading)
                }

                if let errorMessage, !errorMessage.isEmpty {
                    WorkspaceInlineErrorBanner(message: errorMessage)
                }

                Spacer(minLength: 0)
            }
            .padding(20)
            .background(MeekerTheme.groupedBackground)
            .navigationTitle(format == .podcast ? "2-Host Podcast" : "Studio Audiobook")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    private func downloadAndShare() {
        guard !isDownloading else { return }
        isDownloading = true
        errorMessage = nil
        Task {
            defer { isDownloading = false }
            do {
                let fileURL = try await loadAudioFile()
                MeekerHaptics.actionApproved()
                onShareFile(fileURL)
            } catch {
                MeekerHaptics.warning()
                errorMessage = "Could not export audio: \(error.localizedDescription)"
            }
        }
    }
}

private struct WorkspaceShareSheet: View {
    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?
    @Environment(\.dismiss) private var dismiss

    let reportId: String
    let fallbackShareUrl: String?
    let fallbackExpiresAt: String?
    let onCreateLink: () async throws -> ReportShareLinkInfo
    let onRevokeLink: () async throws -> Void
    let onPresentSystemShare: (URL) -> Void

    @State private var isCreating = false
    @State private var isRevoking = false
    @State private var copiedLink = false
    @State private var errorMessage: String?

    @inline(never)
    private func resolveShareMeta() -> (urlString: String?, expiresAt: String?) {
        if let live = appModel?.whitePaperReports[reportId] {
            return (live.shareUrl, live.shareExpiresAt)
        }
        return (fallbackShareUrl, fallbackExpiresAt)
    }

    var body: some View {
        let meta = resolveShareMeta()
        let shareURLString = meta.urlString?.trimmingCharacters(in: .whitespacesAndNewlines)
        let shareURL = shareURLString.flatMap { $0.isEmpty ? nil : URL(string: $0) }

        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "globe")
                        .font(.title3.weight(.bold))
                        .foregroundStyle(PeerArtifactPalette.shareTeal)
                        .frame(width: 40, height: 40)
                        .background(PeerArtifactPalette.shareTeal.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Shareable Web Reader")
                            .font(.subheadline.weight(.bold))
                        Text("Creates a private 256-bit `/r/:token` link to read this project, 2.5D Story, and artifacts in any browser.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                if let shareURL {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(shareURL.absoluteString)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                        if let expires = meta.expiresAt, !expires.isEmpty {
                            Text("Expires \(String(expires.prefix(10)))")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }

                        HStack(spacing: 8) {
                            Button {
                                UIPasteboard.general.string = shareURL.absoluteString
                                MeekerHaptics.actionApproved()
                                copiedLink = true
                                appModel?.showToast("Web Reader link copied!")
                                Task {
                                    try? await Task.sleep(for: .seconds(2))
                                    copiedLink = false
                                }
                            } label: {
                                Label(copiedLink ? "Copied" : "Copy Link", systemImage: copiedLink ? "checkmark" : "doc.on.doc")
                                    .font(.caption.weight(.bold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                                    .background(PeerArtifactPalette.shareTeal, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    .foregroundStyle(.white)
                            }
                            .buttonStyle(.plain)

                            Button {
                                MeekerHaptics.lightTap()
                                onPresentSystemShare(shareURL)
                            } label: {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.caption.weight(.bold))
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 10)
                                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    .foregroundStyle(.primary)
                            }
                            .buttonStyle(.plain)

                            Link(destination: shareURL) {
                                Image(systemName: "safari.fill")
                                    .font(.caption.weight(.bold))
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 10)
                                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    .foregroundStyle(.primary)
                            }
                        }

                        Button(role: .destructive) {
                            revokeLink()
                        } label: {
                            HStack(spacing: 6) {
                                if isRevoking {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "xmark.shield")
                                }
                                Text(isRevoking ? "Revoking..." : "Revoke Share Link")
                            }
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 9)
                            .background(MeekerTheme.coral.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .foregroundStyle(MeekerTheme.coral)
                        }
                        .buttonStyle(.plain)
                        .disabled(isRevoking)
                    }
                    .padding(14)
                    .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                } else {
                    Button {
                        createLink()
                    } label: {
                        HStack(spacing: 7) {
                            if isCreating {
                                ProgressView().controlSize(.small).tint(.white)
                            } else {
                                Image(systemName: "link.badge.plus")
                            }
                            Text(isCreating ? "Generating 256-bit Link..." : "Create Shareable Web Link")
                        }
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(PeerArtifactPalette.shareTeal, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(isCreating)
                }

                if let errorMessage, !errorMessage.isEmpty {
                    WorkspaceInlineErrorBanner(message: errorMessage)
                }

                Spacer(minLength: 0)
            }
            .padding(18)
            .background(MeekerTheme.groupedBackground)
            .navigationTitle("Share Project")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    private func createLink() {
        guard !isCreating else { return }
        isCreating = true
        errorMessage = nil
        Task {
            defer { isCreating = false }
            do {
                let link = try await onCreateLink()
                if let urlStr = link.shareUrl {
                    UIPasteboard.general.string = urlStr
                }
                MeekerHaptics.actionApproved()
                appModel?.showToast("Shareable link copied to clipboard!")
            } catch {
                MeekerHaptics.warning()
                errorMessage = error.localizedDescription
            }
        }
    }

    private func revokeLink() {
        guard !isRevoking else { return }
        isRevoking = true
        errorMessage = nil
        Task {
            defer { isRevoking = false }
            do {
                try await onRevokeLink()
                MeekerHaptics.lightTap()
                appModel?.showToast("Shareable link revoked.")
            } catch {
                MeekerHaptics.warning()
                errorMessage = error.localizedDescription
            }
        }
    }
}
