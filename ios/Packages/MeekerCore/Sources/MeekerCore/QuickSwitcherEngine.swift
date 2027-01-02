import Foundation

public enum QuickSwitcherCategory: String, Equatable, Hashable, Sendable {
    case command
    case project
    case artifact
    case session

    public var sectionTitle: String {
        switch self {
        case .command: return "Quick Commands"
        case .project: return "Projects"
        case .artifact: return "Studio Artifacts"
        case .session: return "Recent Captures"
        }
    }
}

public enum QuickSwitcherDestination: Equatable, Hashable, Sendable {
    case command(AppleCommandRoute)
    case syncNow
    case project(itemId: String, openArtifactsTab: Bool)
    case session(sessionId: String)
}

public struct QuickSwitcherItem: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public let category: QuickSwitcherCategory
    public let title: String
    public let subtitle: String
    public let iconName: String
    public let badge: String?
    public let shortcutHint: String?
    public let destination: QuickSwitcherDestination

    public init(
        id: String,
        category: QuickSwitcherCategory,
        title: String,
        subtitle: String,
        iconName: String,
        badge: String? = nil,
        shortcutHint: String? = nil,
        destination: QuickSwitcherDestination
    ) {
        self.id = id
        self.category = category
        self.title = title
        self.subtitle = subtitle
        self.iconName = iconName
        self.badge = badge
        self.shortcutHint = shortcutHint
        self.destination = destination
    }
}

/// Identifies which top-level surface currently owns modal presentation when ⌘K is invoked.
public enum QuickSwitcherPresenter: Equatable, Hashable, Sendable {
    case root
    case settings
    case project(itemId: String)

    /// Resolves the active presenter from root-level modal presentation flags.
    public static func active(
        showingSettings: Bool,
        presentedProjectId: String?
    ) -> QuickSwitcherPresenter {
        if showingSettings {
            return .settings
        }
        if let projectId = presentedProjectId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !projectId.isEmpty {
            return .project(itemId: projectId)
        }
        return .root
    }
}

/// Deterministic post-selection handoff plan for the ⌘K Quick Switcher.
public enum QuickSwitcherPresentationPlan: Equatable, Hashable, Sendable {
    /// Dismiss Quick Switcher without mutating the underlying presenter or launching a follow-up.
    case dismissOnly
    /// Dismiss Quick Switcher, then execute `destination` inside Quick Switcher's `onDismiss`
    /// callback while keeping the underlying presenter intact.
    case deferUntilDismiss(QuickSwitcherDestination)
    /// Dismiss Quick Switcher, then in its `onDismiss` callback dismiss the active presenter
    /// (Settings or Project) and execute `destination` inside that presenter's `onDismiss` callback.
    case dismissPresenterThenRun(QuickSwitcherDestination)

    /// Resolves the transition plan for activating `destination` from `activePresenter`.
    public static func resolve(
        destination: QuickSwitcherDestination,
        activePresenter: QuickSwitcherPresenter
    ) -> QuickSwitcherPresentationPlan {
        if case .command(.openQuickSwitcher) = destination {
            return .dismissOnly
        }

        switch activePresenter {
        case .root:
            return .deferUntilDismiss(destination)

        case .settings:
            switch destination {
            case .command(.openSettings):
                return .dismissOnly
            case .syncNow:
                return .deferUntilDismiss(destination)
            case .command(let route) where !route.clearsPresentedContext:
                return .deferUntilDismiss(destination)
            case .command, .project, .session:
                return .dismissPresenterThenRun(destination)
            }

        case .project(let currentItemId):
            switch destination {
            case .project(let targetId, let openArtifactsTab)
                where targetId == currentItemId && !openArtifactsTab:
                return .dismissOnly
            case .syncNow:
                return .deferUntilDismiss(destination)
            case .command(let route) where !route.clearsPresentedContext:
                return .deferUntilDismiss(destination)
            case .command, .project, .session:
                return .dismissPresenterThenRun(destination)
            }
        }
    }
}

/// Pure, fast, deterministic ranking engine for the ⌘K Global Quick Switcher / Command Palette.
public enum QuickSwitcherEngine: Sendable {
    /// Clamps a selection index into `0 ..< count`, returning `0` when `count <= 0`.
    public static func clampedIndex(_ index: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        return min(max(0, index), count - 1)
    }

