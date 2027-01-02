import MeekerCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// MARK: - Per-Artifact Visual Identity & Formatting Helpers

enum PeerArtifactPalette {
    static let studyDeckAccent = Color(red: 0.39, green: 0.40, blue: 0.95)
    static let infographicAccent = Color(red: 0.48, green: 0.32, blue: 0.82)
    static let audioAccent = Color(red: 0.88, green: 0.50, blue: 0.12)

    static let orderedKinds: [PeerArtifactKind] = [
        .whitePaper, .tutorial, .studyDeck, .interactiveExplainer, .knowledgeMap, .practiceExam, .decisionMatrix, .slides, .googleDoc, .googleSheet,
        .infographic, .audio, .video, .parallaxStory
    ]

    static func accent(for kind: PeerArtifactKind) -> Color {
        switch kind {
        case .whitePaper: return MeekerTheme.amber
        case .tutorial: return TutorialStudioPalette.teal
        case .studyDeck: return studyDeckAccent
        case .interactiveExplainer: return InteractiveExplainerPalette.accent
        case .knowledgeMap: return KnowledgeMapPalette.accent
        case .practiceExam: return PracticeExamPalette.accent
        case .decisionMatrix: return DecisionMatrixPalette.accent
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
        case .tutorial:
            return [Color(red: 0.13, green: 0.22, blue: 0.26), Color(red: 0.09, green: 0.43, blue: 0.45)]
        case .studyDeck:
            return [Color(red: 0.14, green: 0.13, blue: 0.34), Color(red: 0.39, green: 0.40, blue: 0.95)]
        case .interactiveExplainer:
            return [Color(red: 0.05, green: 0.22, blue: 0.20), Color(red: 0.06, green: 0.54, blue: 0.44)]
        case .knowledgeMap:
            return [Color(red: 0.10, green: 0.11, blue: 0.30), Color(red: 0.24, green: 0.23, blue: 0.72)]
        case .practiceExam:
            return [Color(red: 0.26, green: 0.06, blue: 0.08), Color(red: 0.76, green: 0.17, blue: 0.21)]
        case .decisionMatrix:
            return [Color(red: 0.25, green: 0.15, blue: 0.05), Color(red: 0.68, green: 0.38, blue: 0.08)]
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

    static func userSourceBadge(for kind: UserSourceKind) -> (label: String, icon: String, color: Color) {
        switch kind {
        case .pdf: return ("PDF", "doc.fill", MeekerTheme.coral)
        case .pptx: return ("PPTX", "rectangle.stack.fill", Color(red: 0.85, green: 0.33, blue: 0.18))
        case .docx: return ("DOCX", "doc.fill", MeekerTheme.cobalt)
        case .audio: return ("Audio", "waveform.circle.fill", Color(red: 0.52, green: 0.32, blue: 0.86))
        case .youtube: return ("YouTube", "play.rectangle.fill", Color(red: 0.86, green: 0.14, blue: 0.14))
        case .url: return ("Web", "globe", MeekerTheme.cobalt)
        case .image: return ("Photo", "photo.fill", MeekerTheme.sage)
        case .text, .markdown: return ("Note", "note.text", MeekerTheme.amber)
        }
    }
}

enum WorkspaceExternalDropSupport {
    private static let extraExtensions = ["pptx", "docx", "md", "m4a", "aac", "ogg", "flac", "webm"]

    static let acceptedUTTypes: [UTType] = {
        var types: [UTType] = [
            .fileURL, .url, .pdf, .image, .png, .jpeg, .heic, .webP, .audio, .mpeg4Audio, .mp3, .wav, .plainText,
        ]
        for ext in extraExtensions {
            if let t = UTType(filenameExtension: ext), !types.contains(t) { types.append(t) }
        }
        return types
    }()

    private static let typedFileCandidates: [(utType: UTType, fallbackExt: String)] = {
        var list: [(UTType, String)] = []
        if let pptx = UTType(filenameExtension: "pptx") { list.append((pptx, "pptx")) }
        if let docx = UTType(filenameExtension: "docx") { list.append((docx, "docx")) }
        list.append(contentsOf: [
            (.pdf, "pdf"),
            (.mpeg4Audio, "m4a"),
            (.mp3, "mp3"),
            (.wav, "wav"),
            (.audio, "m4a"),
            (.png, "png"),
            (.jpeg, "jpg"),
            (.heic, "heic"),
            (.webP, "webp"),
            (.image, "jpg"),
        ])
        if let md = UTType(filenameExtension: "md") { list.append((md, "md")) }
        list.append((.plainText, "txt"))
        return list
    }()

    private enum DropCandidate {
        case directURL(provider: NSItemProvider, typeIdentifier: String)
        case typedFile(provider: NSItemProvider, typeIdentifier: String, fallbackExt: String)
    }

    private static func matchCandidate(for provider: NSItemProvider) -> DropCandidate? {
        if let directType = MeekerDropReceiver.directURLTypeIdentifier(for: provider) {
            return .directURL(provider: provider, typeIdentifier: directType)
        }
        if let matched = typedFileCandidates.first(where: {
            provider.hasItemConformingToTypeIdentifier($0.utType.identifier)
        }) {
            return .typedFile(
                provider: provider,
                typeIdentifier: matched.utType.identifier,
                fallbackExt: matched.fallbackExt
            )
        }
        return nil
    }

    private static func copyDroppedFileRepresentation(
        tempURL: URL?,
        suggestedName: String?,
        fallbackExt: String
    ) -> URL? {
        guard let tempURL else { return nil }
        let ext = tempURL.pathExtension.isEmpty ? fallbackExt : tempURL.pathExtension
        let stem = (suggestedName?.isEmpty == false ? suggestedName! : tempURL.deletingPathExtension().lastPathComponent)
            .replacingOccurrences(of: #"[^A-Za-z0-9._ -]"#, with: "_", options: .regularExpression)
        let fileName = stem.lowercased().hasSuffix(".\(ext.lowercased())") ? stem : "\(stem).\(ext)"
        let destURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-drop-\(UUID().uuidString.prefix(8))-\(fileName)")
        do {
            if FileManager.default.fileExists(atPath: destURL.path) {
                try? FileManager.default.removeItem(at: destURL)
            }
            try FileManager.default.copyItem(at: tempURL, to: destURL)
            return destURL
        } catch {
            return nil
        }
    }

    @MainActor
    static func handleDrop(
        providers: [NSItemProvider],
        onURLs: @escaping @MainActor ([URL]) -> Void
    ) -> Bool {
        let candidates = Array(
            providers
                .compactMap(matchCandidate(for:))
                .prefix(CaptureStagedAttachment.maxAttachments)
        )
        guard !candidates.isEmpty else { return false }

        let coordinator = MeekerDropReceiver.BatchCoordinator(totalCount: candidates.count, onURLs: onURLs)
        for (index, candidate) in candidates.enumerated() {
            switch candidate {
            case let .directURL(provider, typeIdentifier):
                MeekerDropReceiver.loadDirectURL(
                    from: provider,
                    typeIdentifier: typeIdentifier,
                    index: index,
                    coordinator: coordinator
                )
            case let .typedFile(provider, typeIdentifier, fallbackExt):
                let suggestedName = provider.suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines)
                provider.loadFileRepresentation(forTypeIdentifier: typeIdentifier) { tempURL, _ in
                    let destURL = Self.copyDroppedFileRepresentation(
                        tempURL: tempURL,
                        suggestedName: suggestedName,
                        fallbackExt: fallbackExt
                    )
                    Task { @MainActor in
                        coordinator.resolve(index: index, url: destURL)
                    }
                }
            }
        }
        return true
    }
}

private struct WorkspaceTakeaway: Identifiable, Sendable, Hashable {
    let id: Int
    let heading: String?
    let detail: String
}

private enum WorkspaceFormatters {
    private static let headingPrefixRegex = try! NSRegularExpression(pattern: #"^#{2,3}\s+"#)
    private static let numberedBulletRegex = try! NSRegularExpression(pattern: #"^\d+\.\s+"#)
    private static let bulletPrefixRegex = try! NSRegularExpression(pattern: #"^([-*•]|\d+\.)\s+"#)
    private static let markdownLinkRegex = try! NSRegularExpression(pattern: #"\[([^\]]+)\]\([^)]+\)"#)
    private static let whitespaceCollapseRegex = try! NSRegularExpression(pattern: #"\s+"#)

    private static func replacingRegex(_ regex: NSRegularExpression, in text: String, with template: String) -> String {
        let ns = text as NSString
        return regex.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: template)
    }

    private static func matchesRegex(_ regex: NSRegularExpression, in text: String) -> Bool {
        let ns = text as NSString
        return regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) != nil
    }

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
                    replacingRegex(headingPrefixRegex, in: line, with: "")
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
                || matchesRegex(numberedBulletRegex, in: line)
            guard isBullet else { continue }

            let cleanedBullet = stripMarkdownNoise(
                replacingRegex(bulletPrefixRegex, in: line, with: "")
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
        text = replacingRegex(markdownLinkRegex, in: text, with: "$1")
        text = text.replacingOccurrences(of: "**", with: "")
        text = text.replacingOccurrences(of: "__", with: "")
        text = text.replacingOccurrences(of: "`", with: "")
        text = replacingRegex(whitespaceCollapseRegex, in: text, with: " ")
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
        Int64(max(0, bytes)).formatted(.byteCount(style: .file))
    }

    static func storyShareURL(from baseShareUrl: String) -> URL? {
        ExternalWebURL.storyShareURL(from: baseShareUrl)
    }
}

// MARK: - 1. Today Jump-Back Shelf (Exported)

struct RecentArtifactsShelfView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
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
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                        isCollapsed.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles.rectangle.stack.fill")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(MeekerTheme.amber)

                        Text("JUMP BACK INTO ARTIFACTS")
                            .font(.caption2.weight(.bold))
                            .tracking(0.8)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        Text("1-tap open")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)

                        Image(systemName: isCollapsed ? "chevron.right" : "chevron.down")
                            .font(.caption2.weight(.bold))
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
    @ScaledMetric(relativeTo: .caption) private var rawCardWidth: CGFloat = 132
    @ScaledMetric(relativeTo: .caption) private var rawCardHeight: CGFloat = 80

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
        let cardSize = ProjectsLibraryLayout.shelfCardSize(
            scaledWidth: Double(rawCardWidth),
            scaledHeight: Double(rawCardHeight)
        )
        Button(action: onTap) {
            ZStack {
                if let thumbnail {
                    Color.clear
                        .frame(width: cardSize.width, height: cardSize.height)
                        .overlay {
                            Image(uiImage: thumbnail)
                                .resizable()
                                .scaledToFill()
                                .allowsHitTesting(false)
                        }
                        .clipped()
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
                                .font(.caption2.weight(.bold))
                            Text(artifact.kind.shortLabel)
                                .font(.caption2.weight(.bold))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2.5)
                        .background(accent.opacity(0.88), in: Capsule())
                        .foregroundStyle(.white)

                        if showDistinctBadge {
                            Text(artifact.badge)
                                .font(.caption2.weight(.bold))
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
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)

                        Text(artifact.projectTitle)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.76))
                            .lineLimit(1)
                    }
                }
                .padding(8)
            }
            .frame(width: cardSize.width, height: cardSize.height)
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(Color.white.opacity(0.18), lineWidth: 0.9)
            )
            .shadow(color: Color.black.opacity(0.12), radius: 4, y: 2)
        }
        .buttonStyle(.plain)
        .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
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
    var reportId: String? = nil

    var accent: Color {
        if let kind {
            return PeerArtifactPalette.accent(for: kind)
        }
        return MeekerTheme.amber
    }

    var iconName: String {
        kind?.iconName ?? "sparkles"
    }

    var cancelServerKind: String? {
        if id.hasSuffix("-wpv") { return "whitepaper_variant" }
        if id.hasSuffix("-wp") { return "whitepaper" }
        if id.hasSuffix("-enrich") { return "enrich" }
        guard let kind else { return nil }
        switch kind {
        case .whitePaper: return "whitepaper"
        case .slides: return "slides"
        case .googleSheet: return "sheet"
        case .infographic: return "infographic"
        case .video: return "video"
        case .audio: return "audio"
        case .parallaxStory: return "parallax_story"
        case .tutorial: return "tutorial"
        case .studyDeck: return "study_deck"
        case .interactiveExplainer: return "interactive_explainer"
        case .knowledgeMap: return "knowledge_map"
        case .practiceExam: return "practice_exam"
        case .decisionMatrix: return "decision_matrix"
        case .googleDoc: return nil
        }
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

    var sourceSummary: String {
        let origin: String
        switch originKind {
        case .userSources: origin = "Your sources only"
        case .hybrid: origin = "Your sources + web"
        case .webResearch: origin = "Web research"
        }
        return "\(origin) · \(totalSourcesCount) \(totalSourcesCount == 1 ? "source" : "sources")"
    }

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
    let instructions: String
}

private struct WhitePaperReaderPresentation: Identifiable {
    let id = UUID()
    let report: WhitePaperReport
    let initialVariantId: String?
}

