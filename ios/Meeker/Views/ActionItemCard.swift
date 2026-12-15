@preconcurrency import MarkdownUI
import MeekerCore
import QuickLook
import SwiftUI

struct ActionItemCard: View {
    let item: ActionItem
    let onApprove: () -> Void
    let onToggleComplete: () -> Void
    let onUndo: () -> Void
    let onEdit: () -> Void
    let onPin: () -> Void
    let onDismiss: () -> Void
    var onResolveConflict: (() -> Void)? = nil
    var onRerunResearch: ((ResearchDepth) async -> Void)? = nil
    var onSnooze: (() -> Void)? = nil
    var onSnoozeDays: ((Int) -> Void)? = nil
    var onSnoozeNextMonday: (() -> Void)? = nil
    var onDuplicate: (() -> Void)? = nil
    var onConvertKind: (() -> Void)? = nil
    var onStartFocus: (() -> Void)? = nil
    var onInspectResearch: ((ActionItem) -> Void)? = nil

    private static let infographicIndigo = Color(red: 0.42, green: 0.30, blue: 0.84)
    private static let videoRose = Color(red: 0.78, green: 0.22, blue: 0.44)
    private static let parallaxStoryIndigo = Color(red: 0.44, green: 0.30, blue: 0.86)

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?
    @State private var showResearchReport = false
    @State private var quickLookPDFURL: URL?
    @State private var isExportingQuickPDF = false
    @State private var shareICSURL: URL?

    private var isActionInFlight: Bool {
        appModel?.inFlightActionIds.contains(item.id) == true
    }

    private func openResearchSheet() {
        MeekerHaptics.lightTap()
        if let onInspectResearch {
            onInspectResearch(item)
        } else {
            showResearchReport = true
        }
    }

    private var effectiveRequestedArtifact: RequestedArtifactKind? {
        item.requestedArtifact ?? (item.notes.hasPrefix("Full illustrated White Paper") ? .whitepaper : nil)
    }

    private var sanitizedAudience: String? {
        guard let raw = item.deliverableAudience?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.count >= 3 else { return nil }
        let junk: Set<String> = [
            "hey", "hi", "hello", "um", "uh", "so", "well", "like", "ok", "okay",
            "please", "and", "the", "that", "this", "going", "forward",
        ]
        if junk.contains(raw.lowercased()) { return nil }
        return raw
    }

    private var accentColor: Color {
        switch item.kind {
        case .calendarEvent: return MeekerTheme.cobalt
        case .task: return MeekerTheme.sage
        case .searchQuery: return MeekerTheme.amber
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                leadingControl

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        let isStruckTask = item.kind == .task && item.status == .completed
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                            .strikethrough(isStruckTask, color: .secondary)
                            .foregroundStyle(isStruckTask ? .secondary : .primary)
                            .lineLimit(3)
                        Spacer(minLength: 4)
                        statusPill
                    }

                    if let schedule = item.formattedScheduleLabel {
                        Label(schedule, systemImage: item.kind == .calendarEvent ? "clock" : "calendar")
                            .font(.caption)
                            .foregroundStyle(accentColor)
                    }

                    if !item.notes.isEmpty {
                        Text(item.notes)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(3)
                    }

                    if let warning = item.conflictWarning, !warning.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(warning, systemImage: "exclamationmark.triangle.fill")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(MeekerTheme.coral)
                            if item.kind == .calendarEvent, let onResolveConflict {
                                Button(action: onResolveConflict) {
                                    Label("Move to Next Free Slot", systemImage: "calendar.badge.clock")
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(MeekerTheme.coral.opacity(0.14), in: Capsule())
                                        .foregroundStyle(MeekerTheme.coral)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Move \(item.title) to next free calendar slot")
                            }
                        }
                        .padding(.top, 2)
                    }