    /// Advances a selection index by `delta` with wrap-around after clamping `current`
    /// into the live `0 ..< count` range so dynamic result shrinkage wraps predictably.
    public static func steppedIndex(current: Int, delta: Int, count: Int) -> Int {
        guard count > 0 else { return 0 }
        let base = clampedIndex(current, count: count)
        let remainder = (base + delta) % count
        return remainder >= 0 ? remainder : remainder + count
    }

    public static func search(
        query rawQuery: String,
        actionItems: [ActionItem],
        reportsById: [String: WhitePaperReport],
        sessions: [MeekerSession],
        hasActiveFocus: Bool = false,
        limit: Int = 24
    ) -> [QuickSwitcherItem] {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let projects = actionItems
            .filter { $0.kind == .searchQuery && $0.status != .dismissed && $0.status != .undone }
            .sorted { $0.updatedAt > $1.updatedAt }

        let activeSessions = sessions
            .filter { !$0.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.updatedAt > $1.updatedAt }

        let commands = builtInCommands(hasActiveFocus: hasActiveFocus)

        if query.isEmpty {
            var defaults: [QuickSwitcherItem] = []
            defaults.append(contentsOf: projects.prefix(8).map { projectItem(for: $0, reportsById: reportsById) })
            defaults.append(contentsOf: commands.prefix(8))
            defaults.append(contentsOf: activeSessions.prefix(4).map(sessionItem(for:)))
            return Array(defaults.prefix(limit))
        }

        let tokens = tokenize(query)
        guard !tokens.isEmpty else { return [] }

        var scored: [ScoredCandidate] = []

        for cmd in commands {
            if let s = matchScore(tokens: tokens, primary: cmd.title, secondary: "\(cmd.subtitle) \(cmd.shortcutHint ?? "")") {
                scored.append(ScoredCandidate(item: cmd, score: s + 20, tieBreak: .command(title: cmd.title)))
            }
        }

        for project in projects {
            let item = projectItem(for: project, reportsById: reportsById)
            let secondary = [
                project.collectionName,
                project.tags?.joined(separator: " "),
                project.condensedAnswer,
                item.subtitle,
            ]
            .compactMap { $0 }
            .joined(separator: " ")

            if let s = matchScore(tokens: tokens, primary: item.title, secondary: secondary) {
                scored.append(ScoredCandidate(item: item, score: s + 35, tieBreak: .project(updatedAt: project.updatedAt)))
            }

            // Index completed / active Studio artifacts inside each project so queries like
            // "slides Q4" or "exam chem" or "decision matrix" jump directly to that project's Artifacts tab.
            let artifactHints = studioArtifactDescriptors(for: project, reportsById: reportsById)
            for art in artifactHints {
                let artItem = QuickSwitcherItem(
                    id: "art:\(project.id):\(art.key)",
                    category: .artifact,
                    title: "\(art.label) — \(project.title)",
                    subtitle: art.statusLabel,
                    iconName: art.iconName,
                    badge: art.badge,
                    shortcutHint: nil,
                    destination: .project(itemId: project.id, openArtifactsTab: true)
                )
                if let s = matchScore(
                    tokens: tokens,
                    primary: "\(art.label) \(project.title)",
                    secondary: "\(art.keywords) \(project.collectionName ?? "")"
                ) {
                    scored.append(ScoredCandidate(item: artItem, score: s + 15, tieBreak: .artifact(updatedAt: project.updatedAt)))
                }
            }
        }

        for sess in activeSessions.prefix(40) {
            let item = sessionItem(for: sess)
            if let s = matchScore(tokens: tokens, primary: item.title, secondary: sess.memoryTranscript) {
                scored.append(ScoredCandidate(item: item, score: s, tieBreak: .session(updatedAt: sess.updatedAt)))
            }
        }

        scored.sort(by: ScoredCandidate.precedes)

        return Array(scored.prefix(limit).map(\.item))
    }

    // MARK: - Private Builders & Scoring

    private enum TieBreakKey: Sendable {
        case command(title: String)
        case project(updatedAt: String)
        case artifact(updatedAt: String)
        case session(updatedAt: String)

        var categoryRank: Int {
            switch self {
            case .command: return 0
            case .project: return 1
            case .artifact: return 2
            case .session: return 3
            }
        }
    }

