@preconcurrency import MarkdownUI
import MeekerCore
import QuickLook
import SwiftUI

struct ActionItemCard: View {
    private struct LocalWorkspaceLaunch: Identifiable {
        let id = UUID()
        let launch: ProjectWorkspaceInitialLaunch
    }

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
    var onOpenWorkspace: ((ProjectWorkspaceInitialLaunch) -> Void)? = nil

    private static let infographicIndigoRGB = (red: 0.42, green: 0.30, blue: 0.84)
    private static let studyDeckIndigoRGB = (red: 0.39, green: 0.40, blue: 0.95)
    private static let videoRoseRGB = (red: 0.78, green: 0.22, blue: 0.44)
    private static let tutorialTealRGB = (red: 0.09, green: 0.43, blue: 0.45)

    private static let infographicIndigo = Color(
        red: infographicIndigoRGB.red,
        green: infographicIndigoRGB.green,
        blue: infographicIndigoRGB.blue
    )
    private static let studyDeckIndigo = Color(
        red: studyDeckIndigoRGB.red,
        green: studyDeckIndigoRGB.green,
        blue: studyDeckIndigoRGB.blue
    )
    private static let videoRose = Color(
        red: videoRoseRGB.red,
        green: videoRoseRGB.green,
        blue: videoRoseRGB.blue
    )
    private static let parallaxStoryIndigo = Color(red: 0.44, green: 0.30, blue: 0.86)

    @Environment(MeekerAppModel.self) private var appModel: MeekerAppModel?
    @State private var localWorkspaceLaunch: LocalWorkspaceLaunch?
    @State private var quickLookPDFURL: URL?
    @State private var isExportingQuickPDF = false
    @State private var shareICSURL: URL?

    private var isActionInFlight: Bool {
        appModel?.inFlightActionIds.contains(item.id) == true
    }