private struct AudioPlayerPresentation: Identifiable, Sendable {
    let id: String
    let reportId: String
    let variantId: String?
    let title: String
    let subtitle: String
    let format: AudioProductionFormat
    let hostVoices: String?
    let initialChapters: [AudioChapter]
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
            fullAudioStatus: item.fullAudioStatus,
            fullAudioProgress: item.fullAudioProgress,
            fullAudioAssetId: item.hasCompletedFullAudio ? "audio-full" : nil,
            fullAudioDurationSeconds: item.fullAudioDurationSeconds,
            fullAudioFormat: item.fullAudioFormat,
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
        hasher.combine(r.tutorialStatus)
        hasher.combine(r.tutorialProgress)
        hasher.combine(r.tutorialStage)
        let tutVars = r.tutorialVariants ?? []
        hasher.combine(tutVars.count)
        hasher.combine(tutVars.last?.id)
        hasher.combine(r.studyDeckStatus)
        hasher.combine(r.studyDeckProgress)
        hasher.combine(r.studyDeckStage)
        hasher.combine(r.studyDeckDueCount)
        let deckVars = r.studyDeckVariants ?? []
        hasher.combine(deckVars.count)
        hasher.combine(deckVars.last?.id)
        hasher.combine(deckVars.last?.updatedAt)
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
        let shVars = r.sheetVariants ?? []
        hasher.combine(shVars.count)
        hasher.combine(shVars.last?.id)
        let docVars = r.googleDocVariants ?? []
        hasher.combine(docVars.count)
        hasher.combine(r.googleDocUrl)
        hasher.combine(r.fullAudioStatus?.rawValue)
        hasher.combine(r.fullAudioProgress)
        hasher.combine(r.fullAudioStage)
        hasher.combine(r.fullAudioFormat)
        hasher.combine(r.fullAudioImmersive)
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
        hasher.combine(item.tutorialStatus)
        hasher.combine(item.tutorialProgress)
        hasher.combine(item.tutorialCount)
        hasher.combine(item.studyDeckStatus)
        hasher.combine(item.studyDeckProgress)
        hasher.combine(item.studyDeckCount)
        hasher.combine(item.studyDeckDueCount)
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
        hasher.combine(item.fullAudioFormat)
        hasher.combine(item.userSourceCount)
        if let model {
            let ids: [String?] = [
                whitePaperReportId(for: item, in: model),
                videoReportId(for: item, in: model),
                parallaxReportId(for: item, in: model),
                infographicReportId(for: item, in: model),
                slidesReportId(for: item, in: model),
                sheetReportId(for: item, in: model),
                MeekerAppModel.briefTutorialReportId(for: item.id),
                MeekerAppModel.briefStudyDeckReportId(for: item.id),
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
                    progress: pct,
                    reportId: reportId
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
                    progress: pct,
                    reportId: reportId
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
                    progress: pct,
                    reportId: reportId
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
                    progress: pct,
                    reportId: reportId
                )
            )
        }

        if r.isTutorialRunning, seenKinds.insert("tutorial").inserted {
            let pct = max(4, min(99, r.tutorialProgress ?? 10))
            let stage = r.tutorialStage?.trimmingCharacters(in: .whitespacesAndNewlines)
            jobs.append(
                WorkspaceRunningJob(
                    id: "\(reportId)-tutorial",
                    kind: .tutorial,
                    title: "Building Tutorial",
                    stage: (stage?.isEmpty == false) ? stage! : "Verifying solutions & compiling PDF...",
                    progress: pct,
                    reportId: reportId
                )
            )
        }

        if r.isStudyDeckRunning, seenKinds.insert("study_deck").inserted {
            let pct = max(4, min(99, r.studyDeckProgress ?? 10))
            let stage = r.studyDeckStage?.trimmingCharacters(in: .whitespacesAndNewlines)
            jobs.append(
                WorkspaceRunningJob(
                    id: "\(reportId)-studydeck",
                    kind: .studyDeck,
                    title: "Building Study Deck",
                    stage: (stage?.isEmpty == false) ? stage! : "Crafting spaced-repetition flashcards & quizzes...",
                    progress: pct,
                    reportId: reportId
                )
            )
        }

        if r.isInteractiveExplainerRunning, seenKinds.insert("interactive_explainer").inserted {
            let pct = max(4, min(99, r.explainerProgress ?? 10))
            let stage = r.explainerStage?.trimmingCharacters(in: .whitespacesAndNewlines)
            jobs.append(
                WorkspaceRunningJob(
                    id: "\(reportId)-explainer",
                    kind: .interactiveExplainer,
                    title: "Building Interactive Explainer",
                    stage: (stage?.isEmpty == false) ? stage! : "Designing live levers, formulas & charts...",
                    progress: pct,
                    reportId: reportId
                )
            )
        }

        if r.isKnowledgeMapRunning, seenKinds.insert("knowledge_map").inserted {
            let pct = max(4, min(99, r.knowledgeMapProgress ?? 10))
            let stage = r.knowledgeMapStage?.trimmingCharacters(in: .whitespacesAndNewlines)
            jobs.append(
                WorkspaceRunningJob(
                    id: "\(reportId)-kmap",
                    kind: .knowledgeMap,
                    title: "Building Knowledge Map",
                    stage: (stage?.isEmpty == false) ? stage! : "Mapping concepts, prerequisites & citations...",
                    progress: pct,
                    reportId: reportId
                )
            )
        }

        if r.isPracticeExamRunning, seenKinds.insert("practice_exam").inserted {
            let pct = max(4, min(99, r.practiceExamProgress ?? 10))
            let stage = r.practiceExamStage?.trimmingCharacters(in: .whitespacesAndNewlines)
            jobs.append(
                WorkspaceRunningJob(
                    id: "\(reportId)-exam",
                    kind: .practiceExam,
                    title: "Building Practice Exam",
                    stage: (stage?.isEmpty == false) ? stage! : "Authoring timed exam questions & grading rubrics...",
                    progress: pct,
                    reportId: reportId
                )
            )
        }

        if r.isDecisionMatrixRunning, seenKinds.insert("decision_matrix").inserted {
            let pct = max(4, min(99, r.decisionMatrixProgress ?? 10))
            let stage = r.decisionMatrixStage?.trimmingCharacters(in: .whitespacesAndNewlines)
            jobs.append(
                WorkspaceRunningJob(
                    id: "\(reportId)-decision",
                    kind: .decisionMatrix,
                    title: "Building Decision Matrix",
                    stage: (stage?.isEmpty == false) ? stage! : "Scoring options, criteria weights & trade-offs...",
                    progress: pct,
                    reportId: reportId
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
                    progress: pct,
                    reportId: reportId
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
                    progress: pct,
                    reportId: reportId
                )
            )
        }

        if r.isGeneratingFullAudio, seenKinds.insert("audio").inserted {
            let pct = max(4, min(99, r.fullAudioProgress ?? 8))
            let stage = r.fullAudioStage?.trimmingCharacters(in: .whitespacesAndNewlines)
            let format = r.fullAudioFormat ?? .audiobook
            let isPodcast = format != .audiobook
            jobs.append(
                WorkspaceRunningJob(
                    id: "\(reportId)-audio",
                    kind: .audio,
                    title: isPodcast ? "Producing \(format.displayName)" : "Narrating Audiobook",
                    stage: (stage?.isEmpty == false)
                        ? stage!
                        : (isPodcast ? "Recording studio podcast hosts..." : "Narrating audio chapters..."),
                    progress: pct,
                    reportId: reportId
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
                    progress: 38,
                    reportId: reportId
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
                    progress: pct,
                    reportId: reportId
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
            if let cast = report.fullAudioCastLabel { parts.append(cast) }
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
        let resolvedParallaxId = model.flatMap { parallaxReportId(for: item, in: $0) }

        if let model {
            let candidateIds: [String?] = [
                whitePaperReportId(for: item, in: model),
                videoReportId(for: item, in: model),
                resolvedParallaxId,
                infographicReportId(for: item, in: model),
                slidesReportId(for: item, in: model),
                sheetReportId(for: item, in: model),
                MeekerAppModel.briefTutorialReportId(for: item.id),
                MeekerAppModel.briefStudyDeckReportId(for: item.id),
            ]
            var seenIds = Set<String>()
            for id in candidateIds {
                if let id, seenIds.insert(id).inserted {
                    collectRunningJobs(from: id, in: model, into: &jobs, seenKinds: &seenKinds)
                }
            }
        }

        let normalizedWhitePaperId: String? = {
            guard let raw = item.whitePaperId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else {
                return nil
            }
            return raw
        }()

        // Fallback job indicators directly from ActionItem metadata before report hydration finishes
        if item.isGeneratingVideo, seenKinds.insert("video").inserted {
            let reportId = !item.hasCompletedWhitePaper
                ? MeekerAppModel.briefVideoReportId(for: item.id)
                : (normalizedWhitePaperId ?? MeekerAppModel.briefVideoReportId(for: item.id))
            jobs.append(WorkspaceRunningJob(
                id: "\(item.id)-vid",
                kind: .video,
                title: "Rendering Video",
                stage: "Generating narrated video...",
                progress: max(4, min(99, item.videoProgress ?? 10)),
                reportId: reportId
            ))
        }
        if item.isGeneratingParallaxStory, seenKinds.insert("parallax").inserted {
            let reportId = resolvedParallaxId
                ?? normalizedWhitePaperId
                ?? MeekerAppModel.briefVideoReportId(for: item.id)
            jobs.append(WorkspaceRunningJob(
                id: "\(item.id)-ps",
                kind: .parallaxStory,
                title: "Building 2.5D Story",
                stage: "Rendering 3-plane depth chapters...",
                progress: 18,
                reportId: reportId
            ))
        }
        if item.isGeneratingTutorial, seenKinds.insert("tutorial").inserted {
            let reportId = normalizedWhitePaperId ?? MeekerAppModel.briefTutorialReportId(for: item.id)
            jobs.append(WorkspaceRunningJob(
                id: "\(item.id)-tut",
                kind: .tutorial,
                title: "Building Tutorial",
                stage: "Verifying steps & compiling PDF...",
                progress: max(4, min(99, item.tutorialProgress ?? 12)),
                reportId: reportId
            ))
        }
        if item.isGeneratingStudyDeck, seenKinds.insert("study_deck").inserted {
            let reportId = normalizedWhitePaperId ?? MeekerAppModel.briefStudyDeckReportId(for: item.id)
            jobs.append(WorkspaceRunningJob(
                id: "\(item.id)-deck",
                kind: .studyDeck,
                title: "Building Study Deck",
                stage: "Crafting spaced-repetition flashcards & quizzes...",
                progress: max(4, min(99, item.studyDeckProgress ?? 12)),
                reportId: reportId
            ))
        }
        if item.isGeneratingInfographic, seenKinds.insert("infographic").inserted {
            let reportId = !item.hasCompletedWhitePaper
                ? MeekerAppModel.briefInfographicReportId(for: item.id)
                : (normalizedWhitePaperId ?? MeekerAppModel.briefInfographicReportId(for: item.id))
            jobs.append(WorkspaceRunningJob(
                id: "\(item.id)-inf",
                kind: .infographic,
                title: "Designing 4K Poster",
                stage: "Rendering 4K Nano Banana infographic...",
                progress: max(4, min(99, item.infographicProgress ?? 10)),
                reportId: reportId
            ))
        }
        if item.isGeneratingGoogleSlides, seenKinds.insert("slides").inserted {
            let reportId = normalizedWhitePaperId ?? MeekerAppModel.briefSlidesReportId(for: item.id)
            jobs.append(WorkspaceRunningJob(
                id: "\(item.id)-sl",
                kind: .slides,
                title: "Building Slides Deck",
                stage: "Designing slides & speaker notes...",
                progress: max(4, min(99, item.googleSlidesProgress ?? 10)),
                reportId: reportId
            ))
        }
        if item.isGeneratingFullAudio, seenKinds.insert("audio").inserted {
            jobs.append(WorkspaceRunningJob(
                id: "\(item.id)-aud",
                kind: .audio,
                title: "Rendering \(item.fullAudioFormat?.displayName ?? "Audio")",
                stage: "Recording voices…",
                progress: max(4, min(99, item.fullAudioProgress ?? 10)),
                reportId: normalizedWhitePaperId
            ))
        }
        if item.isGeneratingGoogleSheet, seenKinds.insert("sheet").inserted {
            let reportId = normalizedWhitePaperId ?? MeekerAppModel.briefSheetReportId(for: item.id)
            jobs.append(WorkspaceRunningJob(
                id: "\(item.id)-sh",
                kind: .googleSheet,
                title: "Building Google Sheet",
                stage: "Structuring workbook & formulas...",
                progress: max(4, min(99, item.googleSheetProgress ?? 10)),
                reportId: reportId
            ))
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
    static func resolveTutorialPresentation(
        for artifact: UnifiedArtifactDescriptor,
        in model: MeekerAppModel
    ) -> TutorialPlayerPresentation? {
        guard let report = model.whitePaperReports[artifact.reportId] else { return nil }
        let variants = report.tutorialVariants ?? []
        let matched: TutorialVariant? = {
            if let exact = variants.first(where: { $0.id == artifact.variantId }) {
                return exact
            }
            if let activeId = report.tutorialActiveVariantId,
               let active = variants.first(where: { $0.id == activeId }) {
                return active
            }
            return variants.last
        }()
        guard let matched else { return nil }
        return TutorialPlayerPresentation(
            id: "\(artifact.reportId)-\(matched.id)",
            reportId: artifact.reportId,
            variant: matched
        )
    }

    @inline(never)
    static func resolveStudyDeckPresentation(
        for artifact: UnifiedArtifactDescriptor,
        in model: MeekerAppModel
    ) -> StudyDeckPresentation {
        let report = model.whitePaperReports[artifact.reportId]
        let variants = report?.studyDeckVariants ?? []
        let matched: StudyDeckVariant? = {
            if let exact = variants.first(where: { $0.id == artifact.variantId }) {
                return exact
            }
            if let activeId = report?.studyDeckActiveVariantId,
               let active = variants.first(where: { $0.id == activeId }) {
                return active
            }
            return variants.last
        }()
        let resolvedVariantId = matched?.id ?? (artifact.variantId == "deck-main" ? nil : artifact.variantId)
        let rawTitle = matched?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let resolvedTitle = !rawTitle.isEmpty ? rawTitle : artifact.title
        return StudyDeckPresentation(
            reportId: artifact.reportId,
            variantId: resolvedVariantId,
            title: resolvedTitle
        )
    }

    @inline(never)
    static func resolveExplainerPresentation(
        for artifact: UnifiedArtifactDescriptor,
        in model: MeekerAppModel
    ) -> InteractiveExplainerPresentation? {
        guard let report = model.whitePaperReports[artifact.reportId] else { return nil }
        let variants = report.explainerVariants ?? []
        let matched = variants.first(where: { $0.id == artifact.variantId })
            ?? report.activeExplainerVariant
            ?? variants.last
        guard let matched else { return nil }
        return InteractiveExplainerPresentation(reportId: artifact.reportId, variant: matched)
    }

    @inline(never)
    static func resolveKnowledgeMapPresentation(
        for artifact: UnifiedArtifactDescriptor,
        in model: MeekerAppModel
    ) -> KnowledgeMapPresentation? {
        guard let report = model.whitePaperReports[artifact.reportId] else { return nil }
        let variants = report.knowledgeMapVariants ?? []
        let matched = variants.first(where: { $0.id == artifact.variantId })
            ?? report.activeKnowledgeMapVariant
            ?? variants.last
        guard let matched else { return nil }
        return KnowledgeMapPresentation(reportId: artifact.reportId, variant: matched)
    }

    @inline(never)
    static func resolvePracticeExamPresentation(
        for artifact: UnifiedArtifactDescriptor,
        in model: MeekerAppModel
    ) -> PracticeExamPresentation? {
        guard let report = model.whitePaperReports[artifact.reportId] else { return nil }
        let variants = report.practiceExamVariants ?? []
        let matched = variants.first(where: { $0.id == artifact.variantId })
            ?? report.activePracticeExamVariant
            ?? variants.last
        guard let matched else { return nil }
        return PracticeExamPresentation(reportId: artifact.reportId, variant: matched)
    }

    @inline(never)
    static func resolveDecisionMatrixPresentation(
        for artifact: UnifiedArtifactDescriptor,
        in model: MeekerAppModel
    ) -> DecisionMatrixPresentation? {
        guard let report = model.whitePaperReports[artifact.reportId] else { return nil }
        let variants = report.decisionMatrixVariants ?? []
        let matched = variants.first(where: { $0.id == artifact.variantId })
            ?? report.activeDecisionMatrixVariant
            ?? variants.last
        guard let matched else { return nil }
        return DecisionMatrixPresentation(reportId: artifact.reportId, variant: matched)
    }

    @inline(never)
    static func resolveNativeSlidesPresentation(
        for artifact: UnifiedArtifactDescriptor,
        in model: MeekerAppModel
    ) -> NativeSlidesPresentation? {
        guard let report = model.whitePaperReports[artifact.reportId] else { return nil }
        let variants = report.resolvedSlidesVariants
        let matched = variants.first(where: { $0.id == artifact.variantId || $0.slidesId == artifact.variantId })
            ?? variants.last
        guard let matched, matched.hasNativeSlides else { return nil }
        return NativeSlidesPresentation(reportId: artifact.reportId, variant: matched)
    }

    @inline(never)
    static func resolveDataWorkbookPresentation(
        for artifact: UnifiedArtifactDescriptor,
        in model: MeekerAppModel
    ) -> DataWorkbookPresentation? {
        guard let report = model.whitePaperReports[artifact.reportId] else { return nil }
        let variants = report.resolvedSheetVariants
        let matched = variants.first(where: { $0.id == artifact.variantId || $0.sheetId == artifact.variantId })
            ?? variants.last
        guard let matched, matched.hasNativeWorkbook else { return nil }
        return DataWorkbookPresentation(reportId: artifact.reportId, variant: matched)
    }

    @inline(never)
    static func resolveDocumentStudioPresentation(
        for artifact: UnifiedArtifactDescriptor,
        in model: MeekerAppModel
    ) -> DocumentStudioPresentation? {
        guard let report = model.whitePaperReports[artifact.reportId] else { return nil }
        let variants = report.resolvedGoogleDocVariants
        let matched = variants.first(where: { $0.id == artifact.variantId || $0.docId == artifact.variantId })
            ?? variants.last
        guard let matched, matched.hasNativeDocument else { return nil }
        return DocumentStudioPresentation(reportId: artifact.reportId, variant: matched)
    }

    @inline(never)
    static func resolveAudioPlayerMeta(
        for item: ActionItem,
        preferredReportId: String?,
        variantId: String? = nil,
        in model: MeekerAppModel
    ) -> AudioPlayerPresentation {
        let fallbackId = preferredReportId ?? resolveWorkspaceReportId(for: item, in: model) ?? item.whitePaperId ?? "wp_\(item.id)"
        guard let cachedId = cachedWorkspaceReportId(for: item, preferredReportId: preferredReportId, in: model),
              let report = model.whitePaperReports[cachedId] else {
            let format = item.fullAudioFormat ?? .audiobook
            return AudioPlayerPresentation(
                id: "\(fallbackId)-\(variantId ?? "default")",
                reportId: fallbackId,
                variantId: variantId,
                title: item.title,
                subtitle: format.displayName,
                format: format,
                hostVoices: nil,
                initialChapters: []
            )
        }
        let variants = report.resolvedAudioVariants
        let matchedVariant: AudioVariant? = {
            if let vid = variantId?.trimmingCharacters(in: .whitespacesAndNewlines), !vid.isEmpty {
                return variants.first(where: { $0.id == vid || $0.assetId == vid }) ?? variants.last
            }
            if let activeId = report.audioActiveVariantId {
                return variants.first(where: { $0.id == activeId }) ?? variants.last
            }
            return variants.last
        }()
        let format = matchedVariant?.format ?? report.fullAudioFormat ?? item.fullAudioFormat ?? .audiobook
        let hostVoices = matchedVariant?.castLabel ?? report.fullAudioCastLabel
        var subtitleParts: [String] = [format.displayName]
        if let style = matchedVariant?.podcastStyle, format != .audiobook {
            subtitleParts.append(style.displayName)
        }
        if let hostVoices { subtitleParts.append(hostVoices) }
        if let dur = matchedVariant?.formattedDuration ?? report.formattedFullAudioDuration {
            subtitleParts.append(dur)
        }
        let rawTitle = matchedVariant?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = !rawTitle.isEmpty ? rawTitle : (report.title.isEmpty ? item.title : report.title)
        let resolvedVariantId = matchedVariant?.id ?? variantId
        return AudioPlayerPresentation(
            id: "\(report.id)-\(resolvedVariantId ?? "default")",
            reportId: report.id,
            variantId: resolvedVariantId,
            title: title,
            subtitle: subtitleParts.joined(separator: " · "),
            format: format,
            hostVoices: hostVoices,
            initialChapters: matchedVariant?.chapters ?? []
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
    ) async -> UIImage? {
        guard let r = model.whitePaperReports[reportId],
              let asset = r.assets.first(where: { $0.id == assetId }) ?? r.coverAsset,
              let payload = await model.loadWhitePaperAssetPayloadAsync(reportId: reportId, asset: asset),
              !payload.data.isEmpty else {
            return nil
        }
        return await DecodedImageCache.shared.image(
            namespace: "wp-cover",
            id: "\(reportId)::\(asset.id)",
            data: payload.data,
            maxPixelDimension: ThumbnailDecodePolicy.shelfCardMaxPixelDimension
        )
    }

    static func loadThumbnail(
        kind: PeerArtifactKind,
        reportId: String,
        assetId: String,
        in model: MeekerAppModel
    ) async -> UIImage? {
        let trimmedAsset = assetId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAsset.isEmpty else { return nil }
        let maxPx = ThumbnailDecodePolicy.shelfCardMaxPixelDimension
        switch kind {
        case .video:
            let data: Data?
            if let cached = model.cachedVideoThumbnailData(reportId: reportId, assetId: trimmedAsset) {
                data = cached
            } else {
                data = try? await model.loadVideoThumbnailData(reportId: reportId, assetId: trimmedAsset, forceRefresh: false)
            }
            guard let data, !data.isEmpty else { return nil }
            return await DecodedImageCache.shared.image(
                namespace: "video-thumb",
                id: "\(reportId)::\(trimmedAsset)",
                data: data,
                maxPixelDimension: maxPx
            )
        case .parallaxStory:
            return await model.loadParallaxStoryThumbnail(reportId: reportId, assetId: trimmedAsset)
        case .tutorial:
            return await model.loadTutorialThumbnail(reportId: reportId, assetId: trimmedAsset)
        case .studyDeck:
            return await model.loadStudyDeckThumbnail(reportId: reportId, assetId: trimmedAsset)
        case .interactiveExplainer:
            return await model.loadInteractiveExplainerThumbnail(reportId: reportId, assetId: trimmedAsset)
        case .knowledgeMap:
            return await model.loadKnowledgeMapThumbnail(reportId: reportId, assetId: trimmedAsset)
        case .practiceExam:
            return await model.loadPracticeExamThumbnail(reportId: reportId, assetId: trimmedAsset)
        case .decisionMatrix:
            return await model.loadDecisionMatrixThumbnail(reportId: reportId, assetId: trimmedAsset)
        case .infographic:
            let cacheKey = MeekerAppModel.infographicCacheKey(reportId: reportId, assetId: trimmedAsset)
            let data: Data?
            if let cached = model.infographicImageCache[cacheKey] {
                data = cached
            } else {
                data = try? await model.loadInfographicImageData(reportId: reportId, assetId: trimmedAsset, forceRefresh: false)
            }
            guard let data, !data.isEmpty else { return nil }
            return await DecodedImageCache.shared.image(
                namespace: "infographic-thumb",
                id: cacheKey,
                data: data,
                maxPixelDimension: maxPx
            )
        case .whitePaper:
            return await loadWhitePaperCoverImage(reportId: reportId, assetId: trimmedAsset, in: model)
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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let item: ActionItem
    let initialLaunch: ProjectWorkspaceInitialLaunch
    var onRerunResearch: ((ResearchDepth) async -> Void)? = nil

    @State private var selectedTab: ProjectWorkspaceTab = .brief
    @State private var confirmWeb = false
    @State private var showingChat = false
    @State private var startWithVoice = false
    @State private var workspaceSize: CGSize = .zero
    @State private var showChatInspector = true
    @State private var focusSidePaneOnOpen = false
    @State private var chatFocusTrigger = 0
    @State private var chatVoiceTrigger = 0
    @State private var isChatComposerFocused = false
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
    @State private var tutorialPresentation: TutorialPlayerPresentation?
    @State private var studyDeckPresentation: StudyDeckPresentation?
    @State private var explainerPresentation: InteractiveExplainerPresentation?
    @State private var knowledgeMapPresentation: KnowledgeMapPresentation?
    @State private var practiceExamPresentation: PracticeExamPresentation?
    @State private var decisionMatrixPresentation: DecisionMatrixPresentation?
    @State private var nativeSlidesPresentation: NativeSlidesPresentation?
    @State private var dataWorkbookPresentation: DataWorkbookPresentation?
    @State private var documentStudioPresentation: DocumentStudioPresentation?
    @State private var infographicLightboxPresentation: InfographicLightboxPresentation?
    @State private var audioPlayerPresentation: AudioPlayerPresentation?
    @State private var showImportSourceSheet = false
    @State private var showShareWebReaderSheet = false
    @State private var showCourseCollectionSheet = false
    @State private var isDropTargeted = false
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
        let tutPhase = current.isGeneratingTutorial ? "run" : (current.hasCompletedTutorial ? "done" : "none")
        let deckPhase = current.isGeneratingStudyDeck ? "run" : (current.hasCompletedStudyDeck ? "done" : "none")
        let infPhase = current.isGeneratingInfographic ? "run" : (current.hasCompletedInfographic ? "done" : "none")
        let slPhase = current.isGeneratingGoogleSlides ? "run" : (current.hasCompletedGoogleSlides ? "done" : "none")
        let shPhase = current.isGeneratingGoogleSheet ? "run" : (current.hasCompletedGoogleSheet ? "done" : "none")
        let audPhase = current.isGeneratingFullAudio ? "run" : (current.hasCompletedFullAudio ? "done" : "none")
        return "\(current.id)|\(current.whitePaperId ?? "")|\(wpPhase)|\(vidPhase)|\(psPhase)|\(tutPhase)|\(deckPhase)|\(infPhase)|\(slPhase)|\(shPhase)|\(audPhase)"
    }

    @inline(never)
    private func resolveUnifiedArtifacts(for current: ActionItem) -> [UnifiedArtifactDescriptor] {
        guard let appModel else { return [] }
        return appModel.unifiedArtifacts(for: current)
    }

    private var hasPresentedChildModal: Bool {
        creatorPresentation != nil
            || readerPresentation != nil
            || videoRefinePresentation != nil
            || audioPlayerPresentation != nil
            || showImportSourceSheet
            || showShareWebReaderSheet
            || shareFileURL != nil
            || videoPlayerPresentation != nil
            || parallaxPresentation != nil
            || tutorialPresentation != nil
            || studyDeckPresentation != nil
            || explainerPresentation != nil
            || knowledgeMapPresentation != nil
            || practiceExamPresentation != nil
            || decisionMatrixPresentation != nil
            || nativeSlidesPresentation != nil
            || dataWorkbookPresentation != nil
            || documentStudioPresentation != nil
            || infographicLightboxPresentation != nil
            || pendingDeleteArtifact != nil
            || confirmWeb
    }

    var body: some View {
        let current = liveItem
        let _ = WorkspaceReportResolver.computeLiveFingerprint(for: current, in: appModel)
        let snapshot = WorkspaceReportResolver.buildSnapshot(for: current, in: appModel)
        let artifacts = resolveUnifiedArtifacts(for: current)
        let canSplitChat = workspaceSize.width >= 900 && !dynamicTypeSize.isAccessibilitySize && appModel != nil
        let showSplitChat = canSplitChat && showChatInspector
        let isCompactChat = showingChat && !showSplitChat
        let chatPaneWidth = min(420, max(340, floor(workspaceSize.width * 0.34)))
        let primaryWidth = showSplitChat ? max(480, workspaceSize.width - chatPaneWidth - 1) : workspaceSize.width

        NavigationStack {
            HStack(spacing: 0) {
                primaryWorkspaceColumn(
                    current: current,
                    snapshot: snapshot,
                    artifacts: artifacts,
                    availableWidth: primaryWidth,
                    canSplitChat: canSplitChat,
                    showSplitChat: showSplitChat,
                    isCompactChat: isCompactChat
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                if showSplitChat, let appModel {
                    Divider()
                    ProjectConversationView(
                        session: appModel.projectChats.session(for: current.id, userID: appModel.cloudSettings.userId),
                        model: appModel,
                        item: current,
                        title: snapshot.title,
                        scope: snapshot.sourceSummary,
                        userSources: snapshot.userSources,
                        webSources: snapshot.webSources,
                        startWithVoice: startWithVoice,
                        isSidePane: true,
                        autoFocus: focusSidePaneOnOpen,
                        focusTrigger: chatFocusTrigger,
                        voiceTrigger: chatVoiceTrigger,
                        onAttach: { showImportSourceSheet = true },
                        onNavigate: { tab in
                            selectedTab = tab
                            selectedStudioFilter = nil
                        },
                        onCreate: { kind, prompt in
                            presentArtifactCreator(initialKind: kind, instructions: prompt)
                        },
                        onCloseSidePane: {
                            startWithVoice = false
                            focusSidePaneOnOpen = false
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                                showChatInspector = false
                            }
                        },
                        onFocusChanged: { isChatComposerFocused = $0 }
                    )
                    .frame(width: chatPaneWidth)
                    .frame(maxHeight: .infinity)
                    .background(MeekerTheme.canvas)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
                }
            }
            .onGeometryChange(for: CGSize.self) { proxy in
                proxy.size
            } action: { newSize in
                if abs(newSize.width - workspaceSize.width) >= 1 || abs(newSize.height - workspaceSize.height) >= 1 {
                    workspaceSize = newSize
                }
            }
            .onChange(of: canSplitChat) { _, canSplit in
                if canSplit && showingChat {
                    showChatInspector = true
                    showingChat = false
                }
            }
            .background(MeekerTheme.groupedBackground)
            .background {
                if MeekerPlatform.isMac && !isChatComposerFocused && !hasPresentedChildModal {
                    Button("") {
                        if isCompactChat { showingChat = false } else { dismiss() }
                    }
                    .keyboardShortcut(.cancelAction)
                    .opacity(0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .tint(MeekerTheme.amber)
            .navigationTitle(isCompactChat ? "Project chat" : "")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        if isCompactChat { showingChat = false } else { dismiss() }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left").fontWeight(.semibold)
                            Text(isCompactChat ? "Project" : "Projects")
                        }
                    }
                    .keyboardShortcut("[", modifiers: .command)
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if canSplitChat {
                        Button {
                            MeekerHaptics.lightTap()
                            startWithVoice = false
                            focusSidePaneOnOpen = false
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                                showChatInspector.toggle()
                            }
                        } label: {
                            Image(systemName: "sidebar.right")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(showChatInspector ? MeekerTheme.amber : Color.primary)
                        }
                        .accessibilityLabel(showChatInspector ? "Hide project chat" : "Show project chat")
                        .keyboardShortcut("s", modifiers: [.command, .option])
                    }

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
                            showCourseCollectionSheet = true
                        } label: {
                            Label(
                                liveItem.collectionName != nil ? "Course: \(liveItem.collectionName!)" : "Course & Target Date…",
                                systemImage: "folder.badge.gearshape"
                            )
                        }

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

                        Button {
                            MeekerHaptics.lightTap()
                            let target = liveItem
                            Task {
                                await appModel?.upgradeToWhitePaper(target)
                            }
                        } label: {
                            Label("Run Deep Research", systemImage: "sparkles.rectangle.stack")
                        }
                        .disabled(isRefreshing || liveItem.isWhitePaperGenerating)

                        if onRerunResearch != nil {
                            Button {
                                MeekerHaptics.lightTap()
                                if snapshot.originKind == .userSources {
                                    confirmWeb = true
                                } else {
                                    rerunWebResearch()
                                }
                            } label: {
                                Label(snapshot.originKind == .userSources ? "Add web research" : "Refresh web synthesis", systemImage: "globe")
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
            .alert("Add web research?", isPresented: $confirmWeb) {
                Button("Cancel", role: .cancel) {}
                Button("Add web research") {
                    triggerEnrichWebResearch(reportId: snapshot.reportId)
                }
            } message: {
                Text("Meeker will search the web for this topic and add citations to the project. Your original sources stay attached. Future work can use both.")
            }
            .sheet(isPresented: $showCourseCollectionSheet) {
                if let appModel {
                    ProjectCourseCollectionSheet(
                        item: liveItem,
                        existingCollections: appModel.courseCollections.map(\.name)
                    ) { name, targetDate, label in
                        appModel.updateProjectCollection(
                            itemId: liveItem.id,
                            collectionName: name,
                            targetDate: targetDate,
                            targetDateLabel: label
                        )
                    }
                }
            }
            .onDrop(of: WorkspaceExternalDropSupport.acceptedUTTypes, isTargeted: $isDropTargeted) { providers in
                let targetItem = liveItem
                return WorkspaceExternalDropSupport.handleDrop(providers: providers) { urls in
                    Task { await appModel?.importExternalFileURLs(urls, into: targetItem) }
                }
            }
            .overlay {
                if isDropTargeted {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .stroke(MeekerTheme.amber, style: StrokeStyle(lineWidth: 3, dash: [8, 6]))
                        .padding(8)
                        .allowsHitTesting(false)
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
                    onConfirmDelete: { artifact in confirmDeleteArtifact(artifact) },
                    onOpenArtifacts: {
                        selectedStudioFilter = nil
                        selectedTab = .artifacts
                        showingChat = false
                    }
                )
            )
            .modifier(
                WorkspaceMediaCoversModifier(
                    appModel: appModel,
                    liveItem: liveItem,
                    videoPlayerPresentation: $videoPlayerPresentation,
                    videoPlayerArtifact: $videoPlayerArtifact,
                    parallaxPresentation: $parallaxPresentation,
                    tutorialPresentation: $tutorialPresentation,
                    studyDeckPresentation: $studyDeckPresentation,
                    explainerPresentation: $explainerPresentation,
                    knowledgeMapPresentation: $knowledgeMapPresentation,
                    practiceExamPresentation: $practiceExamPresentation,
                    decisionMatrixPresentation: $decisionMatrixPresentation,
                    nativeSlidesPresentation: $nativeSlidesPresentation,
                    dataWorkbookPresentation: $dataWorkbookPresentation,
                    documentStudioPresentation: $documentStudioPresentation,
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
    private func primaryWorkspaceColumn(
        current: ActionItem,
        snapshot: WorkspaceProjectSnapshot,
        artifacts: [UnifiedArtifactDescriptor],
        availableWidth: CGFloat,
        canSplitChat: Bool,
        showSplitChat: Bool,
        isCompactChat: Bool
    ) -> some View {
        let isWideHeader = (availableWidth >= 640 || showSplitChat) && !dynamicTypeSize.isAccessibilitySize
        let showInlineStudioCTA = showSplitChat && selectedTab != .studio && availableWidth >= 660

        VStack(spacing: 0) {
            if isCompactChat, let appModel {
                ProjectConversationView(
                    session: appModel.projectChats.session(for: current.id, userID: appModel.cloudSettings.userId),
                    model: appModel, item: current,
                    title: snapshot.title, scope: snapshot.sourceSummary,
                    userSources: snapshot.userSources, webSources: snapshot.webSources,
                    startWithVoice: startWithVoice,
                    onAttach: { showImportSourceSheet = true },
                    onNavigate: { tab in
                        selectedTab = tab
                        selectedStudioFilter = nil
                        showingChat = false
                    },
                    onCreate: { kind, prompt in
                        presentArtifactCreator(initialKind: kind, instructions: prompt)
                    },
                    onFocusChanged: { isChatComposerFocused = $0 }
                )
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(snapshot.title)
                            .font(.title.bold())
                            .lineLimit(isWideHeader ? 3 : 2)
                            .accessibilityAddTraits(.isHeader)
                        Button { selectedTab = .sources } label: {
                            Label(snapshot.sourceSummary, systemImage: snapshot.originKind == .userSources ? "lock" : "globe")
                                .font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, isWideHeader ? 28 : 20)
                    .padding(.vertical, 12)

                    if isWideHeader {
                        HStack(spacing: 12) {
                            WorkspaceSegmentedTabBar(selectedTab: $selectedTab, hasRunningJobs: !snapshot.runningJobs.isEmpty)
                                .frame(maxWidth: showInlineStudioCTA ? 420 : 460)
                            Spacer(minLength: 0)
                            if showInlineStudioCTA {
                                Button {
                                    MeekerHaptics.lightTap()
                                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                                        selectedTab = .studio
                                    }
                                } label: {
                                    Label("Create in Studio", systemImage: "plus")
                                        .font(.subheadline.weight(.semibold))
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 8)
                                        .foregroundStyle(MeekerTheme.onAccent)
                                        .background(MeekerTheme.amber, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Create in Studio")
                            }
                        }
                        .padding(.horizontal, 28)
                        .padding(.bottom, 12)
                    } else {
                        WorkspaceSegmentedTabBar(selectedTab: $selectedTab, hasRunningJobs: !snapshot.runningJobs.isEmpty)
                            .padding(.horizontal, 18).padding(.bottom, 6)
                    }
                }
                .frame(maxWidth: isWideHeader ? 1180 : .infinity, alignment: .leading)
                .frame(maxWidth: .infinity)

                if isWideHeader {
                    Divider()
                }

                workspaceTabBody(snapshot: snapshot, artifacts: artifacts, availableWidth: availableWidth)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)

                if !showSplitChat {
                    projectActionsBar(canSplitChat: canSplitChat, isWide: isWideHeader)
                }
            }
        }
    }

    private func projectActionsBar(canSplitChat: Bool, isWide: Bool) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 0) {
                Button {
                    if canSplitChat {
                        startWithVoice = false
                        focusSidePaneOnOpen = true
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                            showChatInspector = true
                        }
                        chatFocusTrigger += 1
                    } else {
                        startWithVoice = false
                        showingChat = true
                    }
                } label: {
                    Text("Ask this project").foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                        .padding(.leading, 16)
                }
                Button {
                    if canSplitChat {
                        startWithVoice = true
                        focusSidePaneOnOpen = false
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                            showChatInspector = true
                        }
                        chatVoiceTrigger += 1
                    } else {
                        startWithVoice = true
                        showingChat = true
                    }
                } label: {
                    Image(systemName: "mic").frame(width: 44, height: 48)
                }
                .accessibilityLabel("Dictate a project question")
            }
            .background(Color.primary.opacity(0.055), in: Capsule())

            if selectedTab != .studio {
                Button {
                    MeekerHaptics.lightTap()
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                        selectedTab = .studio
                    }
                } label: {
                    Image(systemName: "plus").font(.title3.bold()).frame(width: 48, height: 48)
                }
                .foregroundStyle(MeekerTheme.onAccent)
                .background(MeekerTheme.amber, in: Capsule())
                .accessibilityLabel("Create in Studio")
            }
        }
        .frame(maxWidth: isWide ? 720 : .infinity)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, isWide ? 28 : 18)
        .padding(.vertical, 10)
        .background(.bar)
    }

    @ViewBuilder
    private func workspaceTabBody(
        snapshot: WorkspaceProjectSnapshot,
        artifacts: [UnifiedArtifactDescriptor],
        availableWidth: CGFloat
    ) -> some View {
        switch selectedTab {
        case .brief:
            WorkspaceBriefTabView(
                itemId: liveItem.id,
                snapshot: snapshot,
                firstWhitePaperArtifact: artifacts.first(where: { $0.kind == .whitePaper }),
                isStartingEnrich: isStartingEnrich,
                errorBanner: workspaceError,
                availableWidth: availableWidth,
                onOpenSources: { selectedTab = .sources },
                onTapEnrichWebResearch: { confirmWeb = true },
                onTapOpenWhitePaper: { wpArtifact in
                    openArtifact(wpArtifact)
                }
            )
        case .artifacts:
            WorkspaceArtifactsTabView(
                item: liveItem,
                snapshot: snapshot,
                artifacts: artifacts,
                selectedFilter: $selectedStudioFilter,
                loadingArtifactId: loadingArtifactId,
                errorBanner: workspaceError,
                availableWidth: availableWidth,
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
                onOpenStudio: {
                    MeekerHaptics.lightTap()
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                        selectedTab = .studio
                    }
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
        case .studio:
            WorkspaceStudioTabView(
                snapshot: snapshot,
                artifacts: artifacts,
                availableWidth: availableWidth,
                onCreateArtifact: { kind in
                    presentArtifactCreator(initialKind: kind)
                },
                onOpenArtifacts: {
                    MeekerHaptics.lightTap()
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
                        selectedStudioFilter = nil
                        selectedTab = .artifacts
                    }
                }
            )
        case .sources:
            WorkspaceSourcesTabView(
                snapshot: snapshot,
                isStartingEnrich: isStartingEnrich,
                availableWidth: availableWidth,
                onTapImportSource: {
                    MeekerHaptics.lightTap()
                    showImportSourceSheet = true
                },
                onDeleteUserSource: { sourceId in
                    deleteUserSource(sourceId: sourceId, reportId: snapshot.reportId)
                },
                onTapEnrichWebResearch: { confirmWeb = true }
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
        case .chooseFormat:
            selectedTab = .studio
        case .createArtifact(let kind):
            selectedTab = .studio
            if appModel != nil {
                presentArtifactCreator(initialKind: kind)
            } else {
                pendingCreateKind = kind
            }
        case .openArtifact(let artifact):
            selectedTab = .artifacts
            let isReady = (appModel?.whitePaperReports.index(forKey: artifact.reportId) != nil)
                || (artifact.externalURL != nil)
            if isReady {
                openArtifact(artifact)
            } else {
                pendingOpenArtifact = artifact
            }
        case .defaultTab:
            if hasArtifacts && originKind == .userSources && hasEmptyAbstract {
                selectedTab = .artifacts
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
            await onRerunResearch(.deep)
        }
    }

    // MARK: - Actions & Launchers

    @inline(never)
    private func presentArtifactCreator(initialKind: PeerArtifactKind, instructions: String = "") {
        guard let appModel else { return }
        MeekerHaptics.lightTap()
        let preferredId = initialKind == .googleSheet ? WorkspaceReportResolver.sheetReportId(for: liveItem, in: appModel) : nil
        let report = WorkspaceReportResolver.resolveOrSynthesizeReport(for: liveItem, preferredReportId: preferredId, in: appModel)
        creatorPresentation = ArtifactCreatorPresentation(report: report, initialKind: initialKind, instructions: instructions)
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

        case .tutorial:
            guard let appModel else { return }
            if let presentation = WorkspaceReportResolver.resolveTutorialPresentation(for: artifact, in: appModel) {
                tutorialPresentation = presentation
            } else {
                Task {
                    await appModel.loadWhitePaperReport(for: liveItem)
                    if let loaded = WorkspaceReportResolver.resolveTutorialPresentation(for: artifact, in: appModel) {
                        tutorialPresentation = loaded
                    } else {
                        MeekerHaptics.warning()
                        workspaceError = "Tutorial Guide is still syncing — try again in a moment."
                    }
                }
            }

        case .studyDeck:
            guard let appModel else { return }
            studyDeckPresentation = WorkspaceReportResolver.resolveStudyDeckPresentation(
                for: artifact,
                in: appModel
            )

        case .interactiveExplainer:
            guard let appModel else { return }
            if let presentation = WorkspaceReportResolver.resolveExplainerPresentation(for: artifact, in: appModel) {
                explainerPresentation = presentation
            } else {
                Task {
                    await appModel.loadWhitePaperReport(for: liveItem)
                    if let loaded = WorkspaceReportResolver.resolveExplainerPresentation(for: artifact, in: appModel) {
                        explainerPresentation = loaded
                    } else {
                        MeekerHaptics.warning()
                        workspaceError = "Interactive Explainer is still syncing — try again in a moment."
                    }
                }
            }

        case .knowledgeMap:
            guard let appModel else { return }
            if let presentation = WorkspaceReportResolver.resolveKnowledgeMapPresentation(for: artifact, in: appModel) {
                knowledgeMapPresentation = presentation
            } else {
                Task {
                    await appModel.loadWhitePaperReport(for: liveItem)
                    if let loaded = WorkspaceReportResolver.resolveKnowledgeMapPresentation(for: artifact, in: appModel) {
                        knowledgeMapPresentation = loaded
                    } else {
                        MeekerHaptics.warning()
                        workspaceError = "Knowledge Map is still syncing — try again in a moment."
                    }
                }
            }

        case .practiceExam:
            guard let appModel else { return }
            if let presentation = WorkspaceReportResolver.resolvePracticeExamPresentation(for: artifact, in: appModel) {
                practiceExamPresentation = presentation
            } else {
                Task {
                    await appModel.loadWhitePaperReport(for: liveItem)
                    if let loaded = WorkspaceReportResolver.resolvePracticeExamPresentation(for: artifact, in: appModel) {
                        practiceExamPresentation = loaded
                    } else {
                        MeekerHaptics.warning()
                        workspaceError = "Practice Exam is still syncing — try again in a moment."
                    }
                }
            }

        case .decisionMatrix:
            guard let appModel else { return }
            if let presentation = WorkspaceReportResolver.resolveDecisionMatrixPresentation(for: artifact, in: appModel) {
                decisionMatrixPresentation = presentation
            } else {
                Task {
                    await appModel.loadWhitePaperReport(for: liveItem)
                    if let loaded = WorkspaceReportResolver.resolveDecisionMatrixPresentation(for: artifact, in: appModel) {
                        decisionMatrixPresentation = loaded
                    } else {
                        MeekerHaptics.warning()
                        workspaceError = "Decision Matrix is still syncing — try again in a moment."
                    }
                }
            }

        case .audio:
            openAudioPlayer(preferredReportId: artifact.reportId, variantId: artifact.variantId)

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

        case .slides:
            guard let appModel else { return }
            if let native = WorkspaceReportResolver.resolveNativeSlidesPresentation(for: artifact, in: appModel) {
                nativeSlidesPresentation = native
            } else if let url = ExternalWebURL.validated(artifact.externalURL) {
                openURL(url)
            } else {
                Task {
                    await appModel.loadWhitePaperReport(for: liveItem)
                    if let loaded = WorkspaceReportResolver.resolveNativeSlidesPresentation(for: artifact, in: appModel) {
                        nativeSlidesPresentation = loaded
                    } else if let url = ExternalWebURL.validated(artifact.externalURL) {
                        openURL(url)
                    } else {
                        MeekerHaptics.warning()
                        workspaceError = "Slide deck is still syncing — try again in a moment."
                    }
                }
            }

        case .googleSheet:
            guard let appModel else { return }
            if let native = WorkspaceReportResolver.resolveDataWorkbookPresentation(for: artifact, in: appModel) {
                dataWorkbookPresentation = native
            } else if let url = ExternalWebURL.validated(artifact.externalURL) {
                openURL(url)
            } else {
                Task {
                    await appModel.loadWhitePaperReport(for: liveItem)
                    if let loaded = WorkspaceReportResolver.resolveDataWorkbookPresentation(for: artifact, in: appModel) {
                        dataWorkbookPresentation = loaded
                    } else if let url = ExternalWebURL.validated(artifact.externalURL) {
                        openURL(url)
                    } else {
                        MeekerHaptics.warning()
                        workspaceError = "Data workbook is still syncing — try again in a moment."
                    }
                }
            }

        case .googleDoc:
            guard let appModel else { return }
            if let native = WorkspaceReportResolver.resolveDocumentStudioPresentation(for: artifact, in: appModel) {
                documentStudioPresentation = native
            } else if let url = ExternalWebURL.validated(artifact.externalURL) {
                openURL(url)
            } else {
                Task {
                    await appModel.loadWhitePaperReport(for: liveItem)
                    if let loaded = WorkspaceReportResolver.resolveDocumentStudioPresentation(for: artifact, in: appModel) {
                        documentStudioPresentation = loaded
                    } else if let url = ExternalWebURL.validated(artifact.externalURL) {
                        openURL(url)
                    } else {
                        MeekerHaptics.warning()
                        workspaceError = "Document is still syncing — try again in a moment."
                    }
                }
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
    private func openAudioPlayer(preferredReportId: String?, variantId: String? = nil) {
        guard let appModel else { return }
        let currentItem = liveItem
        let presentation = WorkspaceReportResolver.resolveAudioPlayerMeta(
            for: currentItem,
            preferredReportId: preferredReportId,
            variantId: variantId,
            in: appModel
        )
        let targetReportId = presentation.reportId
        let targetVariantId = presentation.variantId
        let audioId = "full-audio-\(targetReportId)-\(targetVariantId ?? "default")"

        if !AudioBriefPlayer.shared.isActive(id: audioId) {
            AudioBriefPlayer.shared.togglePlayFile(id: audioId) { @MainActor @Sendable in
                let report = WorkspaceReportResolver.resolveOrSynthesizeReport(
                    for: currentItem,
                    preferredReportId: targetReportId,
                    in: appModel
                )
                return try await appModel.downloadFullWhitePaperAudioFile(report: report, variantId: targetVariantId)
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
            await appModel.deleteArtifact(
                for: targetItem,
                reportId: artifact.reportId,
                kind: artifact.kind,
                variantId: artifact.variantId
            )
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
           report.shareExpiresAt.flatMap(DateFormatting.parseISO).map({ $0 > Date() }) ?? true,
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
    private enum ReaderFollowUp: Equatable, Sendable {
        case createWhitePaper
        case shareWebReader
    }

    let onPresentCreator: (PeerArtifactKind) -> Void
    let onPerformVideoRefinement: (VideoRefinePresentation, VideoRefinementRequest) async throws -> Void
    let onConfirmDelete: (UnifiedArtifactDescriptor) -> Void
    let onOpenArtifacts: () -> Void
    @State private var pendingReaderFollowUp = PendingModalTransition<ReaderFollowUp>()
    @State private var pendingAudioShareURL = PendingModalTransition<URL>()
    @State private var pendingAudioLiveContext = PendingModalTransition<LiveAudioContext>()
    @State private var liveAudioContextPresentation: LiveAudioContext?
    @State private var pendingShareReaderURL = PendingModalTransition<URL>()

    func body(content: Content) -> some View {
        content
            .sheet(item: $creatorPresentation) { presentation in
                ArtifactCreatorSheet(
                    report: presentation.report,
                    initialKind: presentation.initialKind,
                    instructions: presentation.instructions,
                    onSubmitted: onOpenArtifacts,
                    onDismiss: { creatorPresentation = nil }
                )
                .environment(appModel)
                .macSpaciousSheetSizing()
            }
            .fullScreenCover(item: $readerPresentation, onDismiss: {
                switch pendingReaderFollowUp.consume() {
                case .createWhitePaper:
                    onPresentCreator(.whitePaper)
                case .shareWebReader:
                    showShareWebReaderSheet = true
                case nil:
                    break
                }
            }) { presentation in
                WhitePaperReaderSheet(
                    report: presentation.report,
                    initialVariantId: presentation.initialVariantId,
                    onCreateNewStyle: {
                        pendingReaderFollowUp.schedule(.createWhitePaper)
                        readerPresentation = nil
                    },
                    onShareWebReader: {
                        pendingReaderFollowUp.schedule(.shareWebReader)
                        readerPresentation = nil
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
                .macSpaciousSheetSizing()
            }
            .sheet(item: $audioPlayerPresentation, onDismiss: {
                if let url = pendingAudioShareURL.consume() {
                    shareFileURL = url
                } else if let liveCtx = pendingAudioLiveContext.consume() {
                    liveAudioContextPresentation = liveCtx
                }
            }) { payload in
                let currentItem = liveItem
                let modelRef = appModel
                let targetReportId = payload.reportId
                let targetVariantId = payload.variantId
                WorkspaceAudioPlayerSheet(
                    reportId: targetReportId,
                    variantId: targetVariantId,
                    title: payload.title,
                    subtitle: payload.subtitle,
                    format: payload.format,
                    hostVoices: payload.hostVoices,
                    initialChapters: payload.initialChapters,
                    loadAudioFile: { @MainActor @Sendable in
                        guard let modelRef else { throw ResearchPDFExporter.ExportError.renderFailed }
                        let report = WorkspaceReportResolver.resolveOrSynthesizeReport(
                            for: currentItem,
                            preferredReportId: targetReportId,
                            in: modelRef
                        )
                        return try await modelRef.downloadFullWhitePaperAudioFile(report: report, variantId: targetVariantId)
                    },
                    loadTranscript: { @MainActor @Sendable in
                        guard let modelRef else { return nil }
                        return try? await modelRef.fetchFullWhitePaperAudioTranscript(
                            reportId: targetReportId,
                            variantId: targetVariantId
                        )
                    },
                    onShareFile: { url in
                        pendingAudioShareURL.schedule(url)
                        audioPlayerPresentation = nil
                    },
                    onAskHostsLive: { ctx in
                        pendingAudioLiveContext.schedule(ctx)
                        audioPlayerPresentation = nil
                    }
                )
                .presentationDetents([.medium, .large])
                .macSpaciousSheetSizing()
            }
            .fullScreenCover(item: $liveAudioContextPresentation) { liveCtx in
                if let appModel {
                    LiveCompanionSheet(model: appModel, audioContext: liveCtx)
                }
            }
            .sheet(isPresented: $showImportSourceSheet) {
                if let appModel {
                    let resolvedId = WorkspaceReportResolver.resolveWorkspaceReportId(for: liveItem, in: appModel)
                    if let resolvedId {
                        ImportSourceSheet(model: appModel, targetItem: liveItem, targetReportId: resolvedId)
                            .macSpaciousSheetSizing()
                    } else {
                        ContentUnavailableView {
                            Label("No saved report yet", systemImage: "doc")
                        } description: {
                            Text("Attach sources after this project has a saved report. You can create a white paper from the current brief.")
                        } actions: {
                            Button("Back to project") { showImportSourceSheet = false }
                        }
                    }
                }
            }
            .sheet(isPresented: $showShareWebReaderSheet, onDismiss: {
                if let url = pendingShareReaderURL.consume() {
                    shareFileURL = url
                }
            }) {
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
                        onCreateLink: { (allowStudentSync: Bool?) async throws -> ReportShareLinkInfo in
                            let target = WorkspaceReportResolver.resolveOrSynthesizeReport(
                                for: currentItem,
                                preferredReportId: resolvedId,
                                in: appModel
                            )
                            return try await appModel.createShareLink(
                                for: target,
                                ttlDays: 14,
                                includeVideo: true,
                                includeParallaxStory: true,
                                allowStudentSync: allowStudentSync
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
                        onOpenArtifacts: {
                            showShareWebReaderSheet = false
                            onOpenArtifacts()
                        },
                        onPresentSystemShare: { url in
                            pendingShareReaderURL.schedule(url)
                            showShareWebReaderSheet = false
                        }
                    )
                    .environment(appModel)
                    .presentationDetents([.medium, .large])
                    .macSpaciousSheetSizing()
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
                "Delete \(pendingDeleteArtifact?.kind.displayName ?? "artifact")?",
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
                Text("This permanently removes this artifact from your project. Other artifacts in this project will stay.")
            }
    }
}

private struct WorkspaceMediaCoversModifier: ViewModifier {
    let appModel: MeekerAppModel?
    let liveItem: ActionItem
    @Binding var videoPlayerPresentation: VideoPlayerPresentation?
    @Binding var videoPlayerArtifact: UnifiedArtifactDescriptor?
    @Binding var parallaxPresentation: ParallaxPlayerPresentation?
    @Binding var tutorialPresentation: TutorialPlayerPresentation?
    @Binding var studyDeckPresentation: StudyDeckPresentation?
    @Binding var explainerPresentation: InteractiveExplainerPresentation?
    @Binding var knowledgeMapPresentation: KnowledgeMapPresentation?
    @Binding var practiceExamPresentation: PracticeExamPresentation?
    @Binding var decisionMatrixPresentation: DecisionMatrixPresentation?
    @Binding var nativeSlidesPresentation: NativeSlidesPresentation?
    @Binding var dataWorkbookPresentation: DataWorkbookPresentation?
    @Binding var documentStudioPresentation: DocumentStudioPresentation?
    @Binding var parallaxPlayerShareURL: URL?
    @Binding var infographicLightboxPresentation: InfographicLightboxPresentation?
    private enum InfographicFollowUp: Equatable, Sendable {
        case renderAnotherStyle
    }

    let onPresentCreator: (PeerArtifactKind) -> Void
    let onPresentVideoRefine: (UnifiedArtifactDescriptor) -> Void
    let onShareParallaxStory: (String) -> Void
    @State private var confirmStoryShare = false
    @State private var pendingVideoRefineArtifact = PendingModalTransition<UnifiedArtifactDescriptor>()
    @State private var pendingInfographicFollowUp = PendingModalTransition<InfographicFollowUp>()

    func body(content: Content) -> some View {
        content
            .fullScreenCover(item: $videoPlayerPresentation, onDismiss: {
                videoPlayerArtifact = nil
                if let artifact = pendingVideoRefineArtifact.consume() {
                    onPresentVideoRefine(artifact)
                }
            }) { presentation in
                WorkspaceVideoPlayerCover(
                    presentation: presentation,
                    onRefine: videoPlayerArtifact.map { artifact in
                        {
                            pendingVideoRefineArtifact.schedule(artifact)
                            videoPlayerPresentation = nil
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
                            confirmStoryShare = true
                        }
                    )
                    .alert("Share the project link?", isPresented: $confirmStoryShare) {
                        Button("Cancel", role: .cancel) {}
                        Button("Share project") { onShareParallaxStory(presentation.reportId) }
                    } message: {
                        Text("Anyone with the link can read the project and play shared media, including the interactive story. New links expire after 14 days.")
                    }
                    .sheet(item: Binding(
                        get: { parallaxPlayerShareURL.map { IdentifiableURL(url: $0) } },
                        set: { if $0 == nil { parallaxPlayerShareURL = nil } }
                    )) { wrapped in
                        PDFActivityShareSheet(url: wrapped.url)
                            .presentationDetents([.medium, .large])
                    }
                }
            }
            .fullScreenCover(item: $tutorialPresentation) { presentation in
                if let appModel {
                    TutorialReaderSheet(
                        reportId: presentation.reportId,
                        variant: presentation.variant,
                        onShareLink: {
                            onShareParallaxStory(presentation.reportId)
                        }
                    )
                    .environment(appModel)
                }
            }
            .sheet(item: $studyDeckPresentation) { presentation in
                if let appModel {
                    StudyDeckPlayerSheet(
                        reportId: presentation.reportId,
                        variantId: presentation.variantId,
                        initialTitle: presentation.title
                    )
                    .environment(appModel)
                    .macSpaciousSheetSizing()
                }
            }
            .fullScreenCover(item: $explainerPresentation) { presentation in
                if let appModel {
                    InteractiveExplainerReaderSheet(
                        reportId: presentation.reportId,
                        variant: presentation.variant,
                        onShare: {
                            onShareParallaxStory(presentation.reportId)
                        }
                    )
                    .environment(appModel)
                }
            }
            .fullScreenCover(item: $knowledgeMapPresentation) { presentation in
                if let appModel {
                    KnowledgeMapReaderSheet(
                        reportId: presentation.reportId,
                        variant: presentation.variant,
                        onShareLink: {
                            onShareParallaxStory(presentation.reportId)
                        }
                    )
                    .environment(appModel)
                }
            }
            .fullScreenCover(item: $practiceExamPresentation) { presentation in
                if let appModel {
                    PracticeExamRunnerSheet(
                        reportId: presentation.reportId,
                        variant: presentation.variant,
                        onShareLink: {
                            onShareParallaxStory(presentation.reportId)
                        }
                    )
                    .environment(appModel)
                }
            }
            .fullScreenCover(item: $decisionMatrixPresentation) { presentation in
                if let appModel {
                    DecisionMatrixWorkbenchSheet(
                        reportId: presentation.reportId,
                        variant: presentation.variant,
                        onShareLink: {
                            onShareParallaxStory(presentation.reportId)
                        }
                    )
                    .environment(appModel)
                }
            }
            .fullScreenCover(item: $nativeSlidesPresentation) { presentation in
                if let appModel {
                    NativeSlidesPlayerSheet(
                        reportId: presentation.reportId,
                        variant: presentation.variant,
                        onShareLink: {
                            onShareParallaxStory(presentation.reportId)
                        }
                    )
                    .environment(appModel)
                }
            }
            .fullScreenCover(item: $dataWorkbookPresentation) { presentation in
                if let appModel {
                    DataWorkbookViewerSheet(
                        reportId: presentation.reportId,
                        variant: presentation.variant,
                        onShareLink: {
                            onShareParallaxStory(presentation.reportId)
                        }
                    )
                    .environment(appModel)
                }
            }
            .fullScreenCover(item: $documentStudioPresentation) { presentation in
                if let appModel {
                    DocumentStudioReaderSheet(
                        reportId: presentation.reportId,
                        variant: presentation.variant,
                        onShareLink: {
                            onShareParallaxStory(presentation.reportId)
                        }
                    )
                    .environment(appModel)
                }
            }
            .fullScreenCover(item: $infographicLightboxPresentation, onDismiss: {
                if pendingInfographicFollowUp.consume() == .renderAnotherStyle {
                    onPresentCreator(.infographic)
                }
            }) { payload in
                let resolved = LiveInfographicLightboxResolver.resolve(
                    liveReport: appModel?.whitePaperReports[payload.reportId],
                    fallbackVariants: payload.variants,
                    fallbackDriveUrl: payload.fallbackDriveUrl
                )
                MultiVariantInfographicLightbox(
                    reportId: payload.reportId,
                    variants: resolved.variants,
                    initialVariantId: payload.initialVariantId,
                    fallbackDriveUrl: resolved.fallbackDriveUrl,
                    accent: PeerArtifactPalette.infographicAccent,
                    onRenderAnotherStyle: {
                        pendingInfographicFollowUp.schedule(.renderAnotherStyle)
                        infographicLightboxPresentation = nil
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

// MARK: - Project navigation

extension PeerArtifactKind {
    var projectLabel: String {
        switch self {
        case .whitePaper: "White paper"
        case .tutorial: "Tutorial"
        case .studyDeck: "Study Deck"
        case .interactiveExplainer: "Interactive explainer"
        case .knowledgeMap: "Knowledge map"
        case .practiceExam: "Practice exam"
        case .decisionMatrix: "Decision matrix"
        case .slides: "Slides"
        case .googleDoc: "Document"
        case .googleSheet: "Spreadsheet"
        case .infographic: "Infographic"
        case .audio: "Audio"
        case .video: "Video"
        case .parallaxStory: "Interactive story"
        }
    }

    var projectDescription: String {
        switch self {
        case .whitePaper: "Illustrated report with citations and PDF export"
        case .tutorial: "Step-by-step worked solutions, exact graphs and coaching PDF"
        case .studyDeck: "Spaced-repetition flashcards, cloze & active-recall quiz deck"
        case .interactiveExplainer: "Interactive HTML model with sliders, switches & live charts"
        case .knowledgeMap: "Interactive concept graph, prerequisites & live mastery heatmap"
        case .practiceExam: "Timed mock exam with auto-graded diagnostics & printable packet"
        case .decisionMatrix: "Weighted trade-off matrix, sensitivity flips & 1-page decision memo"
        case .slides: "Native 16:9 deck, PowerPoint export & optional Google Slides sync"
        case .googleDoc: "Executive Memo, PRD, Brief, Lab Report & .docx"
        case .googleSheet: "Native Excel (.xlsx), What-If model & Google Sheets"
        case .infographic: "High-resolution poster for sharing"
        case .audio: "Audiobook, two-host podcast or immersive podcast"
        case .video: "Narrated film with captions and chapters"
        case .parallaxStory: "Scroll through layered illustrations"
        }
    }
}

private struct WorkspaceSegmentedTabBar: View {
    @Binding var selectedTab: ProjectWorkspaceTab
    let hasRunningJobs: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var tabNamespace

    var body: some View {
        HStack(spacing: 3) {
            ForEach([ProjectWorkspaceTab.brief, .sources, .artifacts, .studio]) { tab in
                let selected = selectedTab == tab
                Button {
                    MeekerHaptics.lightTap()
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                        selectedTab = tab
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(tab.rawValue.capitalized)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1).minimumScaleFactor(0.75)
                        if tab == .artifacts && hasRunningJobs {
                            Circle()
                                .frame(width: 6, height: 6)
                                .accessibilityHidden(true)
                        }
                    }
                    .foregroundStyle(selected ? MeekerTheme.onAccent : Color.primary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background {
                        if selected {
                            if reduceMotion {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(MeekerTheme.amber)
                            } else {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(MeekerTheme.amber)
                                    .matchedGeometryEffect(id: "workspaceActiveTab", in: tabNamespace)
                            }
                        }
                    }
                    .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityAddTraits(selected ? [.isSelected] : [])
                .accessibilityValue(tab == .artifacts && hasRunningJobs ? "Running jobs" : "")
            }
        }
        .padding(3)
        .background(Color.primary.opacity(0.065), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
    }
}

private struct WorkspaceBriefTabView: View {
    let itemId: String
    let snapshot: WorkspaceProjectSnapshot
    let firstWhitePaperArtifact: UnifiedArtifactDescriptor?
    let isStartingEnrich: Bool
    let errorBanner: String?
    var availableWidth: CGFloat = 0
    let onOpenSources: () -> Void
    let onTapEnrichWebResearch: () -> Void
    let onTapOpenWhitePaper: (UnifiedArtifactDescriptor) -> Void

    private var isWide: Bool { availableWidth >= 640 }

    private var hasRightRailContent: Bool {
        !snapshot.keyMetrics.isEmpty
            || !snapshot.takeaways.isEmpty
            || firstWhitePaperArtifact != nil
            || snapshot.totalSourcesCount > 0
            || snapshot.originKind == .userSources
    }

    private var useTwoColumnSpread: Bool {
        availableWidth >= 920 && hasRightRailContent
    }

    var body: some View {
        ScrollView {
            if useTwoColumnSpread {
                let railWidth = min(350, max(280, floor((availableWidth - 84) * 0.34)))
                HStack(alignment: .top, spacing: 28) {
                    VStack(alignment: .leading, spacing: 16) {
                        WorkspaceBriefHeroCard(
                            itemId: itemId,
                            snapshot: snapshot,
                            paper: firstWhitePaperArtifact,
                            coverHeight: 250
                        )
                        statusAndErrors
                        takeawaysSection
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    VStack(alignment: .leading, spacing: 14) {
                        ProjectStudyButton(snapshot: snapshot)

                        if let reportId = snapshot.reportId {
                            WorkspaceCourseMasteryCard(reportId: reportId, projectTitle: snapshot.title)
                        }

                        if !snapshot.keyMetrics.isEmpty {
                            WorkspaceKeyMetricsGrid(metrics: snapshot.keyMetrics, adaptiveWide: false)
                        }

                        VStack(alignment: .leading, spacing: 12) {
                            if let paper = firstWhitePaperArtifact {
                                Button { onTapOpenWhitePaper(paper) } label: {
                                    HStack {
                                        Label("Read white paper", systemImage: "doc.richtext")
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.footnote.bold())
                                            .foregroundStyle(.secondary)
                                    }
                                    .font(.headline)
                                }
                                Divider()
                            }
                            Button(action: onOpenSources) {
                                HStack {
                                    Label("Sources (\(snapshot.totalSourcesCount))", systemImage: "books.vertical")
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.footnote.bold())
                                        .foregroundStyle(.secondary)
                                }
                                .font(.headline)
                            }
                            if snapshot.originKind == .userSources {
                                Divider()
                                Text("This project uses only the sources you added. You can include web research at any time.")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                Button(action: onTapEnrichWebResearch) {
                                    Label("Add web research", systemImage: "globe")
                                }
                                .buttonStyle(.bordered)
                                .disabled(snapshot.isEnrichingResearch || isStartingEnrich)
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .stroke(Color.primary.opacity(0.07), lineWidth: 1)
                        )

                        if !snapshot.updatedDateLabel.isEmpty {
                            Text(snapshot.updatedDateLabel)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 4)
                        }
                    }
                    .frame(width: railWidth, alignment: .leading)
                }
                .padding(.horizontal, 28)
                .padding(.top, 18)
                .padding(.bottom, 36)
                .frame(maxWidth: 1180)
                .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 14) {
                    WorkspaceBriefHeroCard(
                        itemId: itemId,
                        snapshot: snapshot,
                        paper: firstWhitePaperArtifact,
                        coverHeight: isWide ? 225 : 155
                    )

                    statusAndErrors

                    ProjectStudyButton(snapshot: snapshot)

                    if let reportId = snapshot.reportId {
                        WorkspaceCourseMasteryCard(reportId: reportId, projectTitle: snapshot.title)
                    }

                    takeawaysSection

                    if !snapshot.keyMetrics.isEmpty {
                        WorkspaceKeyMetricsGrid(metrics: snapshot.keyMetrics, adaptiveWide: isWide)
                    }
                    if let paper = firstWhitePaperArtifact {
                        Button { onTapOpenWhitePaper(paper) } label: {
                            Label("Read white paper", systemImage: "doc.richtext")
                        }
                        .font(.headline)
                    }
                    Divider()
                    Button(action: onOpenSources) {
                        HStack {
                            Label("Sources (\(snapshot.totalSourcesCount))", systemImage: "books.vertical")
                            Spacer()
                            Image(systemName: "chevron.right")
                        }
                        .font(.headline)
                    }
                    if snapshot.originKind == .userSources {
                        Text("This project uses only the sources you added. You can include web research at any time.")
                            .foregroundStyle(.secondary)
                        Button(action: onTapEnrichWebResearch) {
                            Label("Add web research", systemImage: "globe")
                        }
                        .buttonStyle(.bordered)
                        .disabled(snapshot.isEnrichingResearch || isStartingEnrich)
                    }
                    if !snapshot.updatedDateLabel.isEmpty {
                        Text(snapshot.updatedDateLabel).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, isWide ? 28 : 16)
                .padding(.top, isWide ? 18 : 14)
                .padding(.bottom, 32)
                .frame(maxWidth: isWide ? 780 : .infinity, alignment: .leading)
                .frame(maxWidth: isWide ? 1180 : .infinity, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
    }

    @ViewBuilder
    private var statusAndErrors: some View {
        if snapshot.isResearchRunning || snapshot.isEnrichingResearch || isStartingEnrich {
            WorkspaceResearchProgressCard(
                title: (snapshot.isEnrichingResearch || isStartingEnrich)
                    ? "Enriching with Web Research"
                    : "Running Deep Research",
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
    }

    @ViewBuilder
    private var takeawaysSection: some View {
        let hasMathTakeaways = snapshot.takeaways.contains {
            MathMLRenderer.containsRenderableMath($0.detail)
                || MathMLRenderer.containsRenderableMath($0.heading ?? "")
        }
        if hasMathTakeaways {
            let combinedTakeaways = snapshot.takeaways.map { point -> String in
                if let heading = point.heading?.trimmingCharacters(in: .whitespacesAndNewlines), !heading.isEmpty {
                    return "### \(heading)\n\(point.detail)"
                }
                return point.detail
            }.joined(separator: "\n\n")
            Divider()
            MarkdownOutlineView(markdown: combinedTakeaways)
                .accessibilityIdentifier("project.brief.mathTakeaways")
        } else {
            ForEach(snapshot.takeaways) { point in
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    if let heading = point.heading, !heading.isEmpty {
                        Text(heading).font(.headline)
                    }
                    Text(point.detail).lineSpacing(4).textSelection(.enabled)
                }
            }
        }
    }
}

private struct ProjectStudyButton: View {
    let snapshot: WorkspaceProjectSnapshot
    @State private var session: ProjectStudySession?

    var body: some View {
        let cards = ProjectStudyCard.deck(
            title: snapshot.title, summary: snapshot.abstract,
            findings: snapshot.takeaways.map { ($0.heading, $0.detail) }, metrics: snapshot.keyMetrics
        )
        if !cards.isEmpty {
            Button {
                session = ProjectStudySession(cards: cards)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "rectangle.stack.fill")
                        .font(.title3)
                        .foregroundStyle(MeekerTheme.amber)
                    Text("Study cards").font(.headline)
                    Spacer(minLength: 0)
                    Text("\(cards.count)").font(.subheadline.monospacedDigit())
                    Image(systemName: "chevron.right").font(.footnote.bold())
                }
                .foregroundStyle(.primary)
                .padding(15)
                .background(MeekerTheme.amber.opacity(0.09), in: RoundedRectangle(cornerRadius: 18))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Study cards")
            .accessibilityValue(cards.count == 1 ? "1 card" : "\(cards.count) cards")
            .accessibilityIdentifier("study.open")
            .sheet(item: $session) { round in
                ProjectStudySheet(session: round)
                    .macSpaciousSheetSizing()
            }
        }
    }
}

private struct ProjectStudySheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AccessibilityFocusState private var focus: Focus?
    @State var session: ProjectStudySession
    @State private var export: StudyShareRequest?

    private enum Focus { case prompt, answer, result }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if let card = session.current {
                        header
                        face(card)
                        if session.revealed {
                            grading
                        } else {
                            Button {
                                MeekerHaptics.lightTap()
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) {
                                    session.reveal()
                                }
                            } label: {
                                Label("Reveal answer", systemImage: "eye")
                                    .frame(maxWidth: .infinity, minHeight: 36)
                            }
                            .buttonStyle(StudyActionStyle())
                            .keyboardShortcut(.space, modifiers: [])
                            .accessibilityIdentifier("study.reveal")
                        }
                    } else {
                        results
                    }
                }
                .frame(maxWidth: 540)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .id(session.graded)
            .background(MeekerTheme.canvas)
            .navigationTitle("Study cards")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                if let card = session.current {
                    ToolbarItem(placement: .primaryAction) {
                        Button {
                            export = StudyShareRequest(card: card, canIncludeAnswer: session.revealed)
                        } label: {
                            Label("Share card", systemImage: "square.and.arrow.up")
                        }
                        .accessibilityIdentifier("study.export")
                    }
                }
            }
            .sheet(item: $export) { request in
                StudyShareEditor(request: request)
            }
            .onChange(of: session.revealed) {
                if session.revealed { focus = .answer }
            }
            .onChange(of: session.graded, initial: true) {
                focus = session.current == nil ? .result : .prompt
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Card \(session.graded + 1) of \(session.count)")
                .font(.subheadline.weight(.semibold).monospacedDigit())
                .foregroundStyle(.secondary)
            HStack(spacing: 4) {
                ForEach(0..<session.count, id: \.self) { index in
                    Capsule()
                        .fill(index <= session.graded ? MeekerTheme.amber : MeekerTheme.field)
                        .frame(height: 6)
                }
            }
            .accessibilityHidden(true)
        }
    }

    private func face(_ card: ProjectStudyCard) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            Label(card.source.rawValue, systemImage: card.source == .metric ? "chart.bar" : "rectangle.stack")
                .font(.headline)
                .foregroundStyle(MeekerTheme.amber)
            if MathMLRenderer.containsRenderableMath(card.prompt) {
                MathAwareText(text: card.prompt, font: .title.weight(.semibold), fontSizePt: 22)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($focus, equals: .prompt)
                    .accessibilityIdentifier("study.prompt")
            } else {
                Text(verbatim: card.prompt)
                    .font(.title.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityFocused($focus, equals: .prompt)
                    .accessibilityIdentifier("study.prompt")
            }
            if session.revealed {
                Divider()
            }
            if MathMLRenderer.containsRenderableMath(card.answer) {
                // Pre-warm the MathML WebView while the user reads the prompt so tapping
                // "Reveal answer" displays crisp MathML in 0ms with zero WebKit flash.
                MathAwareText(text: card.answer, font: .title3, fontSizePt: 18, lineSpacing: 4)
                    .opacity(session.revealed ? 1 : 0)
                    .frame(maxHeight: session.revealed ? nil : 0, alignment: .top)
                    .clipped()
                    .allowsHitTesting(session.revealed)
                    .accessibilityHidden(!session.revealed)
                    .accessibilityFocused($focus, equals: .answer)
                    .accessibilityIdentifier(session.revealed ? "study.answer" : "study.answer.prewarm")
            } else if session.revealed {
                Text(verbatim: card.answer)
                    .font(.title3)
                    .lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .accessibilityFocused($focus, equals: .answer)
                    .accessibilityIdentifier("study.answer")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, minHeight: 240, alignment: .leading)
        .background(MeekerTheme.amber.opacity(0.065), in: RoundedRectangle(cornerRadius: 28))
        .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(MeekerTheme.amber.opacity(0.3)) }
    }

    private var grading: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
        return layout {
            Button { grade(false) } label: {
                Label("Again", systemImage: "arrow.counterclockwise")
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(StudyActionStyle(primary: false))
            .keyboardShortcut("1", modifiers: [.command, .shift])
            .accessibilityHint("Add this card to the next round.")
            .accessibilityIdentifier("study.again")
            Button { grade(true) } label: {
                Label("Got it", systemImage: "checkmark")
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(StudyActionStyle())
            .keyboardShortcut("2", modifiers: [.command, .shift])
            .accessibilityIdentifier("study.gotIt")
        }
    }

    private func grade(_ remembered: Bool) {
        session.grade(remembered: remembered)
        if session.current == nil {
            MeekerHaptics.actionApproved()
        } else {
            MeekerHaptics.lightTap()
        }
    }

    private var results: some View {
        VStack(spacing: 18) {
            Image(systemName: session.retryCount == 0 ? "checkmark.seal.fill" : "rectangle.stack.fill")
                .font(.largeTitle)
                .foregroundStyle(MeekerTheme.amber)
                .accessibilityHidden(true)
            Text("Round complete")
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused($focus, equals: .result)
            Text("Remembered \(session.count - session.retryCount) of \(session.count)")
                .font(.headline)
                .foregroundStyle(.secondary)
            if session.retryCount > 0 {
                Button {
                    session.retryMissed()
                } label: {
                    Text(session.retryCount == 1 ? "Review 1 card" : "Review \(session.retryCount) cards")
                        .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(StudyActionStyle())
                .accessibilityIdentifier("study.retry")
            }
            Button { session.restart() } label: {
                Label("Start over", systemImage: "arrow.counterclockwise")
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(StudyActionStyle(primary: session.retryCount == 0))
            .accessibilityIdentifier("study.restart")
            Text("Closing this sheet clears your progress.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.top, 32)
    }
}

private struct StudyActionStyle: ButtonStyle {
    var primary = true

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .padding(10)
            .foregroundStyle(primary ? MeekerTheme.onAccent : Color.primary)
            .background(primary ? MeekerTheme.amber : MeekerTheme.field, in: RoundedRectangle(cornerRadius: 18))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

private struct StudyShareRequest: Identifiable {
    let id = UUID()
    let card: ProjectStudyCard
    let canIncludeAnswer: Bool
}

// Keep all project content except the finished pixels out of both transfer paths.
private struct StudyPrint: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .png) { $0.data }
            .suggestedFileName("Meeker Study Card.png")
    }

    @MainActor static func render(_ design: StudyDesign) -> Self? {
        let renderer = ImageRenderer(content: StudyPoster(design: design)
            .environment(\.dynamicTypeSize, .large)
            .environment(\.colorScheme, .light))
        renderer.isOpaque = true
        renderer.scale = 3
        // Long input can contain hundreds of line breaks. Measure before allocating a bitmap.
        var fits = false
        renderer.render { size, _ in
            fits = size.width == 360 && size.height > 0 && size.height <= 1600
        }
        guard fits, let png = renderer.uiImage?.pngData() else { return nil }
        return pixelsOnly(png)
    }

    // Use only our own generated bitmap. ImageIO adds EXIF (including orientation)
    // even to a fresh canvas. Copy whole PNG chunks, keeping their CRCs and dropping
    // metadata and any byte-offset tables that no longer describe the file.
    private static func pixelsOnly(_ png: Data) -> Self? {
        let signature: [UInt8] = [137, 80, 78, 71, 13, 10, 26, 10]
        guard png.starts(with: signature) else { return nil }
        let keep: Set<String> = ["IHDR", "PLTE", "tRNS", "sRGB", "iCCP", "gAMA", "cHRM", "cICP", "IDAT", "IEND"]
        var result = Data(signature)
        var index = png.startIndex + signature.count
        while png.endIndex - index >= 12 {
            let length = png[index..<(index + 4)].reduce(0) { $0 * 256 + Int($1) }
            guard length <= png.endIndex - index - 12 else { return nil }
            let type = String(decoding: png[(index + 4)..<(index + 8)], as: UTF8.self)
            let next = index + 12 + length
            if keep.contains(type) { result.append(contentsOf: png[index..<next]) }
            if type == "IEND" { return Self(data: result) }
            index = next
        }
        return nil
    }
}

private struct StudyDesign: Hashable {
    enum Palette: String, CaseIterable { case paper = "Paper", midnight = "Midnight" }

    let palette: Palette
    let category: String
    let prompt: String
    let answer: String?

    init(card: ProjectStudyCard, includesAnswer: Bool, palette: Palette) {
        self.palette = palette
        category = card.source.rawValue
        prompt = MathMLRenderer.prettyPlainText(for: card.prompt)
        answer = includesAnswer ? MathMLRenderer.prettyPlainText(for: card.answer) : nil
    }

    var imageDescription: String {
        [category, prompt, answer].compactMap { $0 }.joined(separator: "\n")
    }
}

private struct StudyPoster: View {
    let design: StudyDesign
    private var dark: Bool { design.palette == .midnight }
    private var paper: Color {
        dark ? Color(red: 0.055, green: 0.10, blue: 0.19) : Color(red: 1, green: 0.965, blue: 0.88)
    }
    private var ink: Color {
        dark ? Color(red: 1, green: 0.965, blue: 0.89) : Color(red: 0.15, green: 0.12, blue: 0.09)
    }
    private var accent: Color {
        dark ? Color(red: 0.52, green: 0.9, blue: 0.84) : Color(red: 0.64, green: 0.22, blue: 0.07)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    Circle().fill(accent).frame(width: 11, height: 11)
                    Text("MEEKER").tracking(2)
                    Spacer()
                    Text(verbatim: design.category.uppercased()).tracking(1.5)
                }
                .font(.system(size: 12, weight: .bold, design: .monospaced))
                .foregroundStyle(accent)
                Rectangle().fill(accent).frame(height: 1).padding(.top, 16)

                Spacer(minLength: 30)
                Text(verbatim: design.prompt)
                    .font(.system(size: 33, weight: .semibold, design: .serif))
                    .fixedSize(horizontal: false, vertical: true)
                if let answer = design.answer {
                    Text("ANSWER")
                        .font(.system(size: 12, weight: .bold, design: .monospaced))
                        .tracking(2)
                        .foregroundStyle(accent)
                        .padding(.top, 24)
                    Text(verbatim: answer)
                        .font(.system(size: 19, weight: .medium))
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 8)
                }
                Spacer(minLength: 20)
            }
            .padding(.horizontal, 28)
            .padding(.top, 30)
            landscape
        }
        .foregroundStyle(ink)
        .frame(width: 360)
        .frame(minHeight: 450)
        .background(paper)
    }

    private var landscape: some View {
        Canvas { context, size in
            let sun = Path(ellipseIn: CGRect(x: size.width - 116, y: 4, width: 72, height: 72))
            context.fill(sun, with: .color(dark ? Color(red: 1, green: 0.75, blue: 0.44) : .orange))
            for index in 0..<23 {
                let depth = CGFloat(index)
                let y = 49 + depth * 4.5
                var wave = Path()
                wave.move(to: CGPoint(x: -1, y: y))
                wave.addCurve(
                    to: CGPoint(x: size.width + 1, y: y + 4),
                    control1: CGPoint(x: size.width * 0.36, y: y + 104 - depth * 4),
                    control2: CGPoint(x: size.width * 0.68, y: y - 63 + depth * 5)
                )
                if index == 0 {
                    var fill = wave
                    fill.addLine(to: CGPoint(x: size.width + 1, y: size.height))
                    fill.addLine(to: CGPoint(x: -1, y: size.height))
                    fill.closeSubpath()
                    context.fill(fill, with: .color(paper))
                }
                context.stroke(wave, with: .color(accent.opacity(0.86)), lineWidth: 1.15)
            }
        }
        .frame(height: 132)
    }
}

private struct StudyShareEditor: View {
    let request: StudyShareRequest
    @Environment(\.dismiss) private var dismiss
    @State private var palette = StudyDesign.Palette.paper
    @State private var includesAnswer = false
    @State private var output: Output?
    @State private var failed: StudyDesign?

    private struct Output {
        let design: StudyDesign
        let file: StudyPrint
        let image: UIImage

        @MainActor init?(_ design: StudyDesign) {
            guard let file = StudyPrint.render(design), let image = UIImage(data: file.data) else { return nil }
            self.design = design
            self.file = file
            self.image = image
        }
    }

    private var design: StudyDesign {
        StudyDesign(card: request.card, includesAnswer: request.canIncludeAnswer && includesAnswer, palette: palette)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 18) {
                    Picker("Design", selection: $palette) {
                        ForEach(StudyDesign.Palette.allCases, id: \.self) { style in
                            Text(style.rawValue).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                    if request.canIncludeAnswer {
                        Toggle("Include answer", isOn: $includesAnswer)
                            .accessibilityIdentifier("study.includeAnswer")
                    }
                    if let output, output.design == design {
                        preview(output)
                            .id(output.design)
                    } else if failed == design {
                        ContentUnavailableView("Can’t create this image", systemImage: "photo",
                                               description: Text("The card may be too tall. Try a shorter card."))
                    } else {
                        ProgressView("Preparing image…")
                    }
                }
                .frame(maxWidth: 420)
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            .background(MeekerTheme.canvas)
            .navigationTitle("Share card")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .onChange(of: design, initial: true) { _, next in
                output = Output(next)
                failed = output == nil ? next : nil
            }
        }
    }

    private func preview(_ output: Output) -> some View {
        let image = Image(uiImage: output.image)
        return VStack(spacing: 16) {
            image.resizable()
                .scaledToFit()
                .frame(maxWidth: 328)
                .overlay { Rectangle().strokeBorder(Color.primary.opacity(0.16)) }
                .accessibilityLabel(Text(verbatim: output.design.imageDescription))
                .accessibilityIdentifier("study.preview")
                .draggable(output.file)
            Text("Check the text before sharing. You can also drag this image to another app.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            ShareLink(item: output.file, preview: SharePreview("Meeker Study Card", image: image)) {
                Label("Share PNG", systemImage: "square.and.arrow.up")
                    .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(StudyActionStyle())
            .accessibilityIdentifier("study.sharePNG")
        }
    }
}

private struct WorkspaceBriefHeroCard: View {
    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?

    let itemId: String
    let snapshot: WorkspaceProjectSnapshot

    let paper: UnifiedArtifactDescriptor?
    var coverHeight: CGFloat = 155
    @State private var image: UIImage?

    private var listenId: String { "research-\(itemId)" }

    var body: some View {
        let audioPlayer = AudioBriefPlayer.shared
        let isSpeaking = audioPlayer.isActive(id: listenId)
        let _ = audioPlayer.cacheGeneration
        let activeVoice = appModel?.preferences.voiceName ?? SharedStore.shared.load().preferences.voiceName

        VStack(alignment: .leading, spacing: 11) {
            if let image {
                Color.clear.frame(height: coverHeight)
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .allowsHitTesting(false)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: coverHeight >= 200 ? 18 : 16, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: coverHeight >= 200 ? 18 : 16, style: .continuous))
                    .accessibilityHidden(true)
            }
            HStack {
                Text(snapshot.abstract.isEmpty && snapshot.takeaways.isEmpty ? "Project brief" : "Key findings")
                    .font(.title2.bold())
                Spacer()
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
                                    .tint(MeekerTheme.amber)
                            } else {
                                Image(systemName: isSpeaking ? "stop.fill" : "speaker.wave.2.fill")
                                    .font(.caption2.weight(.bold))
                            }
                            Text(isSpeaking ? "Stop" : "Listen").font(.subheadline.weight(.semibold))
                        }
                        .frame(minHeight: 40)
                    }
                }
            }
            if !snapshot.abstract.isEmpty {
                MathAwareText(text: snapshot.abstract, font: .body, fontSizePt: 16, lineSpacing: 4)
            } else if snapshot.takeaways.isEmpty && !snapshot.isResearchRunning {
                Text(snapshot.originKind == .userSources
                     ? "Your sources are ready. Ask a question or choose a format to create something from them."
                     : "Ask about the project, add sources or choose a format in Studio.")
                    .foregroundStyle(.secondary)
            }
            if let subtitle = snapshot.subtitle, subtitle != snapshot.abstract {
                MathAwareText(text: subtitle, font: .subheadline, fontSizePt: 14)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: paper?.thumbnailAssetId) {
            guard let appModel, let paper, let asset = paper.thumbnailAssetId else { return }
            image = await WorkspaceReportResolver.loadThumbnail(kind: .whitePaper, reportId: paper.reportId, assetId: asset, in: appModel)
        }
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

private struct WorkspaceKeyMetricsGrid: View {
    let metrics: [WhitePaperMetric]
    var adaptiveWide: Bool = false

    private var columns: [GridItem] {
        if adaptiveWide {
            return [GridItem(.adaptive(minimum: 165, maximum: 260), spacing: 12)]
        }
        return [
            GridItem(.flexible(), spacing: 10),
            GridItem(.flexible(), spacing: 10),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("KEY METRICS", systemImage: "chart.bar.xaxis")
                .font(.caption2.weight(.bold))
                .tracking(0.8)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 2)

            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(metrics.prefix(6)) { metric in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(MathMLRenderer.prettyPlainText(for: metric.value))
                            .font(.title3.weight(.bold))
                            .foregroundStyle(MeekerTheme.amber)
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)

                        Text(MathMLRenderer.prettyPlainText(for: metric.label))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)

                        if let note = metric.note, !note.isEmpty {
                            Text(MathMLRenderer.prettyPlainText(for: note))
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

// MARK: - Artifacts

private struct WorkspaceArtifactsTabView: View {
    @Environment(MeekerAppModel.self) private var model: MeekerAppModel?
    let item: ActionItem
    let snapshot: WorkspaceProjectSnapshot
    let artifacts: [UnifiedArtifactDescriptor]
    @Binding var selectedFilter: PeerArtifactKind?
    let loadingArtifactId: String?
    let errorBanner: String?
    var availableWidth: CGFloat = 0
    let loadThumbnail: (UnifiedArtifactDescriptor) async -> UIImage?
    let onOpenArtifact: (UnifiedArtifactDescriptor) -> Void
    let onCreateArtifact: (PeerArtifactKind) -> Void
    let onOpenStudio: () -> Void
    let onRefineVideo: (UnifiedArtifactDescriptor) -> Void
    let onDeleteArtifact: (UnifiedArtifactDescriptor) -> Void
    let onOpenAudioPlayer: () -> Void

    @AppStorage("meeker.artifactsViewMode") private var viewModeRaw: String = ArtifactViewLayoutMode.grid.rawValue
    @AppStorage("meeker.artifactsSortOrder") private var sortOrderRaw: String = ArtifactDateSortOrder.newestFirst.rawValue

    private var viewMode: ArtifactViewLayoutMode {
        ArtifactViewLayoutMode(rawValue: viewModeRaw) ?? .grid
    }

    private var sortOrder: ArtifactDateSortOrder {
        ArtifactDateSortOrder(rawValue: sortOrderRaw) ?? .newestFirst
    }

    private var isWide: Bool { availableWidth >= 680 }

    private var gridColumns: [GridItem] {
        if isWide {
            return [GridItem(.adaptive(minimum: 215, maximum: 290), spacing: 14)]
        }
        return [
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12),
        ]
    }

    private var presentKinds: [PeerArtifactKind] {
        let present = Set(artifacts.map(\.kind))
        return PeerArtifactPalette.orderedKinds.filter { present.contains($0) }
    }

    @inline(never)
    private var failedKinds: [PeerArtifactKind] {
        var failed: [PeerArtifactKind] = []
        if item.whitePaperStatus == .failed || model?.whitePaperReport(for: item)?.whitePaperVariantStatus == "failed" {
            failed.append(.whitePaper)
        }
        if item.googleSlidesStatus == .failed { failed.append(.slides) }
        if item.googleSheetStatus == .failed { failed.append(.googleSheet) }
        if item.videoStatus == .failed { failed.append(.video) }
        if item.infographicStatus == .failed { failed.append(.infographic) }
        if item.parallaxStoryStatus == "failed" { failed.append(.parallaxStory) }
        if item.tutorialStatus == "failed" { failed.append(.tutorial) }
        if item.studyDeckStatus == "failed" { failed.append(.studyDeck) }
        if item.explainerStatus == "failed" { failed.append(.interactiveExplainer) }
        if item.knowledgeMapStatus == "failed" { failed.append(.knowledgeMap) }
        if item.practiceExamStatus == "failed" { failed.append(.practiceExam) }
        if item.decisionMatrixStatus == "failed" { failed.append(.decisionMatrix) }
        if item.fullAudioStatus == .failed { failed.append(.audio) }
        return failed.filter { kind in !snapshot.runningJobs.contains { $0.kind == kind } }
    }

    private var filteredArtifacts: [UnifiedArtifactDescriptor] {
        let base = selectedFilter.map { kind in artifacts.filter { $0.kind == kind } } ?? artifacts
        return UnifiedArtifactDescriptor.sortedByDate(base, order: sortOrder)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !snapshot.runningJobs.isEmpty {
                    StudioLiveProgressStrip(jobs: snapshot.runningJobs) { job in
                        guard let appModel = model else { return }
                        let resolvedReportId = [job.reportId, snapshot.reportId, item.whitePaperId]
                            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                            .first(where: { !$0.isEmpty })
                        guard let serverKind = job.cancelServerKind,
                              let rid = resolvedReportId else {
                            MeekerHaptics.warning()
                            appModel.showToast("Could not cancel \(job.title) yet — try again in a moment.")
                            return
                        }
                        await appModel.cancelStudioJob(
                            reportId: rid,
                            kind: serverKind,
                            actionItemId: item.id,
                            label: job.title
                        )
                    }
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

                if let reportId = snapshot.reportId {
                    WorkspaceCourseMasteryCard(reportId: reportId, projectTitle: snapshot.title)
                }

                ForEach(failedKinds) { kind in
                    VStack(alignment: .leading, spacing: 8) {
                        Label("\(kind.projectLabel) couldn’t finish", systemImage: "exclamationmark.circle")
                            .font(.headline)
                        Text("Review the settings and try again. You can still open your finished work.")
                            .font(.subheadline).foregroundStyle(.secondary)
                        Button("Retry") { onCreateArtifact(kind) }.buttonStyle(.bordered)
                    }
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MeekerTheme.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
                }
                if !artifacts.isEmpty {
                    StudioFilterChipBar(
                        artifacts: artifacts,
                        presentKinds: presentKinds,
                        selectedFilter: $selectedFilter,
                        viewMode: Binding(
                            get: { viewMode },
                            set: { viewModeRaw = $0.rawValue }
                        ),
                        sortOrder: Binding(
                            get: { sortOrder },
                            set: { sortOrderRaw = $0.rawValue }
                        )
                    )
                    .zIndex(10)

                    if viewMode == .list {
                        LazyVStack(spacing: 10) {
                            ForEach(filteredArtifacts) { artifact in
                                StudioArtifactListRow(
                                    artifact: artifact,
                                    isLoading: loadingArtifactId == artifact.id,
                                    isPlayingAudio: artifact.kind == .audio
                                        && AudioBriefPlayer.shared.isCurrentlyPlaying(id: "full-audio-\(artifact.reportId)"),
                                    loadThumbnail: { await loadThumbnail(artifact) },
                                    onTap: { onOpenArtifact(artifact) },
                                    onCreateAnother: { onCreateArtifact(artifact.kind) },
                                    onRefineVideo: artifact.kind == .video ? { onRefineVideo(artifact) } : nil,
                                    onDeleteVariant: { onDeleteArtifact(artifact) }
                                )
                            }
                        }
                        .zIndex(1)
                    } else {
                        LazyVGrid(columns: gridColumns, spacing: isWide ? 14 : 12) {
                            ForEach(filteredArtifacts) { artifact in
                                StudioArtifactGridCard(
                                    artifact: artifact,
                                    isLoading: loadingArtifactId == artifact.id,
                                    isPlayingAudio: artifact.kind == .audio
                                        && AudioBriefPlayer.shared.isCurrentlyPlaying(id: "full-audio-\(artifact.reportId)"),
                                    thumbnailHeight: isWide ? 136 : 108,
                                    loadThumbnail: { await loadThumbnail(artifact) },
                                    onTap: { onOpenArtifact(artifact) },
                                    onCreateAnother: { onCreateArtifact(artifact.kind) },
                                    onRefineVideo: artifact.kind == .video ? { onRefineVideo(artifact) } : nil,
                                    onDeleteVariant: { onDeleteArtifact(artifact) }
                                )
                            }
                        }
                        .zIndex(1)
                    }
                }

                if artifacts.isEmpty && snapshot.runningJobs.isEmpty && failedKinds.isEmpty {
                    ContentUnavailableView {
                        Label("No artifacts yet", systemImage: "rectangle.stack")
                    } description: {
                        Text("Generate a white paper, tutorial, study deck, slides, spreadsheet, infographic, audio, video or story in Studio. Everything created for this project appears here.")
                    } actions: {
                        Button("Open Studio", action: onOpenStudio)
                            .buttonStyle(.borderedProminent)
                    }
                }
            }
            .padding(isWide ? 28 : 18)
            .frame(maxWidth: isWide ? 1180 : .infinity, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .onChange(of: presentKinds) { _, newKinds in
            if let currentFilter = selectedFilter, !newKinds.contains(currentFilter) {
                selectedFilter = nil
            }
        }
    }
}

// MARK: - Studio (Creation Workshop)

private struct WorkspaceStudioTabView: View {
    let snapshot: WorkspaceProjectSnapshot
    let artifacts: [UnifiedArtifactDescriptor]
    var availableWidth: CGFloat = 0
    let onCreateArtifact: (PeerArtifactKind) -> Void
    let onOpenArtifacts: () -> Void

    private var isWide: Bool { availableWidth >= 680 }

    private var gridColumns: [GridItem] {
        if isWide {
            return [GridItem(.adaptive(minimum: 195, maximum: 265), spacing: 14)]
        }
        return [
            GridItem(.flexible(), spacing: 12),
            GridItem(.flexible(), spacing: 12),
        ]
    }

    private func existingCount(for kind: PeerArtifactKind) -> Int {
        artifacts.filter { $0.kind == kind }.count
    }

    private func isRunning(_ kind: PeerArtifactKind) -> Bool {
        snapshot.runningJobs.contains { $0.kind == kind }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !snapshot.runningJobs.isEmpty {
                    Button(action: onOpenArtifacts) {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(snapshot.runningJobs.count) \(snapshot.runningJobs.count == 1 ? "artifact" : "artifacts") generating")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text("View live progress in Artifacts")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .strokeBorder(MeekerTheme.amber.opacity(0.28), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }

                Text("Create a new artifact from this project’s sources. Finished work and progress appear in Artifacts.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                LazyVGrid(columns: gridColumns, spacing: isWide ? 14 : 12) {
                    ForEach(PeerArtifactPalette.orderedKinds) { kind in
                        let accent = PeerArtifactPalette.accent(for: kind)
                        let count = existingCount(for: kind)
                        let running = isRunning(kind)

                        Button {
                            MeekerHaptics.lightTap()
                            onCreateArtifact(kind)
                        } label: {
                            VStack(alignment: .leading, spacing: 10) {
                                HStack(alignment: .center) {
                                    Image(systemName: kind.iconName)
                                        .font(.headline.weight(.semibold))
                                        .foregroundStyle(kind == .whitePaper ? MeekerTheme.onAccent : .white)
                                        .frame(width: 36, height: 36)
                                        .background(accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                                    Spacer(minLength: 4)

                                    if running {
                                        HStack(spacing: 4) {
                                            ProgressView().controlSize(.mini)
                                            Text("Live")
                                                .font(.caption2.weight(.bold))
                                        }
                                        .foregroundStyle(MeekerTheme.amber)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(MeekerTheme.amber.opacity(0.12), in: Capsule())
                                    } else if count > 0 {
                                        Text("\(count) ready")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(accent)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(accent.opacity(0.12), in: Capsule())
                                    } else {
                                        Text("+ New")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.secondary)
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 4)
                                            .background(Color.primary.opacity(0.06), in: Capsule())
                                    }
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(kind.projectLabel)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(kind.projectDescription)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(3)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)

                                Spacer(minLength: 0)
                            }
                            .padding(13)
                            .frame(maxWidth: .infinity, minHeight: 136, alignment: .topLeading)
                            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.07), lineWidth: 1)
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(kind.projectLabel), \(kind.projectDescription)")
                    }
                }
            }
            .padding(isWide ? 28 : 18)
            .frame(maxWidth: isWide ? 1180 : .infinity, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
    }
}

private struct StudioLiveProgressStrip: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let jobs: [WorkspaceRunningJob]
    var onCancel: ((WorkspaceRunningJob) async -> Void)? = nil
    @State private var cancellationState = StudioJobCancellationState()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(MeekerTheme.amber)
                Text("In progress (\(jobs.count))")
                    .font(.caption2.weight(.bold))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Safe to leave")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(MeekerTheme.amber.opacity(0.14), in: Capsule())
                    .foregroundStyle(MeekerTheme.amber)
            }

            ForEach(jobs) { job in
                let isCancelling = cancellationState.isCancelling(job.id)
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
                        if let onCancel, job.cancelServerKind != nil {
                            Button {
                                guard cancellationState.begin(job.id) else { return }
                                Task {
                                    defer { cancellationState.finish(job.id) }
                                    await onCancel(job)
                                }
                            } label: {
                                if isCancelling {
                                    ProgressView()
                                        .controlSize(.mini)
                                        .frame(width: 18, height: 18)
                                } else {
                                    Label("Cancel", systemImage: "xmark")
                                        .labelStyle(.titleAndIcon)
                                        .font(.caption2.weight(.semibold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(Color.secondary.opacity(0.14), in: Capsule())
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .buttonStyle(.plain)
                            .disabled(isCancelling)
                            .accessibilityLabel("Cancel \(job.title)")
                        }
                    }

                    ProgressView(value: Double(job.progress), total: 100)
                        .tint(job.accent)
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: job.progress)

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
        .onChange(of: jobs.map(\.id)) { _, activeJobIds in
            cancellationState.prune(activeJobIds: activeJobIds)
        }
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
    @Binding var viewMode: ArtifactViewLayoutMode
    @Binding var sortOrder: ArtifactDateSortOrder

    private var titleLabel: some View {
        Text("Your work")
            .font(.title2.bold())
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort by Date", selection: $sortOrder) {
                ForEach(ArtifactDateSortOrder.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "arrow.up.arrow.down")
                    .font(.caption.weight(.semibold))
                Text(sortOrder.shortLabel)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color.primary.opacity(0.06), in: Capsule())
            .higTouchTarget()
        }
        .fixedSize()
        .accessibilityLabel("Sort artifacts by date: \(sortOrder.label)")
    }

    private var filterMenu: some View {
        Menu {
            Picker("Format", selection: $selectedFilter) {
                Label("All formats (\(artifacts.count))", systemImage: "square.stack.3d.up")
                    .tag(PeerArtifactKind?.none)
                ForEach(presentKinds) { kind in
                    let count = artifacts.filter { $0.kind == kind }.count
                    Label("\(kind.projectLabel) (\(count))", systemImage: kind.iconName)
                        .tag(Optional(kind))
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: selectedFilter?.iconName ?? "line.3.horizontal.decrease")
                    .font(.caption.weight(.semibold))
                Text(selectedFilter?.shortLabel ?? "All")
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(selectedFilter == nil ? Color.primary : PeerArtifactPalette.accent(for: selectedFilter!))
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                (selectedFilter == nil ? Color.primary.opacity(0.06) : PeerArtifactPalette.accent(for: selectedFilter!).opacity(0.14)),
                in: Capsule()
            )
            .higTouchTarget()
        }
        .fixedSize()
        .accessibilityLabel("Filter artifacts by type")
        .accessibilityValue(selectedFilter?.projectLabel ?? "All formats")
    }

    private var viewModeToggle: some View {
        HStack(spacing: 0) {
            ForEach(ArtifactViewLayoutMode.allCases) { option in
                let selected = viewMode == option
                Button {
                    MeekerHaptics.lightTap()
                    viewMode = option
                } label: {
                    Image(systemName: option.iconName)
                        .font(.caption.weight(.bold))
                        .foregroundStyle(selected ? MeekerTheme.onAccent : .secondary)
                        .frame(width: 32, height: 28)
                        .background(
                            selected ? MeekerTheme.amber : Color.clear,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                        .higTouchTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(option.label) view")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .background {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(0.06))
                .frame(height: 32)
        }
        .fixedSize()
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                titleLabel
                Spacer(minLength: 4)
                sortMenu
                filterMenu
                viewModeToggle
            }

            VStack(alignment: .leading, spacing: 4) {
                titleLabel
                HStack(spacing: 8) {
                    sortMenu
                    filterMenu
                    Spacer(minLength: 4)
                    viewModeToggle
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Your work")
                    .font(.title2.bold())
                HStack(spacing: 8) {
                    sortMenu
                    filterMenu
                    Spacer(minLength: 0)
                }
                viewModeToggle
            }

            VStack(alignment: .leading, spacing: 4) {
                Text("Your work")
                    .font(.title2.bold())
                sortMenu
                filterMenu
                viewModeToggle
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .contentShape(Rectangle())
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
    var height: CGFloat = 108

    private var showDistinctBadge: Bool {
        let trimmed = badge.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.lowercased() != kind.shortLabel.lowercased()
            && trimmed.lowercased() != kind.projectLabel.lowercased()
    }

    var body: some View {
        ZStack {
            if let thumbnail {
                Color.clear
                    .frame(maxWidth: .infinity)
                    .frame(height: height)
                    .overlay {
                        Image(uiImage: thumbnail)
                            .resizable()
                            .scaledToFill()
                            .allowsHitTesting(false)
                    }
                    .clipped()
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
                    Color.black.opacity(0.36),
                    Color.black.opacity(0.08),
                    Color.black.opacity(0.58),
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

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    HStack(spacing: 4) {
                        Image(systemName: kind.iconName)
                            .font(.caption2.weight(.bold))
                        Text(kind.shortLabel)
                            .font(.caption2.weight(.bold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 3.5)
                    .background(accent.opacity(0.92), in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(Color.white.opacity(0.24), lineWidth: 0.6)
                    )
                    .shadow(color: .black.opacity(0.25), radius: 3, y: 1)

                    Spacer(minLength: 36)
                }
                .padding(.top, 8)
                .padding(.horizontal, 8)

                Spacer()

                if showDistinctBadge {
                    HStack {
                        Text(badge)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2.5)
                            .background(Color.black.opacity(0.54), in: Capsule())
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 8)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .clipped()
        .contentShape(Rectangle())
    }
}

private struct StudioArtifactCardSurface: View {
    let artifact: UnifiedArtifactDescriptor
    let accent: Color
    let gradientColors: [Color]
    let thumbnail: UIImage?
    let isLoading: Bool
    let isPlayingAudio: Bool
    var thumbnailHeight: CGFloat = 108

    private var dateLabel: String {
        DateFormatting.compactRelativeDate(artifact.createdAt)
    }

    private var footerLine: String {
        let base = artifact.subtitle.isEmpty ? artifact.kind.projectLabel : artifact.subtitle
        return dateLabel.isEmpty ? base : "\(dateLabel) · \(base)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            StudioArtifactCardHeader(
                kind: artifact.kind,
                badge: artifact.badge,
                accent: accent,
                gradientColors: gradientColors,
                thumbnail: thumbnail,
                isLoading: isLoading,
                isPlayingAudio: isPlayingAudio,
                height: thumbnailHeight
            )

            VStack(alignment: .leading, spacing: 3) {
                Text(artifact.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text(footerLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
            .background(MeekerTheme.cardBackground)
        }
        .clipShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(accent.opacity(isPlayingAudio ? 0.65 : 0.20), lineWidth: isPlayingAudio ? 1.8 : 1)
        )
        .shadow(color: Color.black.opacity(0.06), radius: 4, y: 2)
    }
}

private struct StudioArtifactListRow: View {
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

    private var dateLabel: String {
        DateFormatting.compactRelativeDate(artifact.createdAt)
    }

    private var showDistinctBadge: Bool {
        let trimmed = artifact.badge.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return trimmed.lowercased() != artifact.kind.shortLabel.lowercased()
            && trimmed.lowercased() != artifact.kind.projectLabel.lowercased()
    }

    var body: some View {
        HStack(spacing: 12) {
            Button {
                MeekerHaptics.lightTap()
                onTap()
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        if let thumbnail {
                            Color.clear
                                .frame(width: 54, height: 54)
                                .overlay {
                                    Image(uiImage: thumbnail)
                                        .resizable()
                                        .scaledToFill()
                                        .allowsHitTesting(false)
                                }
                                .clipped()
                        } else {
                            LinearGradient(
                                colors: gradientColors,
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                            Image(systemName: artifact.kind.iconName)
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.92))
                        }

                        if isLoading {
                            Color.black.opacity(0.45)
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        } else if isPlayingAudio {
                            Color.black.opacity(0.35)
                            Image(systemName: "waveform")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 54, height: 54)
                    .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                            .stroke(accent.opacity(0.28), lineWidth: 1)
                    )
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: artifact.kind.iconName)
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 21, height: 21)
                            .background(accent, in: Circle())
                            .overlay(Circle().stroke(MeekerTheme.cardBackground, lineWidth: 1.8))
                            .offset(x: 4, y: 4)
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        Text(artifact.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)

                        HStack(spacing: 6) {
                            HStack(spacing: 3.5) {
                                Image(systemName: artifact.kind.iconName)
                                    .font(.caption2.weight(.bold))
                                Text(artifact.kind.shortLabel)
                                    .font(.caption2.weight(.bold))
                            }
                            .foregroundStyle(accent)
                            .padding(.horizontal, 6.5)
                            .padding(.vertical, 2)
                            .background(accent.opacity(0.13), in: Capsule())

                            if showDistinctBadge {
                                Text(artifact.badge)
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            } else if !artifact.subtitle.isEmpty {
                                Text(artifact.subtitle)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if !dateLabel.isEmpty {
                        Text(dateLabel)
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Menu {
                versionActions
            } label: {
                Image(systemName: "ellipsis")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .higTouchTarget()
            }
            .accessibilityLabel("Options for \(artifact.title)")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(accent.opacity(isPlayingAudio ? 0.65 : 0.14), lineWidth: isPlayingAudio ? 1.6 : 1)
        )
        .contextMenu { versionActions }
        .accessibilityLabel("\(artifact.kind.projectLabel). \(artifact.title). \(dateLabel)")
        .task(id: "\(artifact.id)|\(artifact.thumbnailAssetId ?? "")") {
            guard let assetId = artifact.thumbnailAssetId, !assetId.isEmpty else {
                thumbnail = nil
                return
            }
            thumbnail = await loadThumbnail()
        }
    }

    @ViewBuilder
    private var versionActions: some View {
        Button(action: onTap) {
            Label("Open \(artifact.kind.displayName)", systemImage: artifact.kind.iconName)
        }
        Button(action: onCreateAnother) {
            Label(
                artifact.kind == .audio ? "Replace audio" : artifact.kind == .googleSheet ? "Update spreadsheet" : "Create another version",
                systemImage: "plus.square.on.square"
            )
        }
        if let onRefineVideo {
            Button(action: onRefineVideo) {
                Label("Refine video", systemImage: "wand.and.stars")
            }
        }
        if let onDeleteVariant {
            Divider()
            Button(role: .destructive, action: onDeleteVariant) {
                Label("Delete \(artifact.kind.displayName)", systemImage: "trash")
            }
        }
    }
}

private struct StudioArtifactGridCard: View {
    let artifact: UnifiedArtifactDescriptor
    let isLoading: Bool
    let isPlayingAudio: Bool
    var thumbnailHeight: CGFloat = 108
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
                isPlayingAudio: isPlayingAudio,
                thumbnailHeight: thumbnailHeight
            )
        }
        .buttonStyle(.plain)
        .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        .contextMenu { versionActions }
        .accessibilityLabel("\(artifact.kind.projectLabel). \(artifact.title). \(artifact.subtitle)")
        .overlay(alignment: .topTrailing) {
            Menu { versionActions } label: {
                Image(systemName: "ellipsis").font(.headline).foregroundStyle(.primary)
                    .frame(width: 32, height: 32)
                    .background(.regularMaterial, in: Circle())
                    .frame(width: 46, height: 46)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Options for \(artifact.title)")
        }
        .task(id: "\(artifact.id)|\(artifact.thumbnailAssetId ?? "")") {
            guard let assetId = artifact.thumbnailAssetId, !assetId.isEmpty else {
                thumbnail = nil
                return
            }
            thumbnail = await loadThumbnail()
        }
    }

    @ViewBuilder
    private var versionActions: some View {
            Button(action: onTap) {
                Label("Open \(artifact.kind.displayName)", systemImage: artifact.kind.iconName)
            }
            Button(action: onCreateAnother) {
                Label(artifact.kind == .audio ? "Replace audio" : artifact.kind == .googleSheet ? "Update spreadsheet" : "Create another version",
                      systemImage: "plus.square.on.square")
            }
            if let onRefineVideo {
                Button(action: onRefineVideo) {
                    Label("Refine video", systemImage: "wand.and.stars")
                }
            }
            if let onDeleteVariant {
                Divider()
                Button(role: .destructive, action: onDeleteVariant) {
                    Label("Delete \(artifact.kind.displayName)", systemImage: "trash")
                }
            }
    }
}

// MARK: - Tab 3: Sources (User-Attached Sources + Web Research Citations)

private struct WorkspaceSourcesTabView: View {
    let snapshot: WorkspaceProjectSnapshot
    let isStartingEnrich: Bool
    var availableWidth: CGFloat = 0
    let onTapImportSource: () -> Void
    let onDeleteUserSource: (String) -> Void
    let onTapEnrichWebResearch: () -> Void

    private var isWide: Bool { availableWidth >= 680 }
    private var useSideBySide: Bool {
        availableWidth >= 960 && !snapshot.userSources.isEmpty && !snapshot.webSources.isEmpty
    }

    var body: some View {
        ScrollView {
            if useSideBySide {
                let userColumnWidth = min(380, max(300, floor((availableWidth - 84) * 0.36)))
                let citationsColumnWidth = availableWidth - userColumnWidth - 84
                HStack(alignment: .top, spacing: 24) {
                    WorkspaceUserSourcesSection(
                        sources: snapshot.userSources,
                        onTapImportSource: onTapImportSource,
                        onDeleteSource: onDeleteUserSource
                    )
                    .frame(width: userColumnWidth, alignment: .leading)

                    WorkspaceWebCitationsSection(
                        webSources: snapshot.webSources,
                        isEnriching: snapshot.isEnrichingResearch || isStartingEnrich,
                        useMultiColumnGrid: citationsColumnWidth >= 560,
                        onTapEnrichWebResearch: onTapEnrichWebResearch
                    )
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 28)
                .padding(.top, 18)
                .padding(.bottom, 36)
                .frame(maxWidth: 1180)
                .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 18) {
                    WorkspaceUserSourcesSection(
                        sources: snapshot.userSources,
                        onTapImportSource: onTapImportSource,
                        onDeleteSource: onDeleteUserSource
                    )

                    WorkspaceWebCitationsSection(
                        webSources: snapshot.webSources,
                        isEnriching: snapshot.isEnrichingResearch || isStartingEnrich,
                        useMultiColumnGrid: isWide,
                        onTapEnrichWebResearch: onTapEnrichWebResearch
                    )
                }
                .padding(.horizontal, isWide ? 28 : 16)
                .padding(.top, isWide ? 18 : 14)
                .padding(.bottom, 32)
                .frame(maxWidth: isWide ? 1180 : .infinity, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
    }
}

private struct WorkspaceUserSourcesSection: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let sources: [UserSourceAttachment]
    let onTapImportSource: () -> Void
    let onDeleteSource: (String) -> Void

    @State private var expandedIds: Set<String> = []
    @State private var pendingDelete: UserSourceAttachment?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Text("Your sources (\(sources.count))").font(.headline)

                Spacer()

                if sources.count < 10 {
                    Button(action: onTapImportSource) {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.caption2.weight(.bold))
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
                            Text("Add material for project questions and new work.")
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
                                withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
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
        ExternalWebURL.validated(source.url)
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
                                    .font(.caption2.weight(.bold))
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

                HStack(spacing: 0) {
                    if let externalURL {
                        Link(destination: externalURL) {
                            Image(systemName: "arrow.up.right.square")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(MeekerTheme.cobalt)
                                .higTouchTarget()
                        }
                        .hoverEffect(.highlight)
                        .accessibilityLabel("Open \(source.title)")
                    }

                    if hasDetails {
                        Button(action: onToggleExpand) {
                            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                                .higTouchTarget()
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        .accessibilityLabel(isExpanded ? "Collapse \(source.title) details" : "Expand \(source.title) details")
                    }

                    Button(action: onRequestDelete) {
                        Image(systemName: "trash")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(MeekerTheme.coral.opacity(0.85))
                            .higTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel("Remove \(source.title)")
                }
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
    var useMultiColumnGrid: Bool = false
    let onTapEnrichWebResearch: () -> Void

    @State private var copiedCitations = false

    private let gridColumns = [
        GridItem(.adaptive(minimum: 270, maximum: 460), spacing: 10),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Web citations (\(webSources.count))").font(.headline)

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

                    Text("Add research from the web alongside your own sources.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)

                    Button(action: onTapEnrichWebResearch) {
                        HStack(spacing: 6) {
                            if isEnriching {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(MeekerTheme.onAccent)
                            } else {
                                Image(systemName: "globe")
                                    .font(.caption.weight(.bold))
                            }
                            Text(isEnriching ? "Enriching with Web Research..." : "Add web research")
                                .font(.caption.weight(.bold))
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(MeekerTheme.amber, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .foregroundStyle(MeekerTheme.onAccent)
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
            } else if useMultiColumnGrid {
                LazyVGrid(columns: gridColumns, spacing: 10) {
                    ForEach(Array(webSources.enumerated()), id: \.element.id) { idx, source in
                        citationLinkOrRow(index: idx + 1, source: source)
                    }
                }
            } else {
                VStack(spacing: 8) {
                    ForEach(Array(webSources.enumerated()), id: \.element.id) { idx, source in
                        citationLinkOrRow(index: idx + 1, source: source)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func citationLinkOrRow(index: Int, source: GroundingSource) -> some View {
        if let url = ExternalWebURL.validated(source.uri) {
            Link(destination: url) {
                citationRow(index: index, title: source.title, host: WorkspaceFormatters.cleanHost(for: source.uri))
            }
            .buttonStyle(.plain)
        } else {
            citationRow(index: index, title: source.title, host: source.uri)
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
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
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
    let variantId: String?
    let title: String
    let subtitle: String
    let format: AudioProductionFormat
    let hostVoices: String?
    let initialChapters: [AudioChapter]
    let loadAudioFile: @MainActor @Sendable () async throws -> URL
    let loadTranscript: @MainActor @Sendable () async -> AudioTranscriptPayload?
    let onShareFile: (URL) -> Void
    let onAskHostsLive: (LiveAudioContext) -> Void

    @State private var isDownloading = false
    @State private var isLoadingTranscript = false
    @State private var transcript: AudioTranscriptPayload?
    @State private var errorMessage: String?
    @State private var scrubPosition: Double?

    private var audioId: String { "full-audio-\(reportId)-\(variantId ?? "default")" }

    private var displayedChapters: [AudioChapter] {
        if let loaded = transcript?.chapters, !loaded.isEmpty { return loaded }
        return initialChapters
    }

    var body: some View {
        let player = AudioBriefPlayer.shared
        let isThisActive = player.isActive(id: audioId)
        let isPlaying = player.isCurrentlyPlaying(id: audioId)
        let currentSeconds = scrubPosition ?? (isThisActive ? player.currentTime : 0)
        let activeTurn = transcript?.activeTurn(at: currentSeconds)
        let activeChapter = transcript?.activeChapter(at: currentSeconds)
            ?? displayedChapters.last(where: { Int((currentSeconds * 1000).rounded()) >= $0.startMs })

        NavigationStack {
            VStack(spacing: 14) {
                HStack(spacing: 12) {
                    Image(systemName: format == .audiobook ? "headphones.circle.fill" : format.iconName)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(.white)
                        .frame(width: 48, height: 48)
                        .background(
                            LinearGradient(
                                colors: PeerArtifactPalette.gradientColors(for: .audio, visualThemeId: nil),
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            ),
                            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(title)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)

                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(format == .immersive ? 2 : 1)
                    }

                    Spacer(minLength: 0)
                }

                VStack(spacing: 4) {
                    Slider(
                        value: Binding(
                            get: { currentSeconds },
                            set: { newValue in
                                guard isThisActive else { return }
                                scrubPosition = newValue
                            }
                        ),
                        in: 0...max(1, isThisActive ? player.duration : 1),
                        onEditingChanged: { editing in
                            if !editing {
                                if isThisActive, let target = scrubPosition {
                                    player.seek(to: target)
                                }
                                scrubPosition = nil
                            }
                        }
                    )
                    .tint(PeerArtifactPalette.audioAccent)
                    .disabled(!isThisActive || player.duration <= 0)
                    .accessibilityLabel("Playback position")
                    .accessibilityValue(WorkspaceFormatters.formatAudioTime(currentSeconds))

                    HStack {
                        Text(WorkspaceFormatters.formatAudioTime(currentSeconds))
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
                            .frame(width: 42, height: 42)
                            .background(Color.primary.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Back 15 seconds")
                    .disabled(!isThisActive || player.duration <= 0)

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
                                .frame(width: 56, height: 56)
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
                    .accessibilityLabel(isThisActive && player.isLoading ? "Cancel download" : isPlaying ? "Pause" : "Play")

                    Button {
                        player.skip(by: 15)
                    } label: {
                        Image(systemName: "goforward.15")
                            .font(.title3.weight(.semibold))
                            .frame(width: 42, height: 42)
                            .background(Color.primary.opacity(0.07), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Forward 15 seconds")
                    .disabled(!isThisActive || player.duration <= 0)
                }

                HStack(spacing: 8) {
                    Button {
                        MeekerHaptics.lightTap()
                        player.cyclePlaybackRate()
                    } label: {
                        Text(WorkspaceFormatters.formatRate(player.playbackRate))
                            .font(.caption.monospacedDigit().weight(.bold))
                            .padding(.horizontal, 11)
                            .padding(.vertical, 7)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Playback speed \(WorkspaceFormatters.formatRate(player.playbackRate))")

                    Button {
                        MeekerHaptics.lightTap()
                        triggerAskTheHosts(
                            currentSeconds: currentSeconds,
                            activeChapter: activeChapter,
                            activeTurn: activeTurn
                        )
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "waveform.and.mic")
                            Text(format == .audiobook ? "Ask Live" : "Ask the Hosts")
                        }
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(MeekerTheme.amber, in: Capsule())
                        .foregroundStyle(MeekerTheme.onAccent)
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
                            Text(isDownloading ? "Preparing..." : "Share")
                        }
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(PeerArtifactPalette.audioAccent.opacity(0.15), in: Capsule())
                        .foregroundStyle(PeerArtifactPalette.audioAccent)
                    }
                    .buttonStyle(.plain)
                    .disabled(isDownloading)
                }

                if !displayedChapters.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(displayedChapters) { chapter in
                                let selected = activeChapter?.index == chapter.index
                                Button {
                                    MeekerHaptics.lightTap()
                                    jumpTo(seconds: chapter.startSeconds)
                                } label: {
                                    HStack(spacing: 5) {
                                        Text(WorkspaceFormatters.formatAudioTime(chapter.startSeconds))
                                            .font(.caption2.monospacedDigit().weight(.bold))
                                            .foregroundStyle(selected ? .white.opacity(0.9) : PeerArtifactPalette.audioAccent)
                                        Text(chapter.title)
                                            .font(.caption.weight(.semibold))
                                            .lineLimit(1)
                                            .foregroundStyle(selected ? .white : .primary)
                                    }
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(
                                        selected ? PeerArtifactPalette.audioAccent : Color.primary.opacity(0.06),
                                        in: Capsule()
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }

                if let turns = transcript?.turns, !turns.isEmpty {
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 8) {
                                ForEach(turns) { turn in
                                    let isCurrent = activeTurn?.index == turn.index
                                    Button {
                                        MeekerHaptics.lightTap()
                                        jumpTo(seconds: turn.startSeconds)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 4) {
                                            HStack(spacing: 6) {
                                                Text(turn.speaker.uppercased())
                                                    .font(.caption2.weight(.bold))
                                                    .foregroundStyle(speakerTint(for: turn.speaker))
                                                if let v = turn.voiceName, !v.isEmpty {
                                                    Text("· \(v)")
                                                        .font(.caption2)
                                                        .foregroundStyle(.secondary)
                                                }
                                                Spacer()
                                                Text(WorkspaceFormatters.formatAudioTime(turn.startSeconds))
                                                    .font(.caption2.monospacedDigit())
                                                    .foregroundStyle(.secondary)
                                            }
                                            Text(turn.text)
                                                .font(.footnote)
                                                .foregroundStyle(isCurrent ? .primary : .secondary)
                                                .multilineTextAlignment(.leading)
                                                .fixedSize(horizontal: false, vertical: true)
                                        }
                                        .padding(10)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .background(
                                            isCurrent
                                                ? PeerArtifactPalette.audioAccent.opacity(0.12)
                                                : Color.primary.opacity(0.04),
                                            in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                                        )
                                        .overlay {
                                            if isCurrent {
                                                RoundedRectangle(cornerRadius: 11, style: .continuous)
                                                    .strokeBorder(PeerArtifactPalette.audioAccent.opacity(0.45), lineWidth: 1)
                                            }
                                        }
                                    }
                                    .buttonStyle(.plain)
                                    .id(turn.index)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .onChange(of: activeTurn?.index) { _, newIdx in
                            guard let newIdx, isPlaying else { return }
                            withAnimation(.easeInOut(duration: 0.22)) {
                                proxy.scrollTo(newIdx, anchor: .center)
                            }
                        }
                    }
                } else if isLoadingTranscript {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading interactive chapters & transcript…")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                }

                if let errorMessage, !errorMessage.isEmpty {
                    WorkspaceInlineErrorBanner(message: errorMessage)
                }

                if transcript == nil || (transcript?.turns.isEmpty == true) {
                    Spacer(minLength: 0)
                }
            }
            .padding(18)
            .background(MeekerTheme.groupedBackground)
            .navigationTitle(format == .audiobook ? "Studio Audiobook" : format.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .task(id: audioId) {
                isLoadingTranscript = true
                let loaded = await loadTranscript()
                transcript = loaded
                isLoadingTranscript = false
            }
        }
    }

    private func speakerTint(for speaker: String) -> Color {
        switch speaker.lowercased() {
        case "cohost": return .indigo
        case "guest": return .teal
        default: return PeerArtifactPalette.audioAccent
        }
    }

    private func jumpTo(seconds: TimeInterval) {
        let player = AudioBriefPlayer.shared
        if player.isActive(id: audioId), player.duration > 0 {
            player.seek(to: seconds)
            if !player.isCurrentlyPlaying(id: audioId) {
                let loader = loadAudioFile
                player.togglePlayFile(id: audioId) {
                    try await loader()
                }
            }
        } else {
            let loader = loadAudioFile
            player.togglePlayFile(id: audioId) {
                try await loader()
            }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(450))
                if AudioBriefPlayer.shared.isActive(id: audioId), AudioBriefPlayer.shared.duration > 0 {
                    AudioBriefPlayer.shared.seek(to: seconds)
                }
            }
        }
    }

    private func triggerAskTheHosts(
        currentSeconds: Double,
        activeChapter: AudioChapter?,
        activeTurn: AudioTranscriptTurn?
    ) {
        let player = AudioBriefPlayer.shared
        if player.isCurrentlyPlaying(id: audioId) {
            player.stop()
        }
        let excerpt = transcript?.excerptUpTo(seconds: currentSeconds, maxTurns: 10) ?? ""
        let ctx = LiveAudioContext(
            reportId: reportId,
            variantId: variantId,
            title: title,
            format: format,
            pausedAtSeconds: currentSeconds,
            currentChapter: activeChapter?.title,
            currentSpeaker: activeTurn?.speaker,
            hostVoices: hostVoices,
            transcriptExcerpt: excerpt
        )
        onAskHostsLive(ctx)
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
    let onCreateLink: (Bool?) async throws -> ReportShareLinkInfo
    let onRevokeLink: () async throws -> Void
    let onOpenArtifacts: () -> Void
    let onPresentSystemShare: (URL) -> Void
    @State private var confirmRevoke = false

    @State private var isCreating = false
    @State private var isRevoking = false
    @State private var copiedLink = false
    @State private var allowStudentSync = true
    @State private var isUpdatingStudentSync = false
    @State private var errorMessage: String?

    @inline(never)
    private func resolveShareMeta() -> (urlString: String?, expiresAt: String?, syncEnabled: Bool?) {
        if let live = appModel?.whitePaperReports[reportId] {
            return (live.shareUrl, live.shareExpiresAt, live.shareAllowStudentSync)
        }
        return (fallbackShareUrl, fallbackExpiresAt, nil)
    }

    var body: some View {
        let meta = resolveShareMeta()
        let shareURLString = meta.urlString?.trimmingCharacters(in: .whitespacesAndNewlines)
        let expired = meta.expiresAt.flatMap(DateFormatting.parseISO).map { $0 <= Date() } ?? false
        let shareURL: URL? = expired ? nil : ExternalWebURL.validated(shareURLString)
        let hasTutorials = appModel?.whitePaperReports[reportId]?.tutorialMasterySnapshot() != nil

        NavigationStack {
            ScrollView {
              VStack(alignment: .leading, spacing: 18) {
                Label("Anyone with the link", systemImage: "globe").font(.title2.bold())
                Text("Anyone who receives this link can read the project in a web browser. They can also forward it to others.")
                Divider()
                Text("What’s included").font(.headline)
                Text("The report, citations and illustrations, plus available audio, video, interactive story and linked presentations. Google Drive permissions still apply to linked files.")
                    .foregroundStyle(.secondary)
                Divider()
                if shareURL == nil {
                    Label(expired ? "Link expired. New links last 14 days." : "Expires in 14 days", systemImage: "clock")
                    Text("You can revoke the link at any time.").font(.subheadline).foregroundStyle(.secondary)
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

                        if hasTutorials {
                            VStack(alignment: .leading, spacing: 8) {
                                Toggle(isOn: Binding(
                                    get: { isUpdatingStudentSync ? allowStudentSync : (meta.syncEnabled ?? allowStudentSync) },
                                    set: { newVal in
                                        guard !isUpdatingStudentSync else { return }
                                        let previousVal = meta.syncEnabled ?? allowStudentSync
                                        allowStudentSync = newVal
                                        isUpdatingStudentSync = true
                                        errorMessage = nil
                                        Task {
                                            defer { isUpdatingStudentSync = false }
                                            do {
                                                let updated = try await onCreateLink(newVal)
                                                allowStudentSync = updated.allowStudentSync ?? newVal
                                                MeekerHaptics.actionApproved()
                                            } catch {
                                                allowStudentSync = previousVal
                                                MeekerHaptics.warning()
                                                errorMessage = "Could not update student check-in sync: \(error.localizedDescription)"
                                            }
                                        }
                                    }
                                )) {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Sync student check-ins live")
                                            .font(.caption.weight(.semibold))
                                        Text("Updates Course Mastery Hub when the student marks Got It, Revisit, or Stuck in the browser.")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                .tint(TutorialStudioPalette.teal)
                                .disabled(isUpdatingStudentSync)

                                Button {
                                    let base = shareURL.absoluteString.hasSuffix("/")
                                        ? String(shareURL.absoluteString.dropLast())
                                        : shareURL.absoluteString
                                    UIPasteboard.general.string = "\(base)/tutorial?mode=student"
                                    MeekerHaptics.actionApproved()
                                    appModel?.showToast("Spoiler-Free Student Study Link copied!")
                                } label: {
                                    Label("Copy Student Study Portal Link (Spoiler-Free)", systemImage: "person.badge.shield.checkmark.fill")
                                        .font(.caption.weight(.bold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .background(TutorialStudioPalette.teal.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                        .foregroundStyle(TutorialStudioPalette.teal)
                                }
                                .buttonStyle(.plain)
                            }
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
                                    .background(MeekerTheme.amber, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    .foregroundStyle(MeekerTheme.onAccent)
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
                                    .higTouchTarget()
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.highlight)
                            .accessibilityLabel("Share link")

                            Link(destination: shareURL) {
                                Image(systemName: "safari.fill")
                                    .font(.caption.weight(.bold))
                                    .padding(.horizontal, 13)
                                    .padding(.vertical, 10)
                                    .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                                    .foregroundStyle(.primary)
                                    .higTouchTarget()
                            }
                            .hoverEffect(.highlight)
                            .accessibilityLabel("Open share link in Safari")
                        }

                        Button(role: .destructive) {
                            confirmRevoke = true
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
                                ProgressView().controlSize(.small).tint(MeekerTheme.onAccent)
                            } else {
                                Image(systemName: "link.badge.plus")
                            }
                            Text(isCreating ? "Creating link…" : "Create and copy link")
                        }
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(MeekerTheme.amber, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(MeekerTheme.onAccent)
                    }
                    .buttonStyle(.plain)
                    .disabled(isCreating)
                }

                if let errorMessage, !errorMessage.isEmpty {
                    WorkspaceInlineErrorBanner(message: errorMessage)
                }

                Button(action: onOpenArtifacts) {
                    Label("Share a file from Artifacts instead", systemImage: "doc")
                        .frame(maxWidth: .infinity)
                }
              }
              .padding(20)
            }
            .alert("Revoke this link?", isPresented: $confirmRevoke) {
                Button("Cancel", role: .cancel) {}
                Button("Revoke link", role: .destructive) { revokeLink() }
            } message: {
                Text("Everyone with the link will lose access. Files they already saved will remain available to them.")
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle("Share project")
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
                let link = try await onCreateLink(allowStudentSync)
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