                    metadataRow
                }
            }

            if item.kind == .searchQuery {
                liveStudioProgressBanner
            }

            if item.kind == .searchQuery, let condensed = item.condensedAnswer, !condensed.isEmpty {
                searchAnswerBlock(condensed: condensed)
            }

            if item.kind == .searchQuery {
                renderedArtifactsRow
            }

            if let error = item.error, !error.isEmpty {
                Text(error)
                    .font(.caption2)
                    .foregroundStyle(MeekerTheme.coral)
            }

            actionButtonsRow
        }
        .padding(14)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(item.uncertain ? MeekerTheme.amber.opacity(0.4) : Color.primary.opacity(0.06), lineWidth: 1)
        )
        .contextMenu {
            if item.kind == .task {
                Button(action: onToggleComplete) {
                    Label(item.status == .completed ? "Mark Incomplete" : "Complete Task", systemImage: item.status == .completed ? "circle" : "checkmark.circle")
                }
            }
            Button(action: onEdit) {
                Label("Edit", systemImage: "pencil")
            }
            Divider()
            Button(role: .destructive, action: onDismiss) {
                Label("Delete", systemImage: "trash")
            }
        }
        .sheet(isPresented: $showResearchReport) {
            ResearchReportSheet(item: item, onRerunResearch: onRerunResearch)
                .environment(appModel)
        }
        .sheet(item: Binding(
            get: { shareICSURL.map { IdentifiableURL(url: $0) } },
            set: { if $0 == nil { shareICSURL = nil } }
        )) { identifiable in
            PDFActivityShareSheet(url: identifiable.url)
        }
        .quickLookPreview($quickLookPDFURL)
    }

    @ViewBuilder
    private var leadingControl: some View {
        if item.kind == .task {
            Button(action: onToggleComplete) {
                Image(systemName: item.status == .completed ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(item.status == .completed ? MeekerTheme.sage : accentColor)
            }
            .buttonStyle(.plain)
            .padding(.top, 1)
            .accessibilityLabel(item.status == .completed ? "Mark \(item.title) incomplete" : "Complete \(item.title)")
        } else {
            Image(systemName: item.kind.iconName)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(accentColor)
                .frame(width: 28, height: 28)
                .background(accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    @ViewBuilder
    private var liveStudioProgressBanner: some View {
        let summary = artifactSummary
        if item.isBackgroundResearching || item.isWhitePaperGenerating {
            Button {
                MeekerHaptics.lightTap()
                showResearchReport = true
            } label: {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MeekerTheme.cobalt)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.whitePaperStage ?? (item.isWhitePaperGenerating ? "Writing white paper..." : "Researching with Google Search..."))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text("Running in the cloud — tap to view live progress.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    if let pct = item.whitePaperProgress, item.isWhitePaperGenerating {
                        Text("\(pct)%")
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(MeekerTheme.cobalt)
                    }
                }
                .padding(11)
                .background(MeekerTheme.cobalt.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(MeekerTheme.cobalt.opacity(0.22), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
        } else if summary.isGeneratingSlides {
            let slidesStage = appModel?.googleSlidesReport(for: item)?.googleSlidesStage ?? "Designing Google Slides deck..."
            Button {
                MeekerHaptics.lightTap()
                showResearchReport = true
            } label: {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MeekerTheme.slidesGold)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(slidesStage)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text("Building in Google Slides Studio — tap to view live progress.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    if let pct = summary.googleSlidesProgress {
                        Text("\(pct)%")
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(MeekerTheme.slidesGold)
                    }
                }
                .padding(11)
                .background(MeekerTheme.slidesGold.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(MeekerTheme.slidesGold.opacity(0.28), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
        } else if summary.isGeneratingSheet {
            let sheetStage = appModel?.googleSheetReport(for: item)?.googleSheetStage ?? "Building Google Sheet workbook..."
            Button {
                MeekerHaptics.lightTap()
                showResearchReport = true
            } label: {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(MeekerTheme.sheetsGreen)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(sheetStage)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text("Building in Google Sheets Studio — tap to view live progress.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    if let pct = summary.googleSheetProgress {
                        Text("\(pct)%")
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(MeekerTheme.sheetsGreen)
                    }
                }
                .padding(11)
                .background(MeekerTheme.sheetsGreen.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(MeekerTheme.sheetsGreen.opacity(0.28), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
        } else if summary.isGeneratingInfographic {
            let infoStage = appModel?.infographicReport(for: item)?.infographicStage ?? "Designing visual infographic..."
            Button {
                openResearchSheet()
            } label: {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Self.infographicIndigo)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(infoStage)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text("Rendering in Infographic Studio — tap to view live progress.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    if let pct = summary.infographicProgress {
                        Text("\(pct)%")
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(Self.infographicIndigo)
                    }
                }
                .padding(11)
                .background(Self.infographicIndigo.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Self.infographicIndigo.opacity(0.28), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
        } else if summary.isGeneratingVideo || item.isGeneratingVideo {
            let videoStage = appModel?.videoReport(for: item)?.videoStage ?? "Rendering Video Overview..."
            let progressPct = summary.videoProgress ?? item.videoProgress
            Button {
                openResearchSheet()
            } label: {
                HStack(spacing: 10) {
                    ProgressView()
                        .controlSize(.small)
                        .tint(Self.videoRose)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(videoStage)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(2)
                        Text("Producing in Video Studio — tap to view live progress.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    if let pct = progressPct {
                        Text("\(pct)%")
                            .font(.caption2.monospacedDigit().weight(.bold))
                            .foregroundStyle(Self.videoRose)
                    }
                }
                .padding(11)
                .background(Self.videoRose.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Self.videoRose.opacity(0.28), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
        } else {
            let storyState = parallaxStoryDisplayState()
            if summary.isGeneratingParallaxStory || item.isGeneratingParallaxStory || storyState.isRunning {
                parallaxStoryProgressBanner(progress: storyState.progress, stage: storyState.stage)
            }
        }
    }

    @inline(never)
    private func parallaxStoryDisplayState() -> (isRunning: Bool, isCompleted: Bool, progress: Int?, stage: String?) {
        guard let report = appModel?.parallaxStoryReport(for: item) else {
            return (false, false, nil, nil)
        }
        return (
            isRunning: report.isParallaxStoryRunning,
            isCompleted: report.hasParallaxStory,
            progress: report.parallaxStoryProgress,
            stage: report.parallaxStoryStage
        )
    }

    @ViewBuilder
    private func parallaxStoryProgressBanner(progress: Int?, stage: String?) -> some View {
        Button {
            openResearchSheet()
        } label: {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(Self.parallaxStoryIndigo)
                VStack(alignment: .leading, spacing: 2) {
                    Text(stage ?? "Rendering 2.5D Parallax Story...")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text("Building in 2.5D Story Studio — tap to view live progress.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                if let pct = progress {
                    Text("\(pct)%")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(Self.parallaxStoryIndigo)
                }
            }
            .padding(11)
            .background(Self.parallaxStoryIndigo.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Self.parallaxStoryIndigo.opacity(0.28), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var statusPill: some View {
        if isActionInFlight && !item.isWhitePaperGenerating && !item.isGeneratingGoogleSlides && !item.isGeneratingGoogleSheet && !item.isGeneratingInfographic && !item.isGeneratingVideo && !item.isGeneratingParallaxStory {
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(MeekerTheme.cobalt)
                Text(item.kind == .searchQuery ? "Starting" : "Saving")
            }
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(MeekerTheme.cobalt.opacity(0.14), in: Capsule())
            .foregroundStyle(MeekerTheme.cobalt)
        } else if item.isBackgroundResearching {
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(MeekerTheme.cobalt)
                Text("Researching")
            }
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(MeekerTheme.cobalt.opacity(0.14), in: Capsule())
            .foregroundStyle(MeekerTheme.cobalt)
        } else if item.isWhitePaperGenerating {
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(MeekerTheme.cobalt)
                Text("Writing \(item.whitePaperProgress ?? 0)%")
            }
            .font(.caption2.weight(.bold))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(MeekerTheme.cobalt.opacity(0.14), in: Capsule())
            .foregroundStyle(MeekerTheme.cobalt)
        } else {
            switch item.status {
            case .pending:
                PillBadge(item.explicitCommand ? "Requested" : "Review", color: MeekerTheme.amber)
            case .scheduled:
                PillBadge("Scheduled", systemImage: "checkmark", color: MeekerTheme.cobalt)
            case .created:
                PillBadge("Synced", systemImage: "checkmark", color: MeekerTheme.sage)
            case .completed:
                if item.kind == .searchQuery {
                    if item.hasCompletedWhitePaper {
                        let figs = item.whitePaperFigureCount ?? 0
                        PillBadge(figs > 0 ? "White Paper · \(figs) figs" : "White Paper", systemImage: "doc.richtext.fill", color: MeekerTheme.amber)
                    } else {
                        PillBadge("Answered", systemImage: "checkmark.seal.fill", color: MeekerTheme.amber)
                    }
                } else {
                    PillBadge("Done", systemImage: "checkmark.circle.fill", color: MeekerTheme.sage)
                }
            case .failed:
                PillBadge("Failed", systemImage: "exclamationmark.circle", color: MeekerTheme.coral)
            case .undone:
                PillBadge("Undone", color: .secondary)
            case .dismissed:
                PillBadge("Dismissed", color: .secondary)
            }
        }
    }

    @ViewBuilder
    private var metadataRow: some View {
        HStack(spacing: 6) {
            if item.effectivePriority == .urgent {
                PillBadge("Urgent", systemImage: "flame.fill", color: MeekerTheme.coral)
            } else if item.effectivePriority == .high {
                PillBadge("High", systemImage: "exclamationmark", color: MeekerTheme.amber)
            }
            if item.uncertain {
                PillBadge("Uncertain", systemImage: "questionmark.circle", color: MeekerTheme.amber)
            }
            if let assignee = item.assignee, !assignee.isEmpty {
                PillBadge(assignee, systemImage: "person.fill", color: .secondary)
            }
            if let speaker = item.speaker, !speaker.isEmpty {
                PillBadge(speaker, systemImage: "waveform", color: .secondary)
            }
            if item.pinned == true {
                PillBadge("Pinned to Widget", systemImage: "pin.fill", color: MeekerTheme.amber)
            }
            if let rule = item.recurrence {
                PillBadge(rule.displayName, systemImage: "repeat", color: MeekerTheme.sage)
            }
            if item.appleEventId != nil {
                PillBadge("Apple", systemImage: "apple.logo", color: .secondary)
            }
            if item.kind == .task, let listName = item.suggestedReminderListName, !listName.isEmpty {
                PillBadge(listName, systemImage: "list.bullet.indent", color: MeekerTheme.sage)
            }
            if item.kind == .searchQuery {
                if effectiveRequestedArtifact == .slides && !item.hasCompletedGoogleSlides && !item.isGeneratingGoogleSlides {
                    PillBadge(
                        item.requestedSlideCount.map { "\($0) Slides" } ?? "Google Slides",
                        systemImage: "play.rectangle.on.rectangle.fill",
                        color: MeekerTheme.slidesGold
                    )
                } else if effectiveRequestedArtifact == .sheet && !item.hasCompletedGoogleSheet && !item.isGeneratingGoogleSheet {
                    PillBadge("Google Sheet", systemImage: "tablecells.fill", color: MeekerTheme.sheetsGreen)
                } else if effectiveRequestedArtifact == .infographic && !item.hasCompletedInfographic && !item.isGeneratingInfographic {
                    let orient = item.requestedInfographicOrientation
                    PillBadge(
                        orient.map { "\($0.shortName) Infographic" } ?? "Infographic",
                        systemImage: orient?.iconName ?? "rectangle.3.group.fill",
                        color: Self.infographicIndigo
                    )
                } else if effectiveRequestedArtifact == .video && !item.hasCompletedVideo && !item.isGeneratingVideo {
                    PillBadge(
                        "Video Overview",
                        systemImage: "film.stack",
                        color: Self.videoRose
                    )
                } else if effectiveRequestedArtifact == .whitepaper && !item.hasCompletedWhitePaper && !item.isWhitePaperGenerating {
                    PillBadge("White Paper", systemImage: "book.pages.fill", color: MeekerTheme.amber)
                }
                if let aud = sanitizedAudience {
                    PillBadge(aud, systemImage: "person.2.fill", color: MeekerTheme.cobalt)
                }
            }
            if let tags = item.tags, !tags.isEmpty {
                ForEach(tags.prefix(3), id: \.self) { tag in
                    PillBadge("#\(tag)", color: MeekerTheme.cobalt)
                }
            }
        }
        .padding(.top, 2)
    }

    @ViewBuilder
    private func searchAnswerBlock(condensed: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Markdown(condensed)
                .markdownTheme(.meekerCompact)
                .textSelection(.enabled)

            HStack(spacing: 8) {
                Button {
                    MeekerHaptics.lightTap()
                    showResearchReport = true
                } label: {
                    Label(
                        item.hasCompletedWhitePaper ? "White Paper" : "Full Report",
                        systemImage: item.hasCompletedWhitePaper ? "book.pages.fill" : "doc.richtext.fill"
                    )
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(MeekerTheme.amber.opacity(0.16), in: Capsule())
                        .foregroundStyle(MeekerTheme.amber)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open full formatted research report for \(item.title)")

                Button {
                    guard !isExportingQuickPDF else { return }
                    isExportingQuickPDF = true
                    let style = appModel?.preferences.reportStyle ?? .editorial
                    Task {
                        defer { isExportingQuickPDF = false }
                        let wp = await appModel?.ensureWhitePaperHydratedForExport(for: item)
                        appModel?.prefetchResearchAudio(for: item, whitePaper: wp)
                        if let wp {
                            let assets = appModel?.cachedAssetMap(for: wp) ?? [:]
                            if let url = try? await ResearchPDFExporter.exportWhitePaperPDF(report: wp, assetsByFileName: assets, style: style) {
                                MeekerHaptics.actionApproved()
                                quickLookPDFURL = url
                            }
                        } else if let url = try? ResearchPDFExporter.exportPDF(for: item, style: style) {
                            MeekerHaptics.actionApproved()
                            quickLookPDFURL = url
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        if isExportingQuickPDF {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.down.doc")
                        }
                        Text(isExportingQuickPDF ? "Exporting…" : "PDF")
                    }
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                        .foregroundStyle(.primary)
                }
                .disabled(isExportingQuickPDF)
                .buttonStyle(.plain)
                .accessibilityLabel("Export \(item.title) as PDF")

                Spacer()

                if let sources = item.sources, !sources.isEmpty {
                    Text("\(sources.count) src")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var artifactSummary: ResearchArtifactSummary {
        guard item.kind == .searchQuery else { return ResearchArtifactSummary() }
        return appModel?.renderedArtifactSummary(for: item)
            ?? ResearchArtifactSummary.resolve(item: item, briefVideoReport: appModel?.videoReport(for: item))
    }

    @ViewBuilder
    private var renderedArtifactsRow: some View {
        let summary = artifactSummary
        let storyState = parallaxStoryDisplayState()
        let isStoryRunning = item.isGeneratingParallaxStory || summary.isGeneratingParallaxStory || storyState.isRunning
        let isStoryCompleted = !isStoryRunning && (item.hasCompletedParallaxStory || summary.hasCompletedParallaxStory || storyState.isCompleted)
        let userSourceCount = item.userSourceCount ?? 0
        if summary.hasAnyArtifacts || userSourceCount > 0 || isStoryRunning || isStoryCompleted {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    if userSourceCount > 0 {
                        let sourceLabel = userSourceCount == 1 ? "1 Source" : "\(userSourceCount) Sources"
                        Button {
                            openResearchSheet()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.text.magnifyingglass")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(sourceLabel)
                            }
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                            .foregroundStyle(.secondary)
                            .overlay(
                                Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(sourceLabel) attached to \(item.title). Tap to inspect sources.")
                    }

                    if summary.isGeneratingSlides {
                        Button {
                            MeekerHaptics.lightTap()
                            showResearchReport = true
                        } label: {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(MeekerTheme.slidesGold)
                                Text(summary.googleSlidesProgress.map { "Slides \($0)%" } ?? "Slides…")
                            }
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(MeekerTheme.slidesGold.opacity(0.14), in: Capsule())
                            .foregroundStyle(MeekerTheme.slidesGold)
                            .overlay(
                                Capsule().stroke(MeekerTheme.slidesGold.opacity(0.28), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Google Slides generating for \(item.title). Tap to view progress.")
                    } else if summary.hasCompletedSlides,
                              let urlStr = summary.googleSlidesUrl,
                              let slidesURL = URL(string: urlStr) {
                        Button {
                            MeekerHaptics.lightTap()
                            openURL(slidesURL)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "play.rectangle.on.rectangle.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(summary.googleSlidesCount.map { "Slides · \($0)" } ?? "Slides")
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .opacity(0.75)
                            }
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(MeekerTheme.slidesGold.opacity(0.15), in: Capsule())
                            .foregroundStyle(MeekerTheme.slidesGold)
                            .overlay(
                                Capsule().stroke(MeekerTheme.slidesGold.opacity(0.28), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            summary.googleSlidesCount.map { "Open \($0)-slide Google Slides deck for \(item.title)" }
                                ?? "Open Google Slides deck for \(item.title)"
                        )
                    }

                    if summary.isGeneratingSheet {
                        Button {
                            MeekerHaptics.lightTap()
                            showResearchReport = true
                        } label: {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(MeekerTheme.sheetsGreen)
                                Text(summary.googleSheetProgress.map { "Sheet \($0)%" } ?? "Sheet…")
                            }
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(MeekerTheme.sheetsGreen.opacity(0.14), in: Capsule())
                            .foregroundStyle(MeekerTheme.sheetsGreen)
                            .overlay(
                                Capsule().stroke(MeekerTheme.sheetsGreen.opacity(0.28), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Google Sheet generating for \(item.title). Tap to view progress.")
                    } else if summary.hasCompletedSheet,
                              let urlStr = summary.googleSheetUrl,
                              let sheetURL = URL(string: urlStr) {
                        Button {
                            MeekerHaptics.lightTap()
                            openURL(sheetURL)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "tablecells.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                Text(summary.googleSheetTabCount.map { "Sheets · \($0)" } ?? "Sheets")
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .opacity(0.75)
                            }
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(MeekerTheme.sheetsGreen.opacity(0.15), in: Capsule())
                            .foregroundStyle(MeekerTheme.sheetsGreen)
                            .overlay(
                                Capsule().stroke(MeekerTheme.sheetsGreen.opacity(0.28), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(
                            summary.googleSheetTabCount.map { "Open \($0)-tab Google Sheet for \(item.title)" }
                                ?? "Open Google Sheet for \(item.title)"
                        )
                    }

                    if summary.isGeneratingInfographic {
                        Button {
                            openResearchSheet()
                        } label: {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(Self.infographicIndigo)
                                Text(summary.infographicProgress.map { "Infographic \($0)%" } ?? "Infographic…")
                            }
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Self.infographicIndigo.opacity(0.14), in: Capsule())
                            .foregroundStyle(Self.infographicIndigo)
                            .overlay(
                                Capsule().stroke(Self.infographicIndigo.opacity(0.28), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Infographic rendering for \(item.title). Tap to view progress.")
                    } else if summary.hasCompletedInfographic {
                        let resolvedOrient = summary.infographicOrientation ?? item.requestedInfographicOrientation ?? .portrait
                        let ratioLabel = resolvedOrient == .landscape ? "16:9" : "3:4"
                        Button {
                            openResearchSheet()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: resolvedOrient.iconName)
                                    .font(.system(size: 10, weight: .semibold))
                                Text("Infographic · \(ratioLabel)")
                            }
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Self.infographicIndigo.opacity(0.15), in: Capsule())
                            .foregroundStyle(Self.infographicIndigo)
                            .overlay(
                                Capsule().stroke(Self.infographicIndigo.opacity(0.28), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open \(ratioLabel) infographic for \(item.title)")
                    }

                    if summary.isGeneratingVideo {
                        Button {
                            openResearchSheet()
                        } label: {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(Self.videoRose)
                                Text(summary.videoProgress.map { "Video \($0)%" } ?? "Video…")
                            }
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Self.videoRose.opacity(0.14), in: Capsule())
                            .foregroundStyle(Self.videoRose)
                            .overlay(
                                Capsule().stroke(Self.videoRose.opacity(0.28), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Video Overview rendering for \(item.title). Tap to view progress.")
                    } else if summary.hasCompletedVideo {
                        let durationPart = summary.formattedVideoDuration.map { " · \($0)" } ?? ""
                        Button {
                            openResearchSheet()
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "film.stack")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("Video\(durationPart)")
                            }
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(Self.videoRose.opacity(0.15), in: Capsule())
                            .foregroundStyle(Self.videoRose)
                            .overlay(
                                Capsule().stroke(Self.videoRose.opacity(0.28), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open Video Overview for \(item.title)")
                    }

                    parallaxStoryArtifactPill(
                        isRunning: isStoryRunning,
                        isCompleted: isStoryCompleted,
                        progress: storyState.progress
                    )

                    if summary.hasCompletedDoc,
                       let urlStr = summary.googleDocUrl,
                       let docURL = URL(string: urlStr) {
                        Button {
                            MeekerHaptics.lightTap()
                            openURL(docURL)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "doc.text.fill")
                                    .font(.system(size: 10, weight: .semibold))
                                Text("Docs")
                                Image(systemName: "arrow.up.right")
                                    .font(.system(size: 8.5, weight: .bold))
                                    .opacity(0.75)
                            }
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(MeekerTheme.cobalt.opacity(0.14), in: Capsule())
                            .foregroundStyle(MeekerTheme.cobalt)
                            .overlay(
                                Capsule().stroke(MeekerTheme.cobalt.opacity(0.26), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Open Google Doc for \(item.title)")
                    }

                    if summary.isGeneratingAudio {
                        let isPodcast = summary.fullAudioFormat == .podcast
                        let audioWord = isPodcast ? "Podcast" : "Audio"
                        Button {
                            openResearchSheet()
                        } label: {
                            HStack(spacing: 4) {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(MeekerTheme.sage)
                                Text(summary.fullAudioProgress.map { "\(audioWord) \($0)%" } ?? "\(audioWord)…")
                            }
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 5)
                            .background(MeekerTheme.sage.opacity(0.14), in: Capsule())
                            .foregroundStyle(MeekerTheme.sage)
                            .overlay(
                                Capsule().stroke(MeekerTheme.sage.opacity(0.26), lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("\(isPodcast ? "2-Host Podcast" : "Full audio") rendering for \(item.title). Tap to view progress.")
                    } else if summary.hasCompletedAudio {
                        audioArtifactPill(summary: summary)
                    }
                }
                .padding(.vertical, 1)
            }
        }
    }

    @ViewBuilder
    private func parallaxStoryArtifactPill(
        isRunning: Bool,
        isCompleted: Bool,
        progress: Int?
    ) -> some View {
        if isRunning {
            Button {
                openResearchSheet()
            } label: {
                HStack(spacing: 4) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(Self.parallaxStoryIndigo)
                    Text(progress.map { "Story \($0)%" } ?? "Story…")
                }
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Self.parallaxStoryIndigo.opacity(0.14), in: Capsule())
                .foregroundStyle(Self.parallaxStoryIndigo)
                .overlay(
                    Capsule().stroke(Self.parallaxStoryIndigo.opacity(0.28), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("2.5D Parallax Story rendering for \(item.title). Tap to view progress.")
        } else if isCompleted {
            Button {
                openResearchSheet()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "square.3.layers.3d.top.filled")
                        .font(.system(size: 10, weight: .semibold))
                    Text("2.5D Story")
                }
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 9)
                .padding(.vertical, 5)
                .background(Self.parallaxStoryIndigo.opacity(0.15), in: Capsule())
                .foregroundStyle(Self.parallaxStoryIndigo)
                .overlay(
                    Capsule().stroke(Self.parallaxStoryIndigo.opacity(0.28), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open 2.5D Parallax Story for \(item.title)")
        }
    }

    @ViewBuilder
    private func audioArtifactPill(summary: ResearchArtifactSummary) -> some View {
        let player = AudioBriefPlayer.shared
        let safeItemId = item.id.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        let reportId = summary.fullAudioReportId ?? item.whitePaperId ?? "wp_\(safeItemId)"
        let audioId = "full-audio-\(reportId)"
        let isThisActive = player.isActive(id: audioId)
        let isThisPlaying = player.isCurrentlyPlaying(id: audioId)
        let isThisLoading = isThisActive && player.isLoading
        let isThisPaused = isThisActive && player.isPaused

        let isPodcast = summary.fullAudioFormat == .podcast
        let idleLabel = isPodcast ? "Podcast" : "Audio"
        let idleIcon = isPodcast ? "person.2.wave.2.fill" : "headphones"

        let labelText: String = {
            if isThisLoading { return "\(idleLabel)…" }
            if isThisPlaying {
                return summary.formattedAudioDuration.map { "Playing · \($0)" } ?? "Playing"
            }
            if isThisPaused { return "Resume" }
            return summary.formattedAudioDuration.map { "\(idleLabel) · \($0)" } ?? idleLabel
        }()

        Button {
            MeekerHaptics.lightTap()
            if let appModel {
                appModel.togglePlayFullAudio(for: item)
            } else {
                openResearchSheet()
            }
        } label: {
            HStack(spacing: 4) {
                if isThisLoading {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(MeekerTheme.sage)
                } else {
                    Image(systemName: isThisPlaying ? "pause.fill" : (isThisPaused ? "play.fill" : idleIcon))
                        .font(.system(size: 10, weight: .semibold))
                }
                Text(labelText)
            }
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                isThisPlaying ? MeekerTheme.sage : MeekerTheme.sage.opacity(0.14),
                in: Capsule()
            )
            .foregroundStyle(isThisPlaying ? .white : MeekerTheme.sage)
            .overlay(
                Capsule().stroke(
                    MeekerTheme.sage.opacity(isThisPlaying ? 0 : 0.26),
                    lineWidth: 0.75
                )
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            isThisPlaying
                ? "Pause \(isPodcast ? "podcast" : "full audio") for \(item.title)"
                : (isThisPaused ? "Resume \(isPodcast ? "podcast" : "full audio") for \(item.title)" : "Play \(isPodcast ? "podcast" : "full audio") for \(item.title)")
        )
    }

    private var primaryApproveLabel: String {
        switch item.kind {
        case .calendarEvent: return "Schedule"
        case .task: return "Approve Task"
        case .searchQuery:
            if effectiveRequestedArtifact == .slides {
                if let n = item.requestedSlideCount { return item.status == .failed ? "Retry \(n)-Slide Deck" : "Build \(n)-Slide Deck" }
                return item.status == .failed ? "Retry Slides Deck" : "Build Slides Deck"
            }
            if effectiveRequestedArtifact == .sheet {
                return item.status == .failed ? "Retry Google Sheet" : "Build Google Sheet"
            }
            if effectiveRequestedArtifact == .infographic {
                if item.status == .failed { return "Retry Infographic" }
                if let orient = item.requestedInfographicOrientation {
                    return "Create \(orient.shortName) Infographic"
                }
                return "Create Infographic"
            }
            if effectiveRequestedArtifact == .video {
                return item.status == .failed ? "Retry Video" : "Render Video"
            }
            if effectiveRequestedArtifact == .whitepaper {
                return item.status == .failed ? "Retry White Paper" : "Write White Paper"
            }
            return item.status == .failed ? "Retry Search" : "Run Search"
        }
    }

    private var primaryApproveIcon: String {
        guard item.kind == .searchQuery else { return "checkmark" }
        if item.status == .failed { return "arrow.clockwise" }
        switch effectiveRequestedArtifact {
        case .slides: return "play.rectangle.on.rectangle.fill"
        case .sheet: return "tablecells.fill"
        case .infographic: return item.requestedInfographicOrientation?.iconName ?? "rectangle.3.group.fill"
        case .video: return "film.stack"
        case .whitepaper: return "book.pages.fill"
        default: return "sparkles"
        }
    }

    private var primaryApproveTint: Color {
        guard item.kind == .searchQuery else { return accentColor }
        switch effectiveRequestedArtifact {
        case .slides: return MeekerTheme.slidesGold
        case .sheet: return MeekerTheme.sheetsGreen
        case .infographic: return Self.infographicIndigo
        case .video: return Self.videoRose
        default: return accentColor
        }
    }

    @ViewBuilder
    private var actionButtonsRow: some View {
        HStack(spacing: 8) {
            if isActionInFlight
                && !item.isBackgroundResearching
                && !item.isWhitePaperGenerating
                && !item.isGeneratingGoogleSlides
                && !item.isGeneratingGoogleSheet
                && !item.isGeneratingInfographic
                && !item.isGeneratingVideo
                && !item.isGeneratingParallaxStory {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white)
                    Text(item.kind == .searchQuery ? "Starting…" : "Working…")
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(primaryApproveTint.opacity(0.85), in: Capsule())
                .foregroundStyle(.white)
            } else if (item.status == .pending || item.status == .undone || item.status == .failed)
                && !item.isBackgroundResearching
                && !item.isWhitePaperGenerating
                && !item.isGeneratingGoogleSlides
                && !item.isGeneratingGoogleSheet
                && !item.isGeneratingInfographic
                && !item.isGeneratingVideo
                && !item.isGeneratingParallaxStory {
                Button(action: onApprove) {
                    Label(primaryApproveLabel, systemImage: primaryApproveIcon)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(primaryApproveTint, in: Capsule())
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            } else if item.status == .scheduled || item.status == .created {
                Button(action: onUndo) {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                        .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
            }

            Button(action: onEdit) {
                Image(systemName: "pencil")
                    .font(.caption.weight(.semibold))
                    .padding(7)
                    .background(Color.primary.opacity(0.06), in: Circle())
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Edit \(item.title)")

            if item.kind == .task, item.status != .completed, let onStartFocus {
                Button(action: onStartFocus) {
                    Label("Focus", systemImage: "timer")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(MeekerTheme.amber.opacity(0.14), in: Capsule())
                        .foregroundStyle(MeekerTheme.amber)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Start 25-minute focus sprint for \(item.title)")
            }

            Spacer()

            Menu {
                if item.kind == .task {
                    Button(action: onPin) {
                        Label(
                            item.pinned == true ? "Unpin from Widget" : "Pin to Widget",
                            systemImage: item.pinned == true ? "pin.slash" : "pin"
                        )
                    }
                }

                if item.kind == .calendarEvent {
                    Button {
                        if let url = try? ICSExporter.writeTemporaryICSFile(events: [item], filenameStem: item.title) {
                            MeekerHaptics.lightTap()
                            shareICSURL = url
                        }
                    } label: {
                        Label("Share .ics Invite", systemImage: "calendar.badge.plus")
                    }
                }

                Button {
                    let payload = item.notes.isEmpty ? item.title : "\(item.title)\n\(item.notes)"
                    UIPasteboard.general.string = payload
                    MeekerHaptics.lightTap()
                } label: {
                    Label("Copy Title & Notes", systemImage: "doc.on.doc")
                }

                if item.kind == .task, item.status != .completed, (onSnoozeDays != nil || onSnoozeNextMonday != nil || onSnooze != nil) {
                    Menu {
                        if let onSnoozeDays {
                            Button("Tomorrow (+1d)") { onSnoozeDays(1) }
                            Button("In 3 Days (+3d)") { onSnoozeDays(3) }
                        } else if let onSnooze {
                            Button("Tomorrow (+1d)", action: onSnooze)
                        }
                        if let onSnoozeNextMonday {
                            Button("Next Monday") { onSnoozeNextMonday() }
                        }
                    } label: {
                        Label("Snooze", systemImage: "clock.arrow.circlepath")
                    }
                }

                if let onDuplicate {
                    Button {
                        onDuplicate()
                    } label: {
                        Label("Duplicate", systemImage: "plus.square.on.square")
                    }
                }

                if (item.kind == .task || item.kind == .calendarEvent), let onConvertKind {
                    Button {
                        onConvertKind()
                    } label: {
                        Label(
                            item.kind == .task ? "Convert to Calendar Event" : "Convert to Task",
                            systemImage: item.kind == .task ? "calendar" : "checklist"
                        )
                    }
                }

                Divider()

                Button(role: .destructive, action: onDismiss) {
                    Label("Delete", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.caption.weight(.bold))
                    .padding(7)
                    .background(Color.primary.opacity(0.06), in: Circle())
                    .foregroundStyle(.secondary)
            }
            .accessibilityLabel("More actions for \(item.title)")
        }
        .padding(.top, 2)
    }
}