    private func openWorkspace(_ launch: ProjectWorkspaceInitialLaunch) {
        MeekerHaptics.lightTap()
        if case .openArtifact(let artifact) = launch {
            appModel?.recordArtifactOpened(artifact)
        }
        if let onOpenWorkspace {
            onOpenWorkspace(launch)
        } else if case .defaultTab = launch, let onInspectResearch {
            onInspectResearch(item)
        } else {
            localWorkspaceLaunch = LocalWorkspaceLaunch(launch: launch)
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

    private var hasAnsweredContent: Bool {
        guard item.kind == .searchQuery else { return false }
        let hasCondensed = !(item.condensedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasDetailed = !(item.detailedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return hasCondensed || hasDetailed || item.hasCompletedWhitePaper || (item.userSourceCount ?? 0) > 0
    }

    private var activeJobBanner: ResearchJobBannerInfo? {
        guard item.kind == .searchQuery else { return nil }
        if let appModel {
            return appModel.activeResearchJobBanner(for: item)
        }
        if item.isBackgroundResearching {
            return ResearchJobBannerInfo(
                kind: .webResearch,
                stage: item.whitePaperStage ?? "Researching with Google Search...",
                subtitle: "Running in the cloud — tap to view live progress.",
                progress: nil
            )
        }
        if item.isWhitePaperGenerating {
            return ResearchJobBannerInfo(
                kind: .whitePaper,
                stage: item.whitePaperStage ?? "Authoring White Paper...",
                subtitle: "Running in the cloud — tap to view live progress.",
                progress: item.whitePaperProgress
            )
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if item.kind == .searchQuery {
                researchCardContent
            } else {
                standardCardContent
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
                    Label(
                        item.status == .completed ? "Mark Incomplete" : "Complete Task",
                        systemImage: item.status == .completed ? "circle" : "checkmark.circle"
                    )
                }
            }
            if item.kind == .searchQuery {
                Button {
                    openWorkspace(.defaultTab)
                } label: {
                    Label("Open Project Workspace", systemImage: "rectangle.grid.1x2")
                }
                Button {
                    openWorkspace(.chooseFormat)
                } label: {
                    Label("Create Deliverable", systemImage: "plus.circle")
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
        .projectWorkspacePresentation(item: $localWorkspaceLaunch) { req in
            ResearchReportSheet(
                item: item,
                initialLaunch: req.launch,
                onRerunResearch: onRerunResearch
            )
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

    // MARK: - Research Project Card Layout

    @ViewBuilder
    private var researchCardContent: some View {
        let origin = appModel?.projectOriginBadge(for: item)
        let jobBanner = activeJobBanner
        let artifacts = appModel?.unifiedArtifacts(for: item) ?? []
        let showQuickLaunchStrip = !artifacts.isEmpty || hasAnsweredContent || item.status == .completed

        Button {
            openWorkspace(.defaultTab)
        } label: {
            VStack(alignment: .leading, spacing: 9) {
                ResearchOriginKickerRow(
                    originLabel: origin?.label ?? "WEB RESEARCH",
                    isUserSourcesOnly: origin?.isUserSourcesOnly ?? false,
                    showsOpenChevron: true,
                    trailingBadge: researchHeaderStatusBadge
                )

                HStack(alignment: .top, spacing: 10) {
                    leadingControl

                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .multilineTextAlignment(.leading)
                            .lineLimit(3)

                        if !item.notes.isEmpty {
                            Text(item.notes)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.leading)
                                .lineLimit(2)
                        }

                        metadataRow
                    }
                    Spacer(minLength: 0)
                }

                if let condensed = item.condensedAnswer, !condensed.isEmpty {
                    researchBriefPreviewBlock(condensed: condensed)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open project workspace for \(item.title)")

        if let jobBanner {
            ResearchLiveProgressBannerView(banner: jobBanner) {
                let targetTab: ProjectWorkspaceInitialLaunch = (jobBanner.kind == .webResearch || jobBanner.kind == .enrichResearch)
                    ? .tab(.brief)
                    : .tab(.artifacts)
                openWorkspace(targetTab)
            }
        }

        if showQuickLaunchStrip {
            DeliverableQuickLaunchStrip(
                projectTitle: item.title,
                artifacts: artifacts,
                onTapArtifact: { artifact in
                    openWorkspace(.openArtifact(artifact))
                },
                onTapMore: {
                    openWorkspace(.tab(.artifacts))
                },
                onTapCreate: {
                    openWorkspace(.chooseFormat)
                }
            )
        }
    }

    private var researchHeaderStatusBadge: (text: String, icon: String?, color: Color, isLoading: Bool)? {
        if isActionInFlight && !item.isAnyBackgroundJobActive {
            return ("Starting", nil, MeekerTheme.cobalt, true)
        }
        if item.isBackgroundResearching {
            return ("Researching", nil, MeekerTheme.cobalt, true)
        }
        if item.isWhitePaperGenerating {
            return ("Writing \(item.whitePaperProgress ?? 0)%", nil, MeekerTheme.cobalt, true)
        }
        switch item.status {
        case .pending:
            return (item.explicitCommand ? "Requested" : "Review", nil, MeekerTheme.amber, false)
        case .failed:
            return ("Failed", "exclamationmark.circle", MeekerTheme.coral, false)
        case .undone:
            return ("Undone", nil, .secondary, false)
        case .dismissed:
            return ("Dismissed", nil, .secondary, false)
        default:
            return nil
        }
    }

    @ViewBuilder
    private func researchBriefPreviewBlock(condensed: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if MathMLRenderer.containsRenderableMath(condensed) {
                LiveMathProseTurnView(text: condensed, fontSizePt: 15)
            } else {
                Markdown(condensed)
                    .markdownTheme(.meekerCompact)
                    .lineLimit(5)
            }

            let webCount = item.sources?.count ?? 0
            let userCount = item.userSourceCount ?? 0
            if webCount > 0 || userCount > 0 {
                HStack(spacing: 8) {
                    if webCount > 0 {
                        Label("\(webCount) web \(webCount == 1 ? "source" : "sources")", systemImage: "globe")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    if userCount > 0 {
                        Label("\(userCount) user \(userCount == 1 ? "source" : "sources")", systemImage: "doc.text")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Task & Calendar Event Card Layout

    @ViewBuilder
    private var standardCardContent: some View {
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
    }

    @ViewBuilder
    private var leadingControl: some View {
        if item.kind == .task {
            Button(action: onToggleComplete) {
                Image(systemName: item.status == .completed ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(item.status == .completed ? MeekerTheme.sage : accentColor)
                    .padding(.top, 9)
                    .frame(width: 44, height: 44, alignment: .top)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(-8)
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
    private var statusPill: some View {
        if isActionInFlight && !item.isAnyBackgroundJobActive {
            HStack(spacing: 4) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(MeekerTheme.cobalt)
                Text("Saving")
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
                PillBadge("Done", systemImage: "checkmark.circle.fill", color: MeekerTheme.sage)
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
        MeekerFlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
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
                } else if effectiveRequestedArtifact == .tutorial && !item.hasCompletedTutorial && !item.isGeneratingTutorial {
                    PillBadge("Tutorial", systemImage: "graduationcap.fill", color: TutorialStudioPalette.teal)
                } else if effectiveRequestedArtifact == .studyDeck && !item.hasCompletedStudyDeck && !item.isGeneratingStudyDeck {
                    PillBadge("Study Deck", systemImage: "rectangle.on.rectangle.angled", color: Self.studyDeckIndigo)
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
            if effectiveRequestedArtifact == .tutorial {
                return item.status == .failed ? "Retry Tutorial" : "Build Tutorial"
            }
            if effectiveRequestedArtifact == .studyDeck {
                return item.status == .failed ? "Retry Study Deck" : "Build Study Deck"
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
        case .tutorial: return "graduationcap.fill"
        case .studyDeck: return "rectangle.on.rectangle.angled"
        case .interactiveExplainer: return "slider.horizontal.below.square.and.square.filled"
        case .knowledgeMap: return "point.3.connected.trianglepath.dotted"
        case .practiceExam: return "timer.square"
        case .decisionMatrix: return "scale.3d"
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
        case .tutorial: return TutorialStudioPalette.teal
        case .studyDeck: return Self.studyDeckIndigo
        case .interactiveExplainer: return InteractiveExplainerPalette.accent
        case .knowledgeMap: return KnowledgeMapPalette.accent
        case .practiceExam: return PracticeExamPalette.accent
        case .decisionMatrix: return DecisionMatrixPalette.accent
        default: return accentColor
        }
    }

    private var primaryApproveForeground: Color {
        guard item.kind == .searchQuery else { return MeekerTheme.onAccent }
        switch effectiveRequestedArtifact {
        case .slides, .sheet:
            return MeekerTheme.onAccent
        case .infographic:
            return WCAGColorContrast.prefersDarkForeground(on: Self.infographicIndigoRGB) ? .black : .white
        case .video:
            return WCAGColorContrast.prefersDarkForeground(on: Self.videoRoseRGB) ? .black : .white
        case .tutorial:
            return WCAGColorContrast.prefersDarkForeground(on: Self.tutorialTealRGB) ? .black : .white
        case .studyDeck:
            return WCAGColorContrast.prefersDarkForeground(on: Self.studyDeckIndigoRGB) ? .black : .white
        case .interactiveExplainer:
            return .white
        case .knowledgeMap:
            return .white
        case .practiceExam:
            return .white
        case .decisionMatrix:
            return .white
        default:
            return MeekerTheme.onAccent
        }
    }

    @ViewBuilder
    private var actionButtonsRow: some View {
        HStack(spacing: 8) {
            if isActionInFlight && !item.isAnyBackgroundJobActive {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(primaryApproveForeground)
                    Text(item.kind == .searchQuery ? "Starting…" : "Working…")
                }
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(primaryApproveTint, in: Capsule())
                .foregroundStyle(primaryApproveForeground)
            } else if (item.status == .pending || item.status == .undone || item.status == .failed)
                && !item.isAnyBackgroundJobActive {
                Button(action: onApprove) {
                    Label(primaryApproveLabel, systemImage: primaryApproveIcon)
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(primaryApproveTint, in: Capsule())
                        .foregroundStyle(primaryApproveForeground)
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

            if item.kind == .searchQuery && hasAnsweredContent {
                Button {
                    guard !isExportingQuickPDF else { return }
                    isExportingQuickPDF = true
                    Task {
                        defer { isExportingQuickPDF = false }
                        let url: URL?
                        if let appModel {
                            url = await appModel.exportQuickPDFForActionItem(item)
                        } else {
                            url = try? await ResearchPDFExporter.exportPDF(for: item, style: .editorial)
                        }
                        if let url {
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
                    .padding(.vertical, 6)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                    .foregroundStyle(.secondary)
                }
                .disabled(isExportingQuickPDF)
                .buttonStyle(.plain)
                .accessibilityLabel("Export \(item.title) as PDF")
            }

            Button(action: onEdit) {
                Image(systemName: "pencil")
                    .font(.caption.weight(.semibold))
                    .frame(width: 30, height: 30)
                    .background(Color.primary.opacity(0.06), in: Circle())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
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
                if item.kind == .searchQuery {
                    Button {
                        openWorkspace(.defaultTab)
                    } label: {
                        Label("Open Project Workspace", systemImage: "rectangle.grid.1x2")
                    }
                    Button {
                        openWorkspace(.chooseFormat)
                    } label: {
                        Label("Create Deliverable", systemImage: "plus.circle")
                    }
                    Divider()
                }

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
                    .frame(width: 30, height: 30)
                    .background(Color.primary.opacity(0.06), in: Circle())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("More actions for \(item.title)")
        }
        .padding(.top, 2)
    }
}

// MARK: - Compact Decomposed Research Subviews (Keep arm64 Release Stack Tiny)

private struct ResearchOriginKickerRow: View {
    let originLabel: String
    let isUserSourcesOnly: Bool
    let showsOpenChevron: Bool
    let trailingBadge: (text: String, icon: String?, color: Color, isLoading: Bool)?

    private var kickerColor: Color {
        if isUserSourcesOnly {
            return MeekerTheme.cobalt
        }
        if originLabel.hasPrefix("RESEARCH +") {
            return MeekerTheme.sage
        }
        return MeekerTheme.amber
    }

    private var kickerIcon: String {
        if isUserSourcesOnly {
            return "doc.text.magnifyingglass"
        }
        if originLabel.hasPrefix("RESEARCH +") {
            return "sparkles"
        }
        return "globe"
    }

    var body: some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: kickerIcon)
                    .font(.caption2.weight(.bold))
                Text(originLabel)
                    .font(.caption2.weight(.bold))
                    .tracking(0.75)
                    .lineLimit(1)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(kickerColor.opacity(0.12), in: Capsule())
            .foregroundStyle(kickerColor)

            Spacer(minLength: 4)

            if let badge = trailingBadge {
                HStack(spacing: 4) {
                    if badge.isLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .tint(badge.color)
                    } else if let icon = badge.icon {
                        Image(systemName: icon)
                            .font(.caption2.weight(.bold))
                    }
                    Text(badge.text)
                }
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(badge.color.opacity(0.14), in: Capsule())
                .foregroundStyle(badge.color)
            }

            if showsOpenChevron {
                HStack(spacing: 2) {
                    Text("Open")
                        .font(.caption2.weight(.semibold))
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.bold))
                }
                .foregroundStyle(MeekerTheme.amber)
            }
        }
    }
}

private struct ResearchLiveProgressBannerView: View {
    let banner: ResearchJobBannerInfo
    let onTap: () -> Void

    private var tint: Color {
        switch banner.kind {
        case .webResearch, .whitePaper, .enrichResearch:
            return MeekerTheme.cobalt
        case .slides:
            return MeekerTheme.slidesGold
        case .sheet:
            return MeekerTheme.sheetsGreen
        case .infographic:
            return Color(red: 0.42, green: 0.30, blue: 0.84)
        case .video:
            return Color(red: 0.78, green: 0.22, blue: 0.44)
        case .parallaxStory:
            return Color(red: 0.44, green: 0.30, blue: 0.86)
        case .tutorial:
            return TutorialStudioPalette.teal
        case .studyDeck:
            return Color(red: 0.39, green: 0.40, blue: 0.95)
        case .interactiveExplainer:
            return InteractiveExplainerPalette.accent
        case .knowledgeMap:
            return KnowledgeMapPalette.accent
        case .practiceExam:
            return PracticeExamPalette.accent
        case .decisionMatrix:
            return DecisionMatrixPalette.accent
        case .audio:
            return MeekerTheme.sage
        }
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                    .tint(tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(banner.stage)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Text(banner.subtitle)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if let pct = banner.progress {
                    Text("\(pct)%")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(tint)
                }
            }
            .padding(11)
            .background(tint.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(tint.opacity(0.28), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

private struct DeliverableQuickLaunchStrip: View {
    let projectTitle: String
    let artifacts: [UnifiedArtifactDescriptor]
    let onTapArtifact: (UnifiedArtifactDescriptor) -> Void
    let onTapMore: () -> Void
    let onTapCreate: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 7) {
                ForEach(Array(artifacts.prefix(6))) { artifact in
                    DeliverableQuickLaunchPill(artifact: artifact) {
                        onTapArtifact(artifact)
                    }
                }

                if artifacts.count > 6 {
                    Button(action: onTapMore) {
                        Text("+\(artifacts.count - 6) more")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("View all \(artifacts.count) deliverables for \(projectTitle)")
                }

                Button(action: onTapCreate) {
                    HStack(spacing: 4) {
                        Image(systemName: "plus")
                            .font(.caption2.weight(.bold))
                        Text("Create")
                    }
                    .font(.caption2.weight(.bold))
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(MeekerTheme.amber.opacity(0.08), in: Capsule())
                    .foregroundStyle(MeekerTheme.amber)
                    .overlay(
                        Capsule()
                            .stroke(
                                MeekerTheme.amber.opacity(0.55),
                                style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                            )
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Create new deliverable for \(projectTitle)")
            }
            .padding(.vertical, 1)
        }
    }
}

private struct DeliverableQuickLaunchPill: View {
    let artifact: UnifiedArtifactDescriptor
    let onTap: () -> Void

    private var tint: Color {
        switch artifact.kind {
        case .whitePaper: return MeekerTheme.amber
        case .tutorial: return TutorialStudioPalette.teal
        case .studyDeck: return Color(red: 0.39, green: 0.40, blue: 0.95)
        case .interactiveExplainer: return InteractiveExplainerPalette.accent
        case .knowledgeMap: return KnowledgeMapPalette.accent
        case .practiceExam: return PracticeExamPalette.accent
        case .decisionMatrix: return DecisionMatrixPalette.accent
        case .video: return Color(red: 0.78, green: 0.22, blue: 0.44)
        case .parallaxStory: return Color(red: 0.44, green: 0.30, blue: 0.86)
        case .audio: return MeekerTheme.sage
        case .infographic: return Color(red: 0.42, green: 0.30, blue: 0.84)
        case .slides: return MeekerTheme.slidesGold
        case .googleDoc: return MeekerTheme.cobalt
        case .googleSheet: return MeekerTheme.sheetsGreen
        }
    }

    private var conciseBadge: String? {
        let raw = artifact.badge.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if raw.caseInsensitiveCompare(artifact.kind.shortLabel) == .orderedSame {
            return nil
        }
        let lower = raw.lowercased()
        if lower == "executive brief" { return "Brief" }
        if lower == "comprehensive" { return "Full" }
        if lower.hasSuffix(" slides") {
            return raw.replacingOccurrences(of: " slides", with: " sl", options: .caseInsensitive)
        }
        if lower.hasSuffix(" slide") {
            return raw.replacingOccurrences(of: " slide", with: " sl", options: .caseInsensitive)
        }
        if lower.hasSuffix(" scenes") {
            return raw.replacingOccurrences(of: " scenes", with: " sc", options: .caseInsensitive)
        }
        if lower.hasSuffix(" scene") {
            return raw.replacingOccurrences(of: " scene", with: " sc", options: .caseInsensitive)
        }
        return raw
    }

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 4) {
                Image(systemName: artifact.kind.iconName)
                    .font(.caption2.weight(.semibold))
                Text(artifact.kind.shortLabel)
                    .lineLimit(1)
                if let badge = conciseBadge {
                    Text("· \(badge)")
                        .lineLimit(1)
                        .opacity(0.85)
                }
            }
            .font(.caption2.weight(.semibold))
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(tint.opacity(0.13), in: Capsule())
            .foregroundStyle(tint)
            .overlay(
                Capsule()
                    .stroke(tint.opacity(0.28), lineWidth: 0.75)
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Open \(artifact.kind.displayName) \(artifact.title)")
    }
}