    private struct ScoredCandidate: Sendable {
        let item: QuickSwitcherItem
        let score: Int
        let tieBreak: TieBreakKey

        static func precedes(_ lhs: ScoredCandidate, _ rhs: ScoredCandidate) -> Bool {
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            let lhsRank = lhs.tieBreak.categoryRank
            let rhsRank = rhs.tieBreak.categoryRank
            if lhsRank != rhsRank {
                return lhsRank < rhsRank
            }
            switch (lhs.tieBreak, rhs.tieBreak) {
            case (.command(let lhsTitle), .command(let rhsTitle)):
                let lhsLower = lhsTitle.lowercased()
                let rhsLower = rhsTitle.lowercased()
                if lhsLower != rhsLower {
                    return lhsLower < rhsLower
                }
                if lhsTitle != rhsTitle {
                    return lhsTitle < rhsTitle
                }
            case (.project(let lhsUpdatedAt), .project(let rhsUpdatedAt)),
                 (.artifact(let lhsUpdatedAt), .artifact(let rhsUpdatedAt)),
                 (.session(let lhsUpdatedAt), .session(let rhsUpdatedAt)):
                if lhsUpdatedAt != rhsUpdatedAt {
                    return lhsUpdatedAt > rhsUpdatedAt
                }
            default:
                break
            }
            return lhs.item.id < rhs.item.id
        }
    }

    private static func builtInCommands(hasActiveFocus: Bool) -> [QuickSwitcherItem] {
        var list: [QuickSwitcherItem] = [
            QuickSwitcherItem(
                id: "cmd:newCapture",
                category: .command,
                title: "New Capture",
                subtitle: "Start a fresh voice, text, or PDF capture session",
                iconName: "square.and.pencil",
                shortcutHint: "⌘N",
                destination: .command(.newCaptureSession)
            ),
            QuickSwitcherItem(
                id: "cmd:liveCompanion",
                category: .command,
                title: "Talk Live",
                subtitle: "Open real-time Gemini Live voice & camera companion",
                iconName: "waveform.circle.fill",
                shortcutHint: "⇧⌘L",
                destination: .command(.openLiveCompanion)
            ),
            QuickSwitcherItem(
                id: "cmd:meetingMode",
                category: .command,
                title: "Start Meeting Mode",
                subtitle: "Record & summarize a live meeting into tasks and briefs",
                iconName: "person.2.wave.2.fill",
                shortcutHint: "⇧⌘M",
                destination: .command(.openMeetingMode)
            ),
            QuickSwitcherItem(
                id: "cmd:snapTutor",
                category: .command,
                title: "Snap & Tutor",
                subtitle: "Scan a problem or worksheet straight into Tutorial Studio",
                iconName: "doc.viewfinder.fill",
                destination: .command(.openSnapTutor)
            ),
            QuickSwitcherItem(
                id: "cmd:today",
                category: .command,
                title: "Go to Today",
                subtitle: "Daily briefing, schedule, reminders & due study decks",
                iconName: "calendar",
                shortcutHint: "⌘2",
                destination: .command(.openToday)
            ),
            QuickSwitcherItem(
                id: "cmd:projects",
                category: .command,
                title: "Go to Projects",
                subtitle: "Browse all research projects & Studio artifacts",
                iconName: "folder.fill",
                shortcutHint: "⌘3",
                destination: .command(.openProjects)
            ),
            QuickSwitcherItem(
                id: "cmd:memory",
                category: .command,
                title: "Search Memory",
                subtitle: "Search past transcripts, notes, and saved knowledge",
                iconName: "magnifyingglass",
                shortcutHint: "⌘F",
                destination: .command(.searchMemory)
            ),
            QuickSwitcherItem(
                id: "cmd:sync",
                category: .command,
                title: "Sync Now",
                subtitle: "Refresh projects, studios, and tasks from Meeker Cloud",
                iconName: "arrow.triangle.2.circlepath",
                destination: .syncNow
            ),
            QuickSwitcherItem(
                id: "cmd:settings",
                category: .command,
                title: "Open Settings",
                subtitle: "Account, Brand Kit, Cloud connection & preferences",
                iconName: "gearshape.fill",
                shortcutHint: "⌘,",
                destination: .command(.openSettings)
            ),
        ]
        if hasActiveFocus {
            list.insert(
                QuickSwitcherItem(
                    id: "cmd:focus",
                    category: .command,
                    title: "Pause or Resume Focus",
                    subtitle: "Toggle the active Focus timer",
                    iconName: "timer",
                    shortcutHint: "⇧⌘F",
                    destination: .command(.toggleFocusTimer)
                ),
                at: 2
            )
        }
        return list
    }

    private static func projectItem(
        for item: ActionItem,
        reportsById: [String: WhitePaperReport]
    ) -> QuickSwitcherItem {
        let report = item.whitePaperId.flatMap { reportsById[$0] }
        let artifacts = studioArtifactDescriptors(for: item, reportsById: reportsById)
        let runningCount = artifacts.filter(\.isRunning).count
        let readyCount = artifacts.filter { !$0.isRunning }.count

        let badge: String?
        if runningCount > 0 {
            badge = "\(runningCount) running"
        } else if readyCount > 0 {
            badge = "\(readyCount) \(readyCount == 1 ? "artifact" : "artifacts")"
        } else {
            badge = nil
        }

        let subtitleParts = [
            item.collectionName,
            report?.subtitle,
            item.condensedAnswer,
        ]
        .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }

        return QuickSwitcherItem(
            id: "proj:\(item.id)",
            category: .project,
            title: item.title,
            subtitle: subtitleParts.first ?? "Research project",
            iconName: runningCount > 0 ? "sparkles" : "folder.fill",
            badge: badge,
            shortcutHint: nil,
            destination: .project(itemId: item.id, openArtifactsTab: false)
        )
    }

    private static func sessionItem(for session: MeekerSession) -> QuickSwitcherItem {
        let cleanTitle = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let preview = session.memoryTranscript
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return QuickSwitcherItem(
            id: "sess:\(session.id)",
            category: .session,
            title: cleanTitle.isEmpty ? "Capture session" : cleanTitle,
            subtitle: preview.isEmpty ? String(session.updatedAt.prefix(10)) : String(preview.prefix(90)),
            iconName: "bubble.left.and.bubble.right",
            badge: nil,
            shortcutHint: nil,
            destination: .session(sessionId: session.id)
        )
    }

    private struct StudioArtifactHint {
        let key: String
        let label: String
        let keywords: String
        let iconName: String
        let statusLabel: String
        let badge: String?
        let isRunning: Bool
    }

    private static func studioArtifactDescriptors(
        for item: ActionItem,
        reportsById: [String: WhitePaperReport]
    ) -> [StudioArtifactHint] {
        let r = item.whitePaperId.flatMap { reportsById[$0] }
        var out: [StudioArtifactHint] = []

        func add(
            _ key: String,
            _ label: String,
            _ keywords: String,
            _ icon: String,
            ready: Bool,
            running: Bool
        ) {
            guard ready || running else { return }
            out.append(StudioArtifactHint(
                key: key,
                label: label,
                keywords: keywords,
                iconName: icon,
                statusLabel: running ? "Generating now…" : "Ready in Artifacts",
                badge: running ? "Running" : nil,
                isRunning: running
            ))
        }

        add("slides", "Slides Deck", "slides presentation pitch keynote pptx", "rectangle.on.rectangle.angled",
            ready: item.hasCompletedGoogleSlides || (r?.hasCompletedGoogleSlides == true),
            running: item.isGeneratingGoogleSlides || (r?.isGeneratingGoogleSlides == true))
        add("whitepaper", "White Paper", "white paper report research brief", "doc.richtext",
            ready: item.hasCompletedWhitePaper || (r?.status == .completed),
            running: item.isWhitePaperGenerating || (r?.status.isInProgress == true))
        let googleDocVariants = r?.resolvedGoogleDocVariants ?? []
        var googleDocKeywordParts = ["document doc google doc docx"]
        var seenDocKeywords: Set<String> = []
        for variant in googleDocVariants {
            let template = variant.parsedTemplateKind
            for phrase in [template.displayName, template.shortName] {
                let normalized = phrase.lowercased()
                if seenDocKeywords.insert(normalized).inserted {
                    googleDocKeywordParts.append(phrase)
                }
            }
        }
        add("googleDoc", "Document", googleDocKeywordParts.joined(separator: " "), "doc.text.fill",
            ready: item.hasCompletedGoogleDoc || !googleDocVariants.isEmpty,
            running: false)
        add("sheet", "Data Sheet", "spreadsheet sheet workbook excel table", "tablecells",
            ready: item.hasCompletedGoogleSheet || (r?.hasCompletedGoogleSheet == true),
            running: item.isGeneratingGoogleSheet || (r?.isGeneratingGoogleSheet == true))
        add("infographic", "Infographic", "infographic poster visual chart", "photo.artframe",
            ready: item.hasCompletedInfographic || (r?.hasCompletedInfographic == true),
            running: item.isGeneratingInfographic || (r?.isGeneratingInfographic == true))
        add("video", "Video Overview", "video film cinematic mp4", "film",
            ready: item.hasCompletedVideo || (r?.hasCompletedVideo == true),
            running: item.isGeneratingVideo || (r?.isGeneratingVideo == true))
        add("audio", "Audio & Podcast", "podcast audio audiobook listen", "headphones",
            ready: item.hasCompletedFullAudio || (r?.hasCompletedFullAudio == true),
            running: item.isGeneratingFullAudio || (r?.isGeneratingFullAudio == true))
        add("tutorial", "Tutorial Guide", "tutorial study guide walkthrough", "graduationcap.fill",
            ready: item.hasCompletedTutorial || (r?.hasTutorial == true),
            running: item.isGeneratingTutorial || (r?.isTutorialRunning == true))
        add("studyDeck", "Study Deck", "flashcards study deck spaced repetition", "rectangle.stack.fill",
            ready: item.hasCompletedStudyDeck || (r?.hasStudyDeck == true),
            running: item.isGeneratingStudyDeck || (r?.isStudyDeckRunning == true))
        add("explainer", "Interactive Explainer", "explainer simulator model calculator", "slider.horizontal.below.square.and.square.filled",
            ready: item.hasCompletedInteractiveExplainer || (r?.hasInteractiveExplainer == true),
            running: item.isGeneratingInteractiveExplainer || (r?.isInteractiveExplainerRunning == true))
        add("knowledgeMap", "Knowledge Map", "knowledge map concept graph prerequisite", "point.3.connected.trianglepath.dotted",
            ready: item.hasCompletedKnowledgeMap || (r?.hasKnowledgeMap == true),
            running: item.isGeneratingKnowledgeMap || (r?.isKnowledgeMapRunning == true))
        add("practiceExam", "Practice Exam", "practice exam test quiz midterm", "checklist.checked",
            ready: item.hasCompletedPracticeExam || (r?.hasPracticeExam == true),
            running: item.isGeneratingPracticeExam || (r?.isPracticeExamRunning == true))
        add("decisionMatrix", "Decision Matrix", "decision matrix tradeoff comparison scorecard", "scale.3d",
            ready: item.hasCompletedDecisionMatrix || (r?.hasDecisionMatrix == true),
            running: item.isGeneratingDecisionMatrix || (r?.isDecisionMatrixRunning == true))
        add("parallax", "Parallax Story", "parallax 2.5d story scroll", "sparkles.rectangle.stack",
            ready: item.hasCompletedParallaxStory || (r?.hasParallaxStory == true),
            running: item.isGeneratingParallaxStory || (r?.isParallaxStoryRunning == true))

        return out
    }

    private static func tokenize(_ text: String) -> [String] {
        text.lowercased()
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { !$0.isEmpty }
    }

    private static func matchScore(tokens: [String], primary: String, secondary: String) -> Int? {
        let p = primary.lowercased()
        let s = secondary.lowercased()
        let combined = p + " " + s
        var total = 0

        for tok in tokens {
            if p == tok {
                total += 120
            } else if p.hasPrefix(tok) {
                total += 90
            } else if p.contains(" \(tok)") || p.contains("-\(tok)") {
                total += 75
            } else if p.contains(tok) {
                total += 60
            } else if s.contains(tok) {
                total += 30
            } else if tok.count >= 2 && isSubsequence(tok, in: p) {
                total += 22
            } else if tok.count >= 3 && isSubsequence(tok, in: combined) {
                total += 10
            } else {
                return nil
            }
        }
        return total
    }

    private static func isSubsequence(_ needle: String, in haystack: String) -> Bool {
        var idx = haystack.startIndex
        for ch in needle {
            guard let found = haystack[idx...].firstIndex(of: ch) else { return false }
            idx = haystack.index(after: found)
        }
        return true
    }
}
