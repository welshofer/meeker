import EventKit
import Foundation
import MeekerCore
import Observation
import UIKit
import WebKit
import WidgetKit

private final class MediaDiskGenerationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var generation: UInt64 = 0

    func current() -> UInt64 {
        lock.withLock { generation }
    }

    @discardableResult
    func advance() -> UInt64 {
        lock.withLock {
            generation &+= 1
            return generation
        }
    }
}

/// Thread-safe one-shot box for a `UIBackgroundTaskIdentifier` so the UIKit
/// expiration handler can call `UIApplication.shared.endBackgroundTask`
/// synchronously before returning without double-ending or colliding with a
/// replacement task stored under the same key.
private final class ManagedBackgroundTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var taskId: UIBackgroundTaskIdentifier = .invalid
    private var expiredBeforeSet = false

    func store(_ id: UIBackgroundTaskIdentifier) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if expiredBeforeSet {
            taskId = .invalid
            return false
        }
        taskId = id
        return true
    }

    func takeForExpiration() -> UIBackgroundTaskIdentifier {
        lock.lock()
        defer { lock.unlock() }
        let id = taskId
        taskId = .invalid
        if id == .invalid {
            expiredBeforeSet = true
        }
        return id
    }

    func take() -> UIBackgroundTaskIdentifier {
        lock.lock()
        defer { lock.unlock() }
        let id = taskId
        taskId = .invalid
        return id
    }
}

/// Thread-safe monotonic tracker of the latest `SharedStore.PersistedState.stateVersion`
/// written or loaded by this process. Updated synchronously on `persistQueue` right after
/// every write so back-to-back async persists never mistake their own preceding write for
/// an out-of-process WidgetKit/Siri edit.
private final class PersistVersionTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var version: Int = 0

    func latest(atLeast floor: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return max(version, floor)
    }

    func advance(to newVersion: Int) {
        lock.lock()
        if newVersion > version {
            version = newVersion
        }
        lock.unlock()
    }

    func reset(to newVersion: Int) {
        lock.lock()
        version = newVersion
        lock.unlock()
    }
}

/// Ref-counted UIKit background-execution assertion guarding all App Group `flock` I/O
/// queued on `persistQueue` so iOS RunningBoard never suspends the app mid-lock (`0xDEAD10CC`).
private final class PersistQueueBackgroundAssertion: @unchecked Sendable {
    private let lock = NSLock()
    private var activeCount = 0
    private var currentBox: ManagedBackgroundTaskBox?

    @MainActor
    func acquire() {
        let needsStart: Bool = lock.withLock {
            activeCount += 1
            return currentBox == nil
        }
        guard needsStart else { return }

        let box = ManagedBackgroundTaskBox()
        let id = UIApplication.shared.beginBackgroundTask(withName: "meeker.persist") { [weak self] in
            let expiredId = box.takeForExpiration()
            self?.clearBoxIfMatching(box)
            if expiredId != .invalid {
                UIApplication.shared.endBackgroundTask(expiredId)
            }
        }
        guard id != .invalid else { return }
        guard box.store(id) else {
            UIApplication.shared.endBackgroundTask(id)
            return
        }

        let shouldEndImmediately: Bool = lock.withLock {
            guard activeCount > 0, currentBox == nil else { return true }
            currentBox = box
            return false
        }
        if shouldEndImmediately {
            let taken = box.take()
            if taken != .invalid {
                UIApplication.shared.endBackgroundTask(taken)
            }
        }
    }

    func release() {
        let boxToEnd: ManagedBackgroundTaskBox? = lock.withLock {
            activeCount = max(0, activeCount - 1)
            guard activeCount == 0 else { return nil }
            let box = currentBox
            currentBox = nil
            return box
        }
        guard let boxToEnd else { return }
        let id = boxToEnd.take()
        guard id != .invalid else { return }
        Task { @MainActor in
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    private func clearBoxIfMatching(_ box: ManagedBackgroundTaskBox) {
        lock.withLock {
            if currentBox === box {
                currentBox = nil
            }
        }
    }
}

enum AppTab: Hashable {
    case capture
    case today
    case memory
    case projects
}

enum ProjectWorkspaceTab: String, CaseIterable, Identifiable, Sendable {
    case brief
    case sources
    case artifacts
    case studio
    var id: String { rawValue }
}

enum ProjectWorkspaceInitialLaunch: Sendable, Hashable {
    case defaultTab
    case chooseFormat
    case tab(ProjectWorkspaceTab)
    case createArtifact(PeerArtifactKind)
    case openArtifact(UnifiedArtifactDescriptor)
}

enum ResearchJobBannerKind: Sendable, Equatable {
    case webResearch
    case whitePaper
    case enrichResearch
    case slides
    case sheet
    case infographic
    case video
    case parallaxStory
    case tutorial
    case studyDeck
    case interactiveExplainer
    case knowledgeMap
    case practiceExam
    case decisionMatrix
    case audio
}

struct ResearchJobBannerInfo: Sendable, Equatable {
    let kind: ResearchJobBannerKind
    let stage: String
    let subtitle: String
    let progress: Int?
}

/// Central @Observable state coordinator for the Meeker iOS app.
/// Bridges on-device speech, Cloud Run streaming ADK pipeline, Apple EventKit, Google Workspace,
/// Vertex AI Memory Bank, and App Group state for instant interactive WidgetKit refreshes.
@MainActor
@Observable
final class MeekerAppModel {
    var selectedTab: AppTab = .capture
    var requestedTodayBucket: String?
    var requestedCaptureOverlay: AppleCommandRoute?
    var memorySearchFocusNonce: Int = 0
    var requestedMemorySessionId: String?
    var activeHandoffProjectId: String? { deepLinkedResearchItem?.id ?? requestedProjectID }
    var deepLinkedResearchItem: ActionItem?
    var deepLinkedResearchLaunch: ProjectWorkspaceInitialLaunch = .defaultTab
    let speech = SpeechCaptureEngine()
    @ObservationIgnored let projectChats = ProjectChatStore()

    // Persisted domain state (mirrored in SharedStore App Group)
    var sessions: [MeekerSession] = [] {
        didSet { cachedMemoryTopics = nil }
    }
    var actionItems: [ActionItem] = [] {
        didSet {
            cachedMemoryWaiting = nil
            if let timer = activeFocusSession {
                let account = cloudSettings.userId
                let updated = FocusCheckpoint(timer, accountID: account).restore(accountID: account, actions: actionItems)
                if updated != timer { activeFocusSession = updated }
            }
        }
    }
    var preferences: UserPreferences = UserPreferences()
    var cloudSettings: CloudSettings = CloudSettings() {
        didSet {
            if cloudSettings.userId != oldValue.userId { activeFocusSession = nil }
            if cloudSettings.userId != oldValue.userId || cloudSettings.serverURL != oldValue.serverURL
                || cloudSettings.userEmail != oldValue.userEmail {
                AudioBriefPlayer.shared.stop()
            }
        }
    }
    var dailyBriefing: DailyBriefing?

    // Active brain-dump studio state
    var activeSessionId: String = "sess_\(UUID().uuidString.lowercased())"
    var transcript: String = ""
    var liveSummary: String = ""
    var ideasSummary: String = ""
    var proofResult: ProofResult?
    var busyTranscribingAudio = false
    var pendingRetryAudioURL: URL?
    var busyProof = false
    var busySummary = false
    var busyPlan = false
    var compaction: CompactionMetrics?
    var undoableCapture: CaptureUndoSnapshot?

    // Memory recall & telemetry state
    var memoryQuery = ""
    var memoryAnswer: String?
    var memoryMatches: [MemoryMatch] = []
    var isSearchingMemory = false
    var memoryStats: MemoryStatsResponse?
    var adkEvents: [AdkEventSummary] = []

    // White Paper Studio state (reports & downloaded Nano Banana / SVG assets)
    var whitePaperReports: [String: WhitePaperReport] = [:] {
        didSet {
            guard !isPruningWhitePaperReports else { return }
            if whitePaperReports.isEmpty {
                whitePaperReportOrder.removeAll()
                return
            }
            var touched: Set<String> = []
            for (key, value) in whitePaperReports {
                if oldValue[key] != value {
                    ByteBoundedLRUPolicy.touch(key, in: &whitePaperReportOrder)
                    touched.insert(key)
                }
            }
            whitePaperReportOrder.removeAll { whitePaperReports[$0] == nil }
            if whitePaperReports.count > Self.maxWhitePaperReportMemoryEntries {
                isPruningWhitePaperReports = true
                defer { isPruningWhitePaperReports = false }
                let protected = activeProtectedWhitePaperReportIds(including: touched)
                ByteBoundedLRUPolicy.enforceBudget(
                    storage: &whitePaperReports,
                    order: &whitePaperReportOrder,
                    protectedKeys: protected,
                    maxEntries: Self.maxWhitePaperReportMemoryEntries,
                    maxBytes: Int.max,
                    byteCount: { _ in 0 }
                )
            }
        }
    }
    var whitePaperAssetPayloads: [String: WhitePaperAssetPayload] = [:]
    var whitePaperLoadingAssetKeys: Set<String> = []
    /// Observed cache of rendered Infographic Studio image bytes (PNG/JPEG),
    /// keyed by `infographicCacheKey(reportId:assetId:)` and mirrored by `reportId` for the active variant.
    var infographicImageCache: [String: Data] = [:]
    /// Observed cache of rendered Video Studio poster thumbnail bytes (JPEG/PNG),
    /// keyed by `videoCacheKey(reportId:assetId:)` and mirrored by `reportId` for the active variant.
    var videoThumbnailCache: [String: Data] = [:]
    /// Action IDs with an approval or studio-generation start request currently in flight (instant UI feedback).
    var inFlightActionIds: Set<String> = []
    @ObservationIgnored private var pendingActionWrites: [String: (id: String, task: Task<Void, Never>)] = [:]
    /// Most recently opened peer-artifact IDs (newest first, capped at 16, persisted to UserDefaults).
    private(set) var recentOpenedArtifactIds: [String] = []
    /// Active Spaced-Repetition Study Deck player sheet presentation (opened from Today nudges or Workspace).
    var activeStudyDeckPresentation: StudyDeckPresentation?
    /// Summary of spaced-repetition Study Deck flashcards currently due across all projects/courses.
    var dueStudyDecksSummary: DueStudyDecksSummary = DueStudyDecksSummary()
    /// Active Live Practical Skills Checkoff session pushed over `/ws/live` (`checkoff_progress` events).
    var liveCheckoffSession: LiveCheckoffSession?

    // Native Apple Reminders (EventKit-authoritative live state)
    var appleReminders: [AppleReminderItem] = []
    var appleReminderLists: [AppleReminderList] = []
    var appleRemindersAuthorized: Bool = false

    // Connectivity & feedback
    var cloudReachable = false
    var liveSyncConnected = false
    private(set) var isLiveSyncStreamConnected: Bool = false
    var cloudConfig: CloudConfigResponse?
    var lastHealthLatencyMs: Int?
    var pendingMutations: [PendingCloudMutation] = []
    private(set) var activeFocusSession: FocusSessionState? {
        didSet {
            // Also handle removal by a widget, completion, account changes and restore.
            if oldValue != activeFocusSession {
                FocusLiveActivityManager.shared.reconcile(activeFocusSession)
                refreshFocusAlert()
                if oldValue.map(FocusActivityState.init) != activeFocusSession.map(FocusActivityState.init) {
                    #if !targetEnvironment(macCatalyst)
                    ControlCenter.shared.reloadControls(ofKind: FocusWidgetTimeline.controlKind)
                    #endif
                }
            }
        }
    }
    private(set) var savingFocus = false
    private(set) var focusAlertIssue: String?
    private(set) var requestingFocusAlert = false
    var toastMessage: String?
    var isSavingDrive = false
    var isSigningInWithGoogle = false
    var dismissedGuestSyncBanner = false
    var iCloudIdentityRestored = false

    #if DEBUG
    let isUITest = ProcessInfo.processInfo.arguments.contains("--ui-testing")
    #else
    let isUITest = false
    #endif
    private let store: SharedStore
    private let deviceAgendaStore: DeviceAgendaStore
    private(set) var storageUnavailable = true
    private(set) var storageCorrupt = false
    private let wpCache = WhitePaperAssetCache.shared
    private let persistQueue = DispatchQueue(label: "com.meeker.persist", qos: .userInitiated)
    @ObservationIgnored private let persistVersionTracker = PersistVersionTracker()
    @ObservationIgnored private let persistBackgroundAssertion = PersistQueueBackgroundAssertion()
    @ObservationIgnored private let apiURLSession: URLSession = {
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpMaximumConnectionsPerHost = 8
        cfg.waitsForConnectivity = true
        return URLSession(configuration: cfg)
    }()
    @ObservationIgnored private let sseURLSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.timeoutIntervalForRequest = 300
        cfg.timeoutIntervalForResource = .infinity
        cfg.waitsForConnectivity = true
        return URLSession(configuration: cfg)
    }()
    @ObservationIgnored private let initializedAt = Date()
    private enum PollChannel: String, CaseIterable, Hashable {
        case whitePaper = "meeker-whitepaper"
        case liveResearch = "meeker-live-research"
        case fullAudio = "meeker-full-audio"
        case googleSlides = "meeker-google-slides"
        case googleSheet = "meeker-google-sheet"
        case infographic = "meeker-infographic"
        case video = "meeker-video"
        case parallaxStory = "meeker-pstory"
        case tutorial = "meeker-tutorial"
        case studyDeck = "meeker-studydeck"
        case explainer = "meeker-explainer"
        case knowledgeMap = "meeker-kmap"
        case practiceExam = "meeker-exam"
        case decisionMatrix = "meeker-decision"
        case whitePaperVariant = "meeker-wp-variant"
        case enrichResearch = "meeker-enrich"

        var isReportScoped: Bool { self != .liveResearch }
        func bgKey(for targetId: String) -> String { "\(rawValue)-\(targetId)" }
    }

    private struct PollTaskKey: Hashable {
        let channel: PollChannel
        let targetId: String
    }

    @ObservationIgnored private var pollTasks: [PollTaskKey: Task<Void, Never>] = [:]
    @ObservationIgnored private var pollTokens: [String: UUID] = [:]
    private static let recentOpenedArtifactIdsKey = "meeker.recentOpenedArtifactIds"
    private static let maxRecentOpenedArtifacts = 16
    @ObservationIgnored private var liveSyncStreamTask: Task<Void, Never>?
    @ObservationIgnored private var liveSyncStreamGeneration: Int = 0
    @ObservationIgnored private var lastActionsETag: String?
    @ObservationIgnored private var lastSessionsETag: String?
    @ObservationIgnored private var lastReportsETag: String?
    @ObservationIgnored private var lastPreferencesETag: String?
    private static let maxInfographicMemoryEntries = 12
    private static let maxInfographicMemoryBytes = 24 * 1024 * 1024
    private static let maxVideoThumbnailMemoryEntries = 20
    private static let maxVideoThumbnailMemoryBytes = 12 * 1024 * 1024
    private static let maxWhitePaperAssetPayloadEntries = WhitePaperMemoryBudget.appModelPayloadEntries
    private static let maxWhitePaperAssetPayloadBytes = WhitePaperMemoryBudget.appModelPayloadBytes
    private static let maxWhitePaperReportMemoryEntries = 24
    @ObservationIgnored private var infographicImageCacheOrder: [String] = []
    @ObservationIgnored private var videoThumbnailCacheOrder: [String] = []
    @ObservationIgnored private var whitePaperAssetPayloadOrder: [String] = []
    @ObservationIgnored private var whitePaperReportOrder: [String] = []
    @ObservationIgnored private var isPruningWhitePaperReports = false
    @ObservationIgnored private let parallaxStoryThumbnailCache = BoundedDataCache(
        totalCostLimit: 24 * 1024 * 1024,
        countLimit: 32,
        name: "com.meeker.parallaxstory.thumbnails"
    )
    @ObservationIgnored private let tutorialThumbnailCache = BoundedDataCache(
        totalCostLimit: 12 * 1024 * 1024,
        countLimit: 32,
        name: "com.meeker.tutorial.thumbnails"
    )
    @ObservationIgnored private let studyDeckThumbnailCache = BoundedDataCache(
        totalCostLimit: 12 * 1024 * 1024,
        countLimit: 32,
        name: "com.meeker.studydeck.thumbnails"
    )
    @ObservationIgnored private var didScheduleLaunchMediaPrune = false
    @ObservationIgnored nonisolated(unsafe) private var memoryWarningObserver: NSObjectProtocol?
    @ObservationIgnored private var managedBackgroundTasks: [String: (id: UIBackgroundTaskIdentifier, box: ManagedBackgroundTaskBox)] = [:]
    @ObservationIgnored private var debounceTask: Task<Void, Never>?
    @ObservationIgnored private var activePipelineTask: Task<Void, Never>?
    @ObservationIgnored private var undoExpiryTask: Task<Void, Never>?
    @ObservationIgnored private var briefingDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var remindersRefreshDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var widgetReloadDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var credentialSettingsSaveTask: Task<Void, Never>?
    @ObservationIgnored private var conflictRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var warmCacheTask: Task<Void, Never>?
    @ObservationIgnored private var toastDismissTask: Task<Void, Never>?
    @ObservationIgnored private var activeAuthRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var activeAuthRefreshIsForced = false
    @ObservationIgnored private var lastAppliedStoreVersion: Int = 0
    @ObservationIgnored private var localWriteRevision: Int = 0
    @ObservationIgnored private var userMutationRevision: Int = 0
    @ObservationIgnored private var consecutiveResyncRetries: Int = 0
    @ObservationIgnored private var isSyncingCloud = false
    @ObservationIgnored private var isFlushingPendingMutations = false
    @ObservationIgnored private var pendingResyncRequested = false
    @ObservationIgnored private var lastCloudSyncAt: Date?
    @ObservationIgnored private var activeReminderRefresh: UUID?
    @ObservationIgnored private var lastAppleRemindersRefreshAt: Date?
    @ObservationIgnored private var accountSession = AccountSession()
    @ObservationIgnored private let mediaDiskQueue = DispatchQueue(label: "com.meeker.media.disk", qos: .utility)
    @ObservationIgnored private let mediaDiskGeneration = MediaDiskGenerationBox()
    /// Observable token rotated whenever `clearAccountScopedCachesAndTasks()` runs so active sheets
    /// (such as MeetingModeSheet) can cancel ongoing capture and dismiss across account boundaries.
    private(set) var accountBoundaryToken = UUID()
    @ObservationIgnored private var identityMirrorTask: Task<Void, Never>?
    @ObservationIgnored private var pipelineGeneration: Int = 0
    @ObservationIgnored private var pendingSince: Date?
    @ObservationIgnored private var lastSentText = ""
    @ObservationIgnored private var lastPlannedText = ""
    @ObservationIgnored private var lastSyncedTranscript = ""
    @ObservationIgnored private var transcriptAtRecordingStart = ""
    private(set) var isFinalizingRecording = false
    @ObservationIgnored private var autoExecutingIds = Set<String>()

    /// Reads the optional default Cloud Run URL injected at build time from `ios/Config/Local.xcconfig`
    /// via `Info.plist` (`MEEKER_DEFAULT_SERVER_URL`). Empty in fresh open-source clones so the app
    /// starts safely in Local Offline / Sandbox Mode until you enter your own Cloud Run URL in Settings.
    private static var defaultProductionURL: String {
        let raw = (Bundle.main.object(forInfoDictionaryKey: "MEEKER_DEFAULT_SERVER_URL") as? String ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.contains("$("), raw.hasPrefix("http") else { return "" }
        return raw
    }

    init() {
        #if DEBUG
        var fixtureLock: URL?
        if isUITest {
            // A UI test can relaunch into its own temporary workspace.
            let testID = ProcessInfo.processInfo.environment["MEEKER_TEST_WORKSPACE"].flatMap(UUID.init(uuidString:))
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent((testID ?? UUID()).uuidString)
            store = SharedStore(directoryURL: dir, tokenStore: InMemoryTokenBackend())
            deviceAgendaStore = DeviceAgendaStore(directoryURL: dir)
            let target = dir.appendingPathComponent("meeker-state-v1.lock")
            if ProcessInfo.processInfo.arguments.contains("--unavailable-at-launch") {
                try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
                fixtureLock = target
            } else if ProcessInfo.processInfo.arguments.contains("--unavailable-at-sign-out") {
                fixtureLock = target
            }
        } else {
            store = .shared
            deviceAgendaStore = .shared
        }
        #else
        store = .shared
        deviceAgendaStore = .shared
        #endif
        if let storedRecent = UserDefaults.standard.stringArray(forKey: Self.recentOpenedArtifactIdsKey) {
            var seen = Set<String>()
            var cleaned: [String] = []
            for raw in storedRecent {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                    cleaned.append(trimmed)
                    if cleaned.count >= Self.maxRecentOpenedArtifacts { break }
                }
            }
            self.recentOpenedArtifactIds = cleaned
        }
        openWorkspace()
        #if DEBUG
        // Only this launch's unique temporary UI test directory can reach this fixture.
        if let fixtureLock {
            try? FileManager.default.removeItem(at: fixtureLock)
            if ProcessInfo.processInfo.arguments.contains("--unavailable-at-sign-out") {
                try? FileManager.default.createDirectory(at: fixtureLock, withIntermediateDirectories: false)
            }
        }
        #endif
    }

    func openWorkspace() {
        guard storageUnavailable else { return }
        let initial: SharedStore.PersistedState
        if isUITest {
            initial = store.mutate { state in
                if ProcessInfo.processInfo.arguments.contains("--project-fixture") {
                    state.actionItems = [ActionItem(
                        id: "fixture-kelp", sessionId: "fixture", kind: .searchQuery,
                        title: "Kelp recovery", status: .completed,
                        condensedAnswer: "The north site recovered first.",
                        sources: [GroundingSource(uri: "https://example.org/kelp", title: "Site survey")]
                    )]
                }
                if ProcessInfo.processInfo.arguments.contains("--mastery-error-fixture") {
                    state.preferences.enableCompletionNotifications = false
                    state.actionItems = [ActionItem(
                        id: "fixture-mastery", sessionId: "fixture", kind: .searchQuery,
                        title: "Calculus Midterm Prep", status: .completed,
                        condensedAnswer: "Worked tutorial with weak spots for error-handling UI verification.",
                        whitePaperId: "wp_fixture_mastery",
                        whitePaperStatus: .completed,
                        whitePaperWordCount: 950
                    )]
                }
                if ProcessInfo.processInfo.arguments.contains("--artifacts-hittest-fixture") {
                    state.actionItems = [ActionItem(
                        id: "fixture-hittest", sessionId: "fixture", kind: .searchQuery,
                        title: "Portrait Poster Hit-Test", status: .completed,
                        condensedAnswer: "Four artifacts including a tall portrait 3:4 poster.",
                        whitePaperId: "wp_fixture_hittest",
                        whitePaperStatus: .completed,
                        whitePaperWordCount: 1800,
                        googleSlidesUrl: "https://docs.google.com/presentation/d/fixture/edit",
                        googleSlidesStatus: .completed,
                        googleSlidesCount: 10,
                        googleSheetUrl: "https://docs.google.com/spreadsheets/d/fixture/edit",
                        googleSheetStatus: .completed,
                        infographicStatus: .completed,
                        infographicVariantCount: 1
                    )]
                }
                if ProcessInfo.processInfo.arguments.contains("--storage-account-fixture") {
                    state.cloudSettings = CloudSettings(userId: "fixture", firebaseRefreshToken: "test",
                        googleAccessToken: "test")
                    state.cloudSettings.userEmail = "fixture@example.invalid"
                }
                if ProcessInfo.processInfo.arguments.contains("--memory-math-fixture") {
                    let math = LiveMathExpression(
                        id: "math_fixture_quad",
                        title: "Solving a Quadratic Equation",
                        problemLatex: #"y = x^2 - 8x + 15"#,
                        resultLatex: #"x = 3 \quad \text{or} \quad x = 5"#,
                        steps: [
                            LiveMathStep(explanation: "Set y equal to zero to find the roots.", latex: #"x^2 - 8x + 15 = 0"#),
                            LiveMathStep(explanation: "Factor using −3 and −5.", latex: #"(x - 3)(x - 5) = 0"#),
                            LiveMathStep(explanation: "Set each factor to zero.", latex: #"x - 3 = 0 \quad \text{or} \quad x - 5 = 0"#),
                        ],
                        note: "Verified by substitution."
                    )
                    let fullTranscript = """
                    You: Can you solve this quadratic equation?
                    Meeker: **Solving a Quadratic Equation**
                    Problem: $y = x^2 - 8x + 15$
                    1. Set y equal to zero to find the roots: $x^2 - 8x + 15 = 0$
                    2. Factor using −3 and −5: $(x - 3)(x - 5) = 0$
                    3. Set each factor to zero: $x - 3 = 0 \\quad \\text{or} \\quad x - 5 = 0$
                    Result: $$x = 3 \\quad \\text{or} \\quad x = 5$$
                    Meeker: [Camera active] I've laid out the steps to solve that quadratic equation, giving roots $x = 3$ and $x = 5$.
                    """
                    let notes = """
                    ### Solving a Quadratic Equation
                    - **Problem:** $y = x^2 - 8x + 15$
                    1. Set y equal to zero to find the roots: $x^2 - 8x + 15 = 0$
                    2. Factor using −3 and −5: $(x - 3)(x - 5) = 0$
                    3. Set each factor to zero: $x - 3 = 0 \\quad \\text{or} \\quad x - 5 = 0$
                    - **Result:** $x = 3 \\quad \\text{or} \\quad x = 5$
                    """
                    let takeaway = """
                    - **Solving a Quadratic Equation:** $y = x^2 - 8x + 15$ → $x = 3 \\quad \\text{or} \\quad x = 5$
                    """
                    state.sessions = [
                        MeekerSession(
                            id: "sess_live_math_fixture",
                            userId: state.cloudSettings.userId,
                            title: "Solving a Quadratic Equation",
                            rawText: fullTranscript,
                            correctedText: fullTranscript,
                            liveSummary: notes,
                            ideasSummary: takeaway,
                            actionItemIds: [],
                            mathExpressions: [math]
                        ),
                    ]
                }
                if ProcessInfo.processInfo.arguments.contains("--project-math-fixture") {
                    state.actionItems = [
                        ActionItem(
                            id: "fixture-math-project",
                            sessionId: "fixture-math-sess",
                            kind: .searchQuery,
                            title: "Solving y = x² − 8x + 15",
                            status: .completed,
                            condensedAnswer: #"The quadratic equation $y = x^2 - 8x + 15$ has roots at $x = 3$ and $x = 5$, a y-intercept at $(0, 15)$, and a vertex at $(4, -1)$. It factors as $y = (x - 3)(x - 5)$."#,
                            detailedAnswer: """
                            ## Roots (x-intercepts)
                            Setting $y = 0$ yields $x^2 - 8x + 15 = 0$, which factors cleanly into $(x - 3)(x - 5) = 0$. The solutions are $x = 3$ and $x = 5$, corresponding to $(3, 0)$ and $(5, 0)$.

                            ## Vertex (Minimum Point)
                            Using the vertex formula $x = -\\frac{b}{2a}$, the axis of symmetry is $x = -\\frac{-8}{2(1)} = 4$. Substituting $x = 4$ gives $y = -1$.

                            ## Discriminant
                            The discriminant $\\Delta = b^2 - 4ac = (-8)^2 - 4(1)(15) = 64 - 60 = 4$. Because $\\Delta > 0$ and is a perfect square, the equation has two distinct rational real roots.
                            """
                        ),
                    ]
                }
                state.preferences.syncAppleCalendar = false
                state.preferences.syncAppleReminders = false
                state.cloudSettings.serverURL = ""
                state.hasSeededDemo = true
            }
        } else {
            initial = store.seedStarterDataIfNeeded()
        }
        storageCorrupt = initial.isCorruptSnapshot
        guard !initial.isReadOnlySnapshot else { return }
        applyState(initial)
        #if DEBUG
        if isUITest && ProcessInfo.processInfo.arguments.contains("--artifacts-hittest-fixture") {
            let portraitRenderer = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 1200))
            let portraitData = portraitRenderer.pngData { ctx in
                UIColor(red: 0.22, green: 0.14, blue: 0.42, alpha: 1).setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 900, height: 1200))
            }
            let asset = WhitePaperAsset(
                id: "inf_portrait_1",
                kind: .infographic,
                title: "Portrait 3:4 Poster",
                caption: "Tall portrait poster for hit-test regression",
                fileName: "inf_portrait_1.png",
                mimeType: "image/png",
                width: 900,
                height: 1200
            )
            let rep = WhitePaperReport(
                id: "wp_fixture_hittest",
                actionItemId: "fixture-hittest",
                query: "Portrait Poster Hit-Test",
                title: "Portrait Poster Hit-Test",
                abstract: "Four artifacts including a tall 3:4 portrait infographic in the top row.",
                markdown: "## Overview\n\nLong enough report content for white paper descriptor.",
                sources: [],
                assets: [asset],
                style: .editorial,
                status: .completed,
                stageLabel: "Complete",
                progressPercent: 100,
                wordCount: 1800,
                estimatedReadMinutes: 8,
                googleSlidesUrl: "https://docs.google.com/presentation/d/fixture/edit",
                googleSlidesCount: 10,
                googleSlidesStatus: .completed,
                googleSheetUrl: "https://docs.google.com/spreadsheets/d/fixture/edit",
                googleSheetTabCount: 3,
                googleSheetStatus: .completed,
                infographicStatus: .completed,
                infographicVariants: [
                    InfographicVariant(
                        id: "infv_1",
                        assetId: "inf_portrait_1",
                        orientation: .portrait,
                        visualThemeId: "warm_editorial",
                        visualThemeName: "Warm Editorial",
                        title: "Tall 3:4 Portrait Poster",
                        createdAt: "2026-12-28T12:00:00Z"
                    )
                ],
                createdAt: "2026-12-27T10:00:00Z",
                updatedAt: "2026-12-28T12:00:00Z"
            )
            whitePaperReports[rep.id] = rep
            wpCache.saveReport(rep)
            wpCache.saveAsset(reportId: rep.id, asset: asset, data: portraitData, mimeType: "image/png")
        }
        if isUITest && ProcessInfo.processInfo.arguments.contains("--mastery-error-fixture") {
            let tutorial = TutorialVariant(
                id: "tut_fixture_mastery",
                title: "Calculus Integration Worked Guide",
                learnerName: "Alex",
                subject: "math",
                coachingMode: "tutor",
                problemCount: 3,
                verifiedMath: true,
                problemProgress: [
                    "p1": TutorialProblemProgressEntry(status: .mastered, updatedAt: "2026-12-28T10:00:00Z"),
                    "p2": TutorialProblemProgressEntry(status: .stuck, note: "Integration by parts sign error", updatedAt: "2026-12-28T10:05:00Z"),
                    "p3": TutorialProblemProgressEntry(status: .revisit, updatedAt: "2026-12-28T10:10:00Z"),
                ],
                createdAt: "2026-12-28T09:00:00Z"
            )
            let rep = WhitePaperReport(
                id: "wp_fixture_mastery",
                userId: cloudSettings.userId,
                actionItemId: "fixture-mastery",
                query: "Calculus Midterm Prep",
                title: "Calculus Midterm Prep",
                abstract: "Worked tutorial with active share link for error-path verification.",
                markdown: "# Calculus Midterm Prep\n\nPractice integration techniques.",
                sources: [],
                assets: [],
                style: .editorial,
                engine: "source-ingestion",
                status: .completed,
                stageLabel: "Completed",
                progressPercent: 100,
                wordCount: 950,
                estimatedReadMinutes: 5,
                tutorialStatus: "completed",
                tutorialProgress: 100,
                tutorialActiveVariantId: tutorial.id,
                tutorialVariants: [tutorial],
                shareToken: "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
                shareUrl: "https://meeker.example/r/0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
                shareExpiresAt: "2027-12-30T00:00:00Z",
                shareAllowStudentSync: true,
                createdAt: "2026-12-28T09:00:00Z",
                updatedAt: "2026-12-28T10:10:00Z"
            )
            whitePaperReports[rep.id] = rep
            wpCache.saveReport(rep)
        }
        if isUITest && ProcessInfo.processInfo.arguments.contains("--capture-attachment-fixture") {
            let pdfBytes1 = Data("%PDF-1.7\n% Quarterly Outlook fixture\n".utf8)
            let pdfBytes2 = Data("%PDF-1.7\n% Appendix Charts fixture payload\n".utf8)
            stagedCaptureAttachments = [
                CaptureStagedAttachment(
                    kind: .pdf,
                    fileName: "Quarterly-Outlook.pdf",
                    mimeType: "application/pdf",
                    data: pdfBytes1
                ),
                CaptureStagedAttachment(
                    kind: .pdf,
                    fileName: "Appendix-Charts.pdf",
                    mimeType: "application/pdf",
                    data: pdfBytes2
                ),
            ]
        }
        if isUITest && ProcessInfo.processInfo.arguments.contains("--capture-math-fixture") {
            let solvePrompt = "Solve y=x^2-8x+15"
            let graphPrompt = "Now graph it"
            transcript = "\(solvePrompt)\n\n\(graphPrompt)"
            lastSentText = transcript
            lastPlannedText = transcript
            captureMathCards[solvePrompt] = LiveMathExpression(
                id: "cap_math_fixture",
                title: "Solving a Quadratic Equation",
                problemLatex: #"y = x^2 - 8x + 15"#,
                resultLatex: #"x = 3 \quad \text{or} \quad x = 5"#,
                steps: [
                    LiveMathStep(explanation: "Set y equal to zero.", latex: #"x^2 - 8x + 15 = 0"#),
                    LiveMathStep(explanation: "Factor the quadratic.", latex: #"(x - 3)(x - 5) = 0"#),
                    LiveMathStep(explanation: "Solve each factor for x.", latex: #"x - 3 = 0 \quad \text{or} \quad x - 5 = 0"#),
                ],
                note: "Vertex at (4, −1), y-intercept at (0, 15)."
            )
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 480, height: 320))
            let imgData = renderer.pngData { ctx in
                UIColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1).setFill()
                ctx.fill(CGRect(x: 0, y: 0, width: 480, height: 320))
                UIColor(white: 0.4, alpha: 0.6).setStroke()
                let axes = UIBezierPath()
                axes.move(to: CGPoint(x: 40, y: 240)); axes.addLine(to: CGPoint(x: 440, y: 240))
                axes.move(to: CGPoint(x: 80, y: 30)); axes.addLine(to: CGPoint(x: 80, y: 290))
                axes.lineWidth = 1.5
                axes.stroke()
                UIColor(red: 0.96, green: 0.60, blue: 0.24, alpha: 1).setStroke()
                let curve = UIBezierPath()
                curve.lineWidth = 3.5
                for px in 0...320 {
                    let x = Double(px) / 40.0 // 0..8
                    let y = x * x - 8.0 * x + 15.0
                    let sx = 80.0 + x * 40.0
                    let sy = 240.0 - y * 12.0
                    let pt = CGPoint(x: sx, y: sy)
                    if px == 0 { curve.move(to: pt) } else { curve.addLine(to: pt) }
                }
                curve.stroke()
            }
            captureVisualCards[graphPrompt] = LiveGeneratedImage(
                id: "cap_vis_fixture",
                title: "Graph of y = x² − 8x + 15",
                caption: "Roots at (3, 0) and (5, 0), vertex at (4, −1), y-intercept at (0, 15).",
                prompt: "Plot y = x^2 - 8x + 15",
                mode: "graph",
                mimeType: "image/png",
                imageBase64: imgData.base64EncodedString(),
                aspectRatio: "4:3"
            )
        }
        #endif
        if activeFocusSession == nil {
            FocusLiveActivityManager.shared.reconcile(nil)
            refreshFocusAlert()
        }
        storageUnavailable = false
        if !isUITest {
            migrateLocalhostServerURLIfNeeded()
            loadBundledFirebasePlistDefaults()
        }
        speech.onTranscriptUpdate = { [weak self] updatedText in
            self?.onTranscriptChanged(updatedText)
        }
        speech.onUnexpectedStop = { [weak self] wavURL, reason in
            guard let self else { return }
            LiveActivityManager.shared.end()
            self.showToast(reason)
            Task { await self.finishStoppedRecording(recordedWavURL: wavURL) }
        }
        appleRemindersAuthorized = EventKitBridge.hasRemindersAuthorization
        EventKitBridge.shared.startObservingStoreChanges { [weak self] in
            guard let self else { return }
            self.remindersRefreshDebounceTask?.cancel()
            self.remindersRefreshDebounceTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, let self else { return }
                await self.refreshAppleReminders(promptIfNeeded: false, force: true)
                await self.refreshWidgetCalendarSnapshot()
                guard !Task.isCancelled else { return }
                self.refreshLocalConflicts()
            }
        }
        memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.evictInMemoryMediaCaches()
            }
        }
    }

    deinit {
        if let observer = memoryWarningObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    /// Quarantines a corrupt `meeker-state-v1.json`, resets local storage to a clean writable
    /// state, and reopens the workspace so the user can recover and re-sync from Cloud Run.
    func recoverFromCorruptStorage() {
        let recovered = store.recoverFromCorruptSnapshot()
        storageCorrupt = recovered.isCorruptSnapshot
        guard !recovered.isReadOnlySnapshot else { return }
        lastAppliedStoreVersion = recovered.stateVersion
        persistVersionTracker.reset(to: recovered.stateVersion)
        openWorkspace()
        Task { await checkCloudHealthAndSync() }
    }

    private func touchWhitePaperReport(_ reportId: String) {
        guard whitePaperReports[reportId] != nil else { return }
        ByteBoundedLRUPolicy.touch(reportId, in: &whitePaperReportOrder)
    }

    private func activeProtectedWhitePaperReportIds(including extra: Set<String> = []) -> Set<String> {
        var protected = extra
        for key in pollTasks.keys where key.channel.isReportScoped {
            protected.insert(key.targetId)
        }
        if let visibleItemId = MeekerNotificationManager.shared.activeVisibleResearchItemId {
            protected.insert(Self.briefSlidesReportId(for: visibleItemId))
            protected.insert(Self.briefSheetReportId(for: visibleItemId))
            protected.insert(Self.briefInfographicReportId(for: visibleItemId))
            protected.insert(Self.briefVideoReportId(for: visibleItemId))
            if let visibleItem = actionItems.first(where: { $0.id == visibleItemId }) {
                protected.formUnion(candidateReportIds(for: visibleItem))
            }
            for (reportId, report) in whitePaperReports where report.actionItemId == visibleItemId {
                protected.insert(reportId)
            }
        }
        for (reportId, report) in whitePaperReports where
            report.status.isInProgress
            || report.isGeneratingFullAudio
            || report.isGeneratingGoogleSlides
            || report.isGeneratingGoogleSheet
            || report.isGeneratingInfographic
            || report.isGeneratingVideo
            || report.isParallaxStoryRunning
            || report.isTutorialRunning
            || report.isStudyDeckRunning
            || report.isInteractiveExplainerRunning
            || report.isKnowledgeMapRunning
            || report.isPracticeExamRunning
            || report.isDecisionMatrixRunning
            || report.isWhitePaperVariantRunning
            || report.isEnrichingResearch {
            protected.insert(reportId)
        }
        return protected
    }

    private func evictInMemoryMediaCaches() {
        infographicImageCache.removeAll()
        infographicImageCacheOrder.removeAll()
        videoThumbnailCache.removeAll()
        videoThumbnailCacheOrder.removeAll()
        parallaxStoryThumbnailCache.removeAll()
        tutorialThumbnailCache.removeAll()
        studyDeckThumbnailCache.removeAll()
        whitePaperAssetPayloads.removeAll()
        whitePaperAssetPayloadOrder.removeAll()
        projectChats.trimInactiveThreads()
        AudioBriefPlayer.shared.clearMemoryCache()
        DecodedImageCache.shared.removeAll()
        if whitePaperReports.count > 12 {
            isPruningWhitePaperReports = true
            defer { isPruningWhitePaperReports = false }
            let protected = activeProtectedWhitePaperReportIds()
            ByteBoundedLRUPolicy.enforceBudget(
                storage: &whitePaperReports,
                order: &whitePaperReportOrder,
                protectedKeys: protected,
                maxEntries: 12,
                maxBytes: Int.max,
                byteCount: { _ in 0 }
            )
        }
    }

    private func migrateLocalhostServerURLIfNeeded() {
        let configuredDefault = Self.defaultProductionURL
        guard !configuredDefault.isEmpty else { return }
        let current = cloudSettings.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if current.isEmpty || current.contains("127.0.0.1") || current.contains("localhost") {
            cloudSettings.serverURL = configuredDefault
            let updated = store.mutate { $0.cloudSettings.serverURL = configuredDefault }
            if !updated.isReadOnlySnapshot {
                lastAppliedStoreVersion = max(lastAppliedStoreVersion, updated.stateVersion)
                persistVersionTracker.advance(to: updated.stateVersion)
            }
        }
    }

    private func loadBundledFirebasePlistDefaults() {
        guard let url = Bundle.main.url(forResource: "GoogleService-Info", withExtension: "plist"),
              let dict = NSDictionary(contentsOf: url) as? [String: Any] else { return }
        var changed = false
        if cloudSettings.googleIosClientId.isEmpty, let cid = dict["CLIENT_ID"] as? String, !cid.isEmpty {
            cloudSettings.googleIosClientId = cid
            changed = true
        }
        if cloudSettings.firebaseWebApiKey.isEmpty, let key = dict["API_KEY"] as? String, !key.isEmpty {
            cloudSettings.firebaseWebApiKey = key
            changed = true
        }
        if changed {
            let updated = store.mutate { state in
                state.cloudSettings.googleIosClientId = cloudSettings.googleIosClientId
                state.cloudSettings.firebaseWebApiKey = cloudSettings.firebaseWebApiKey
            }
            if !updated.isReadOnlySnapshot {
                lastAppliedStoreVersion = max(lastAppliedStoreVersion, updated.stateVersion)
                persistVersionTracker.advance(to: updated.stateVersion)
            }
        }
    }

    var api: MeekerAPIClient { MeekerAPIClient(settings: cloudSettings, session: apiURLSession) }
    private var sseApi: MeekerAPIClient { MeekerAPIClient(settings: cloudSettings, session: sseURLSession) }

    private func hasCloudURL() -> Bool {
        cloudSettings.serverURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http")
    }

    @discardableResult
    private func performAuthedCloudCall<T: Sendable>(_ op: @MainActor () async throws -> T) async throws -> T {
        guard hasCloudURL() else { throw MeekerAPIError.offline }
        let generation = accountSession.generation
        await ensureFirebaseAuthSession()
        guard generation == accountSession.generation, !Task.isCancelled else { throw CancellationError() }
        let request = accountSession.request(for: cloudSettings)
        let result: T
        do {
            result = try await op()
        } catch let apiErr as MeekerAPIError where apiErr.isUnauthorized {
            guard accountSession.accepts(request, in: cloudSettings) else { throw CancellationError() }
            await ensureFirebaseAuthSession(forceRefresh: true)
            guard accountSession.accepts(request, in: cloudSettings) else { throw CancellationError() }
            result = try await op()
        }
        guard accountSession.accepts(request, in: cloudSettings) else { throw CancellationError() }
        cloudReachable = true
        return result
    }

    /// Guards optimistic studio rollbacks and failure cleanup against account switches, sign-outs,
    /// local `.dismissed`/`.undone` tombstones, and already-purged `ActionItem` entries.
    @inline(never)
    private func rollbackOptimisticStudioMutation(
        request: AccountSession.Request,
        previousItemID: String? = nil,
        targetItemID: String? = nil,
        reportID: String? = nil,
        previousReport: WhitePaperReport? = nil,
        previousItem: ActionItem? = nil,
        emitWarningHaptic: Bool = false,
        toastMessage: String? = nil,
        customRollback: (() -> Void)? = nil
    ) {
        let resolvedPreviousItemID = previousItemID ?? previousItem?.id
        let inspectedItemID = resolvedPreviousItemID ?? targetItemID
        let currentItemStatus = inspectedItemID.flatMap { id in
            actionItems.first(where: { $0.id == id })?.status
        }
        guard AccountBoundaryCleanup.shouldRollbackOptimisticStudioMutation(
            session: accountSession,
            request: request,
            settings: cloudSettings,
            previousItemID: resolvedPreviousItemID,
            currentItemStatus: currentItemStatus
        ) else {
            return
        }
        if let customRollback {
            customRollback()
        } else {
            if let reportID {
                if let previousReport {
                    whitePaperReports[reportID] = previousReport
                } else {
                    whitePaperReports.removeValue(forKey: reportID)
                }
            }
            if let previousItem {
                replaceItem(previousItem)
            }
        }
        if emitWarningHaptic {
            MeekerHaptics.warning()
        }
        if let toastMessage {
            showToast(toastMessage)
        }
    }

    private func fetchSyncSlice<T: Sendable>(_ op: () async throws -> T) async -> (value: T?, unauthorized: Bool) {
        do {
            return (try await op(), false)
        } catch let apiErr as MeekerAPIError where apiErr.isUnauthorized {
            return (nil, true)
        } catch {
            return (nil, false)
        }
    }

    private func isClientDropError(_ error: Error) -> Bool {
        guard let apiErr = error as? MeekerAPIError else { return false }
        if case .httpError(let code, _) = apiErr {
            return OfflineMutationQueue.shouldDrop(httpStatusCode: code)
        }
        return false
    }

    // The 2.8 studio can search the web even when an imported project is source-only.
    private func requireSourceScope(_ item: ActionItem? = nil, origin: ProjectOriginKind? = nil, reportId: String? = nil) throws {
        guard cloudConfig?.conversationV1 != true else { return }
        let id = reportId ?? item?.whitePaperId
        let scope = origin ?? id.flatMap { (whitePaperReports[$0] ?? wpCache.loadReport(reportId: $0))?.effectiveOriginKind }
        let imported = scope == .userSources || (scope == nil && (item?.userSourceCount ?? 0) > 0)
        if imported {
            throw MeekerAPIError.httpError(409, "Meeker needs a server update to create this using only your sources. Your imported material is still available.")
        }
    }

    private func makeUpdatePatch(for item: ActionItem) -> ActionItemPatch {
        ActionItemPatch(
            title: item.title,
            notes: item.notes,
            start: item.start,
            end: item.end,
            allDay: item.allDay,
            timeZone: item.timeZone,
            dueDate: item.kind == .task ? item.dueDate ?? "" : nil,
            pinned: item.pinned,
            conflictWarning: item.kind == .calendarEvent ? item.conflictWarning ?? "" : nil,
            priority: item.kind == .task ? item.effectivePriority : item.priority,
            tags: item.tags ?? [],
            requestedArtifact: cloudConfig?.conversationV1 == true ? item.requestedArtifact : nil
        )
    }

    private func removeAppleItem(kind: ActionItemKind, identifier: String?) async {
        guard let identifier, !identifier.isEmpty else { return }
        if kind == .calendarEvent {
            await EventKitBridge.shared.removeCalendarEvent(identifier: identifier)
        } else if kind == .task {
            await EventKitBridge.shared.removeReminder(identifier: identifier)
        }
    }

    private func removeAppleCalendarOrReminder(for item: ActionItem) async {
        await removeAppleItem(kind: item.kind, identifier: item.appleEventId)
    }

    private func reconcileBriefingPendingCount(_ briefing: inout DailyBriefing) {
        let awaitingReview = pendingCount
        briefing.pendingApprovalsCount = awaitingReview
        let lower = briefing.headline.lowercased()
        briefing.priorityTasks.removeAll { $0.status != .created }
        briefing.upcomingEvents.removeAll { $0.status != .scheduled }
        if (lower.contains("ready to approve") || lower.contains("waiting for review") || lower.contains("ready to review")) {
            if let nextEvent = briefing.upcomingEvents.first {
                briefing.headline = "Up next: \(nextEvent.title)"
            } else if !briefing.priorityTasks.isEmpty {
                let count = briefing.priorityTasks.count
                briefing.headline = "\(count) focus task\(count == 1 ? "" : "s") on deck"
            } else {
                briefing.headline = "All clear — tap the mic to capture a thought"
            }
        }
    }

    private func syncLocalBriefingWithCurrentActions(removedTitle: String? = nil) {
        if dailyBriefing != nil {
            var temp = SharedStore.PersistedState(actionItems: actionItems, dailyBriefing: dailyBriefing)
            SharedStore.pruneDailyBriefing(in: &temp, removedTitle: removedTitle)
            if var pruned = temp.dailyBriefing {
                reconcileBriefingPendingCount(&pruned)
                dailyBriefing = pruned
            } else {
                dailyBriefing = nil
            }
        } else {
            buildLocalBriefingFallback(persist: false)
        }
    }

    var activeSessionItems: [ActionItem] {
        let ids = Set(sessions.first { $0.id == activeSessionId }?.actionItemIds ?? [])
        return actionItems.filter { ($0.sessionId == activeSessionId || ids.contains($0.id)) && $0.status != .dismissed }
    }

    var pendingCount: Int {
        actionItems.filter { $0.status == .pending && !$0.isAnyBackgroundJobActive }.count
    }

    // MARK: - Lifecycle & Sync

    func handleAppBecameActive() {
        if activeFocusSession?.alertEnabled == true { refreshFocusAlert() }
        let isInitialColdLaunch = Date().timeIntervalSince(initializedAt) < 1.5
        if isInitialColdLaunch {
            // `init()` just loaded SharedStore and `MeekerApp.task` already starts `checkCloudHealthAndSync()`.
            // Avoid redundant main-thread disk/Keychain reload and duplicate cloud sync on cold launch.
            syncLocalBriefingWithCurrentActions()
            refreshLocalConflicts()
            Task {
                await refreshAppleReminders(promptIfNeeded: false)
                await refreshWidgetCalendarSnapshot()
            }
            return
        }

        // Returning from background: read App Group state on the same serial persistQueue (never blocking MainActor)
        // so any out-of-process Widget/Siri edits merge cleanly once pending writes flush.
        let storeRef = store
        let bgAssertion = persistBackgroundAssertion
        bgAssertion.acquire()
        persistQueue.async { [weak self] in
            let diskState: SharedStore.PersistedState
            do {
                defer { bgAssertion.release() }
                diskState = storeRef.load()
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if !diskState.isReadOnlySnapshot, diskState.stateVersion > self.lastAppliedStoreVersion {
                    let sameAccount = diskState.cloudSettings.userId == self.cloudSettings.userId
                        && diskState.cloudSettings.suppressAutoCloudIdentityRestore == self.cloudSettings.suppressAutoCloudIdentityRestore
                    if !sameAccount { self.accountSession.invalidate() }
                    let mergedFromDisk = sameAccount ? ActionSyncMerger.mergeActions(
                        local: self.actionItems,
                        remote: diskState.actionItems,
                        pendingMutations: self.pendingMutations + diskState.pendingMutations
                    ) : diskState.actionItems
                    let scope = ExternalStoreChangeScope.classify(
                        previousVersion: self.lastAppliedStoreVersion,
                        diskVersion: diskState.stateVersion,
                        sameAccount: sameAccount,
                        previousActions: self.actionItems,
                        diskActions: mergedFromDisk,
                        previousSyncReminders: self.preferences.syncAppleReminders,
                        diskSyncReminders: diskState.preferences.syncAppleReminders
                    )
                    self.applyState(
                        diskState,
                        actionItemsOverride: mergedFromDisk,
                        shouldWarmReports: scope.affectsResearchReports
                    )
                }
                self.finishAppBecameActive()
            }
        }
    }

    /// Lightweight reconciliation invoked when a Darwin notification signals that an AppIntent,
    /// Widget, Control Center toggle, or Dynamic Island button wrote a newer `stateVersion`.
    func reloadExternalAppGroupUpdatesIfNeeded() {
        guard !storageUnavailable else { return }
        let storeRef = store
        let bgAssertion = persistBackgroundAssertion
        bgAssertion.acquire()
        persistQueue.async { [weak self] in
            let diskState: SharedStore.PersistedState
            do {
                defer { bgAssertion.release() }
                diskState = storeRef.load()
            }
            Task { @MainActor [weak self] in
                guard let self, !diskState.isReadOnlySnapshot,
                      diskState.stateVersion > self.lastAppliedStoreVersion else { return }
                let sameAccount = diskState.cloudSettings.userId == self.cloudSettings.userId
                    && diskState.cloudSettings.suppressAutoCloudIdentityRestore == self.cloudSettings.suppressAutoCloudIdentityRestore
                if !sameAccount { self.accountSession.invalidate() }
                let mergedFromDisk = sameAccount ? ActionSyncMerger.mergeActions(
                    local: self.actionItems,
                    remote: diskState.actionItems,
                    pendingMutations: self.pendingMutations + diskState.pendingMutations
                ) : diskState.actionItems
                let scope = ExternalStoreChangeScope.classify(
                    previousVersion: self.lastAppliedStoreVersion,
                    diskVersion: diskState.stateVersion,
                    sameAccount: sameAccount,
                    previousActions: self.actionItems,
                    diskActions: mergedFromDisk,
                    previousSyncReminders: self.preferences.syncAppleReminders,
                    diskSyncReminders: diskState.preferences.syncAppleReminders
                )
                self.applyState(
                    diskState,
                    actionItemsOverride: mergedFromDisk,
                    shouldWarmReports: scope.affectsResearchReports
                )
                self.syncLocalBriefingWithCurrentActions()
                if scope.affectsReminders && EventKitBridge.hasRemindersAuthorization {
                    Task { [weak self] in
                        await self?.refreshAppleReminders(promptIfNeeded: false, force: true)
                    }
                }
            }
        }
    }

    private func finishAppBecameActive() {
        let orphanedAppleItems: [(id: String, kind: ActionItemKind, appleId: String)] = actionItems.compactMap { item in
            guard (item.status == .dismissed || item.status == .undone),
                  let appleId = item.appleEventId, !appleId.isEmpty else { return nil }
            return (item.id, item.kind, appleId)
        }
        if !orphanedAppleItems.isEmpty {
            for entry in orphanedAppleItems {
                if let idx = actionItems.firstIndex(where: { $0.id == entry.id }) {
                    actionItems[idx].appleEventId = nil
                }
            }
            persistAndReloadWidgets(markLocalMutation: true)
            Task {
                for entry in orphanedAppleItems {
                    await self.removeAppleItem(kind: entry.kind, identifier: entry.appleId)
                }
            }
        }
        refreshLocalConflicts()
        syncLocalBriefingWithCurrentActions()
        let syncIsStale = lastCloudSyncAt.map { Date().timeIntervalSince($0) > 4 } ?? true
        if !pendingMutations.isEmpty || !cloudReachable || syncIsStale || cloudSettings.needsFirebaseTokenRefresh() || cloudSettings.needsGoogleTokenRefresh() {
            Task {
                await checkCloudHealthAndSync()
            }
        }
        startLiveSyncStream()
        Task {
            await refreshAppleReminders(promptIfNeeded: false)
            await refreshWidgetCalendarSnapshot()
        }
    }

    // MARK: - Real-Time Multi-Device SSE Sync (/api/events/stream)

    private func setLiveSyncStreamConnected(_ connected: Bool) {
        liveSyncConnected = connected
        isLiveSyncStreamConnected = connected
    }

    private func adaptivePollInterval(fast: Duration, sseConnectedSlow: Duration = .seconds(15)) -> Duration {
        isLiveSyncStreamConnected ? sseConnectedSlow : fast
    }

    func startLiveSyncStream() {
        guard hasCloudURL() else { return }
        if liveSyncStreamTask != nil { return }
        liveSyncStreamGeneration += 1
        let streamGen = liveSyncStreamGeneration
        liveSyncStreamTask = Task { [weak self] in
            defer {
                if let self, self.liveSyncStreamGeneration == streamGen {
                    self.liveSyncStreamTask = nil
                    self.setLiveSyncStreamConnected(false)
                }
            }
            var backoffSeconds: Double = 2.0
            var hadConnectedOnce = false
            while !Task.isCancelled {
                guard let self, self.liveSyncStreamGeneration == streamGen else { return }
                await self.ensureFirebaseAuthSession()
                guard !Task.isCancelled, self.liveSyncStreamGeneration == streamGen, self.hasCloudURL() else { return }
                var receivedAnyEventThisSession = false
                var explicitRetryAfter: Double?
                do {
                    let stream = self.sseApi.streamUserSyncEvents()
                    for try await event in stream {
                        if Task.isCancelled || self.liveSyncStreamGeneration != streamGen { return }
                        if !receivedAnyEventThisSession {
                            receivedAnyEventThisSession = true
                            if hadConnectedOnce {
                                // Catch up on any mutations emitted during the disconnect/reconnect gap.
                                Task { [weak self] in
                                    await self?.checkCloudHealthAndSync()
                                }
                            }
                            hadConnectedOnce = true
                        }
                        backoffSeconds = 2.0
                        self.setLiveSyncStreamConnected(true)
                        self.cloudReachable = true
                        self.applyLiveSyncEvent(event)
                    }
                } catch {
                    if self.liveSyncStreamGeneration == streamGen {
                        self.setLiveSyncStreamConnected(false)
                    }
                    if Task.isCancelled { return }
                    if case MeekerAPIError.httpError(401, _) = error {
                        await self.ensureFirebaseAuthSession(forceRefresh: true)
                    } else if case MeekerAPIError.httpError(let code, _) = error, (code == 403 || code == 404) {
                        // Terminal auth/endpoint mismatch — stop spinning indefinitely.
                        return
                    } else if case MeekerAPIError.rateLimited(let retrySecs, _) = error {
                        explicitRetryAfter = Double(max(5, min(120, retrySecs)))
                    }
                }
                if self.liveSyncStreamGeneration == streamGen {
                    self.setLiveSyncStreamConnected(false)
                }
                if Task.isCancelled || self.liveSyncStreamGeneration != streamGen { return }
                let jitter = Double.random(in: 0.8...1.25)
                let sleepDuration = explicitRetryAfter ?? (backoffSeconds * jitter)
                try? await Task.sleep(for: .seconds(sleepDuration))
                backoffSeconds = min(60.0, backoffSeconds * 1.8)
            }
        }
    }

    func stopLiveSyncStream() {
        liveSyncStreamGeneration += 1
        liveSyncStreamTask?.cancel()
        liveSyncStreamTask = nil
        setLiveSyncStreamConnected(false)
    }

    private func applyLiveSyncEvent(_ event: LiveSyncEvent) {
        switch event {
        case .connected:
            setLiveSyncStreamConnected(true)

        case .actionUpsert(let remoteItem):
            lastActionsETag = nil
            // Monotonic tombstone & offline mutation safety: never resurrect a locally dismissed item.
            if isDismissedOrUndoneLocally(id: remoteItem.id) && remoteItem.status != .dismissed {
                return
            }
            if pendingMutations.contains(where: { $0.itemId == remoteItem.id }) {
                return
            }
            let existing = actionItems.first(where: { $0.id == remoteItem.id })
            if remoteItem.status == .dismissed || remoteItem.status == .undone {
                applyLiveActionUpsert(remoteItem)
                return
            }
            var merged = remoteItem
            if merged.appleEventId == nil {
                merged.appleEventId = existing?.appleEventId
            }
            if existing == nil,
               remoteItem.kind != .searchQuery,
               let provisionalIdx = actionItems.firstIndex(where: { local in
                   local.sessionId == remoteItem.sessionId
                       && local.kind == remoteItem.kind
                       && local.requestedArtifact == remoteItem.requestedArtifact
                       && local.status == .pending
                       && local.externalId == nil
                       && !local.isAnyBackgroundJobActive
                       && !pendingMutations.contains(where: { $0.itemId == local.id })
                       && PlanMerger.isSameItem(local, remoteItem)
               }) {
                if merged.appleEventId == nil {
                    merged.appleEventId = actionItems[provisionalIdx].appleEventId
                }
                actionItems[provisionalIdx] = merged
            } else {
                replaceItem(merged)
            }
            refreshLocalConflicts()
            syncLocalBriefingWithCurrentActions()
            persistAndReloadWidgets()
            if merged.isWhitePaperGenerating, let wpId = merged.whitePaperId, !isPolling(.whitePaper, id: wpId) {
                startPollingWhitePaper(reportId: wpId, itemId: merged.id)
            }
            if merged.isGeneratingFullAudio, let wpId = merged.whitePaperId, !isPolling(.fullAudio, id: wpId) {
                startPollingFullAudio(reportId: wpId, itemId: merged.id)
            }
            if merged.isGeneratingGoogleSheet {
                let isStandalone = !merged.hasCompletedWhitePaper
                let targetId = isStandalone ? Self.briefSheetReportId(for: merged.id) : (merged.whitePaperId ?? Self.briefSheetReportId(for: merged.id))
                if !isPolling(.googleSheet, id: targetId) {
                    startPollingGoogleSheet(reportId: targetId, itemId: merged.id, isStandaloneBrief: isStandalone)
                }
            }
            if merged.isGeneratingGoogleSlides {
                let isStandalone = !merged.hasCompletedWhitePaper
                let targetId = isStandalone ? Self.briefSlidesReportId(for: merged.id) : (merged.whitePaperId ?? Self.briefSlidesReportId(for: merged.id))
                if !isPolling(.googleSlides, id: targetId) {
                    startPollingGoogleSlides(reportId: targetId, itemId: merged.id, isStandaloneBrief: isStandalone)
                }
            }
            if merged.isGeneratingInfographic {
                let isStandalone = !merged.hasCompletedWhitePaper
                let targetId = isStandalone ? Self.briefInfographicReportId(for: merged.id) : (merged.whitePaperId ?? Self.briefInfographicReportId(for: merged.id))
                if !isPolling(.infographic, id: targetId) {
                    startPollingInfographic(reportId: targetId, itemId: merged.id, isStandaloneBrief: isStandalone)
                }
            }
            if merged.isGeneratingVideo {
                let isStandalone = !merged.hasCompletedWhitePaper
                let targetId = isStandalone ? Self.briefVideoReportId(for: merged.id) : (merged.whitePaperId ?? Self.briefVideoReportId(for: merged.id))
                if !isPolling(.video, id: targetId) {
                    startPollingVideo(reportId: targetId, itemId: merged.id, isStandaloneBrief: isStandalone)
                }
            }
            if merged.isGeneratingParallaxStory {
                let targetId = resolveParallaxStoryReportId(for: merged)
                    ?? merged.whitePaperId
                    ?? Self.briefVideoReportId(for: merged.id)
                if !isPolling(.parallaxStory, id: targetId) {
                    let isStandalone = Self.isStandaloneArtifactReportId(targetId, itemId: merged.id)
                    startPollingParallaxStory(reportId: targetId, itemId: merged.id, isStandaloneBrief: isStandalone)
                }
            }
            if merged.isGeneratingTutorial {
                let targetId = merged.whitePaperId ?? Self.briefTutorialReportId(for: merged.id)
                if !isPolling(.tutorial, id: targetId) {
                    let isStandalone = Self.isStandaloneArtifactReportId(targetId, itemId: merged.id)
                    startPollingTutorial(reportId: targetId, itemId: merged.id, isStandaloneBrief: isStandalone)
                }
            }
            if merged.isGeneratingStudyDeck {
                let targetId = merged.whitePaperId ?? Self.briefStudyDeckReportId(for: merged.id)
                if !isPolling(.studyDeck, id: targetId) {
                    let isStandalone = Self.isStandaloneArtifactReportId(targetId, itemId: merged.id)
                    startPollingStudyDeck(reportId: targetId, itemId: merged.id, isStandaloneBrief: isStandalone)
                }
            }
            if merged.isGeneratingInteractiveExplainer {
                let targetId = merged.whitePaperId ?? Self.briefExplainerReportId(for: merged.id)
                if !isPolling(.explainer, id: targetId) {
                    let isStandalone = Self.isStandaloneArtifactReportId(targetId, itemId: merged.id)
                    startPollingExplainer(reportId: targetId, itemId: merged.id, isStandaloneBrief: isStandalone)
                }
            }
            if merged.isGeneratingKnowledgeMap, let wpId = merged.whitePaperId, !wpId.isEmpty {
                if !isPolling(.knowledgeMap, id: wpId) {
                    let isStandalone = Self.isStandaloneArtifactReportId(wpId, itemId: merged.id)
                    startPollingKnowledgeMap(reportId: wpId, itemId: merged.id, isStandaloneBrief: isStandalone)
                }
            }
            if merged.isGeneratingPracticeExam, let wpId = merged.whitePaperId, !wpId.isEmpty {
                if !isPolling(.practiceExam, id: wpId) {
                    let isStandalone = Self.isStandaloneArtifactReportId(wpId, itemId: merged.id)
                    startPollingPracticeExam(reportId: wpId, itemId: merged.id, isStandaloneBrief: isStandalone)
                }
            }
            if merged.isGeneratingDecisionMatrix, let wpId = merged.whitePaperId, !wpId.isEmpty {
                if !isPolling(.decisionMatrix, id: wpId) {
                    let isStandalone = Self.isStandaloneArtifactReportId(wpId, itemId: merged.id)
                    startPollingDecisionMatrix(reportId: wpId, itemId: merged.id, isStandaloneBrief: isStandalone)
                }
            }

        case .actionDelete(let itemId):
            lastActionsETag = nil
            if let existing = actionItems.first(where: { $0.id == itemId }) {
                var tomb = existing
                tomb.status = .dismissed
                tomb.externalId = nil
                tomb.appleEventId = nil
                tomb.clearResearchArtifacts()
                applyLiveActionUpsert(tomb)
            }

        case .reportUpdate(let report):
            lastActionsETag = nil
            let prevMeta = reportUpdateSnapshotMeta(for: report.id)
            let isBriefSlides = report.id.hasPrefix("slides_")
            let isBriefSheet = report.id.hasPrefix("sheet_")
            let isBriefInfographic = report.id.hasPrefix("wp_info_") || report.id.hasPrefix("info_")
            let isBriefVideo = report.id.hasPrefix("wp_vid_")
            let matchedId: String? = {
                if !report.actionItemId.isEmpty, actionItems.contains(where: { $0.id == report.actionItemId }) {
                    return report.actionItemId
                }
                return actionItems.first { item in
                    item.whitePaperId == report.id
                        || (isBriefSlides && Self.briefSlidesReportId(for: item.id) == report.id)
                        || (isBriefSheet && Self.briefSheetReportId(for: item.id) == report.id)
                        || (isBriefInfographic && Self.briefInfographicReportId(for: item.id) == report.id)
                        || (isBriefVideo && Self.briefVideoReportId(for: item.id) == report.id)
                }?.id
            }()
            if let itemId = matchedId, !isDismissedOrUndoneLocally(id: itemId) {
                if isBriefVideo {
                    applyBriefVideoReport(report, itemId: itemId)
                } else if isBriefInfographic {
                    applyBriefInfographicReport(report, itemId: itemId)
                } else if isBriefSheet {
                    applyBriefSheetReport(report, itemId: itemId)
                } else if isBriefSlides {
                    applyBriefSlidesReport(report, itemId: itemId)
                } else {
                    applyFetchedWhitePaper(report, itemId: itemId)
                }
                if report.status == .completed || report.status == .failed {
                    cancelPoll(.whitePaper, id: report.id)
                }
                if !report.isGeneratingGoogleSlides,
                   let slidesStatus = report.googleSlidesStatus,
                   slidesStatus == .completed || slidesStatus == .failed {
                    cancelPoll(.googleSlides, id: report.id)
                }
                if !report.isGeneratingGoogleSheet,
                   let sheetStatus = report.googleSheetStatus,
                   sheetStatus == .completed || sheetStatus == .failed {
                    cancelPoll(.googleSheet, id: report.id)
                }
                if !report.isGeneratingFullAudio,
                   let audioStatus = report.fullAudioStatus,
                   audioStatus == .completed || audioStatus == .failed {
                    cancelPoll(.fullAudio, id: report.id)
                }
                let infographicJustCompleted = report.hasCompletedInfographic && (
                    !prevMeta.wasCompletedInfographic
                        || (report.infographicAssetId != nil && report.infographicAssetId != prevMeta.infographicAssetId)
                        || report.resolvedInfographicVariants.count > prevMeta.infographicVariantCount
                )
                if infographicJustCompleted {
                    cancelPoll(.infographic, id: report.id)
                    let completedReportId = report.id
                    let completedInfoAssetId = report.infographicAssetId
                    Task { [weak self] in
                        guard let self else { return }
                        _ = try? await self.loadInfographicImageData(
                            reportId: completedReportId,
                            assetId: completedInfoAssetId,
                            forceRefresh: true
                        )
                    }
                    MeekerHaptics.actionApproved()
                    MeekerNotificationManager.shared.notifyInfographicReady(
                        report: report,
                        enabled: preferences.enableCompletionNotifications
                    )
                    let orient = (report.infographicOrientation ?? .portrait).shortName
                    showToast("\(orient) infographic ready!")
                }
                let videoJustCompleted = report.hasCompletedVideo && (
                    !prevMeta.wasCompletedVideo
                        || (report.videoAssetId != nil && report.videoAssetId != prevMeta.videoAssetId)
                        || report.resolvedVideoVariants.count > prevMeta.videoVariantCount
                )
                if videoJustCompleted {
                    cancelPoll(.video, id: report.id)
                    let completedReportId = report.id
                    let completedThumbAssetId = report.videoThumbnailAssetId
                    Task { [weak self] in
                        guard let self else { return }
                        _ = try? await self.loadVideoThumbnailData(
                            reportId: completedReportId,
                            assetId: completedThumbAssetId,
                            forceRefresh: true
                        )
                    }
                    MeekerHaptics.actionApproved()
                    if preferences.enableCompletionNotifications {
                        MeekerNotificationManager.shared.notifyVideoReady(
                            title: report.videoTitle ?? report.title,
                            mode: report.videoMode ?? .explainer,
                            durationLabel: report.formattedVideoDuration,
                            itemId: itemId,
                            reportId: report.id
                        )
                    }
                    showToast("Video ready!")
                }
                let parallaxJustCompleted = !report.isParallaxStoryRunning
                    && report.parallaxStoryStatus == WhitePaperParallaxStoryStatus.completed.rawValue
                    && (
                        !prevMeta.wasCompletedParallax
                            || (report.parallaxStoryActiveVariantId != nil
                                && report.parallaxStoryActiveVariantId != prevMeta.parallaxActiveVariantId)
                            || (report.parallaxStoryVariants?.count ?? 0) > prevMeta.parallaxVariantCount
                    )
                if parallaxJustCompleted {
                    cancelPoll(.parallaxStory, id: report.id)
                    MeekerHaptics.actionApproved()
                    showToast("2.5D Parallax Story ready!")
                } else if report.parallaxStoryStatus == WhitePaperParallaxStoryStatus.failed.rawValue {
                    cancelPoll(.parallaxStory, id: report.id)
                }
                let tutorialJustCompleted = !report.isTutorialRunning
                    && report.tutorialStatus == WhitePaperTutorialStatus.completed.rawValue
                    && (
                        !prevMeta.wasCompletedTutorial
                            || (report.tutorialActiveVariantId != nil
                                && report.tutorialActiveVariantId != prevMeta.tutorialActiveVariantId)
                            || (report.tutorialVariants?.count ?? 0) > prevMeta.tutorialVariantCount
                    )
                if tutorialJustCompleted {
                    cancelPoll(.tutorial, id: report.id)
                    MeekerHaptics.actionApproved()
                    showToast("Tutorial Guide ready!")
                } else if report.tutorialStatus == WhitePaperTutorialStatus.failed.rawValue {
                    cancelPoll(.tutorial, id: report.id)
                }
                let studyDeckJustCompleted = !report.isStudyDeckRunning
                    && report.studyDeckStatus == WhitePaperStudyDeckStatus.completed.rawValue
                    && (
                        !prevMeta.wasCompletedStudyDeck
                            || (report.studyDeckActiveVariantId != nil
                                && report.studyDeckActiveVariantId != prevMeta.studyDeckActiveVariantId)
                            || (report.studyDeckVariants?.count ?? 0) > prevMeta.studyDeckVariantCount
                    )
                if studyDeckJustCompleted {
                    cancelPoll(.studyDeck, id: report.id)
                    MeekerHaptics.actionApproved()
                    showToast("Study Deck ready!")
                    Task { [weak self] in
                        await self?.refreshDueStudyDecksSummary()
                    }
                } else if report.studyDeckStatus == WhitePaperStudyDeckStatus.failed.rawValue {
                    cancelPoll(.studyDeck, id: report.id)
                }
                let explainerJustCompleted = !report.isInteractiveExplainerRunning
                    && report.explainerStatus == WhitePaperExplainerStatus.completed.rawValue
                    && (
                        !prevMeta.wasCompletedExplainer
                            || (report.explainerActiveVariantId != nil
                                && report.explainerActiveVariantId != prevMeta.explainerActiveVariantId)
                            || (report.explainerVariants?.count ?? 0) > prevMeta.explainerVariantCount
                    )
                if explainerJustCompleted {
                    cancelPoll(.explainer, id: report.id)
                    MeekerHaptics.actionApproved()
                    showToast("Interactive Explainer ready!")
                } else if report.explainerStatus == WhitePaperExplainerStatus.failed.rawValue {
                    cancelPoll(.explainer, id: report.id)
                }
                let knowledgeMapJustCompleted = !report.isKnowledgeMapRunning
                    && report.knowledgeMapStatus == WhitePaperKnowledgeMapStatus.completed.rawValue
                    && (
                        !prevMeta.wasCompletedKnowledgeMap
                            || (report.knowledgeMapActiveVariantId != nil
                                && report.knowledgeMapActiveVariantId != prevMeta.knowledgeMapActiveVariantId)
                            || (report.knowledgeMapVariants?.count ?? 0) > prevMeta.knowledgeMapVariantCount
                    )
                if knowledgeMapJustCompleted {
                    cancelPoll(.knowledgeMap, id: report.id)
                    MeekerHaptics.actionApproved()
                    showToast("Knowledge Map ready!")
                } else if report.knowledgeMapStatus == WhitePaperKnowledgeMapStatus.failed.rawValue {
                    cancelPoll(.knowledgeMap, id: report.id)
                }
                let practiceExamJustCompleted = !report.isPracticeExamRunning
                    && report.practiceExamStatus == WhitePaperPracticeExamStatus.completed.rawValue
                    && (
                        !prevMeta.wasCompletedPracticeExam
                            || (report.practiceExamActiveVariantId != nil
                                && report.practiceExamActiveVariantId != prevMeta.practiceExamActiveVariantId)
                            || (report.practiceExamVariants?.count ?? 0) > prevMeta.practiceExamVariantCount
                    )
                if practiceExamJustCompleted {
                    cancelPoll(.practiceExam, id: report.id)
                    MeekerHaptics.actionApproved()
                    showToast("Practice Exam ready!")
                } else if report.practiceExamStatus == WhitePaperPracticeExamStatus.failed.rawValue {
                    cancelPoll(.practiceExam, id: report.id)
                }
                let decisionMatrixJustCompleted = !report.isDecisionMatrixRunning
                    && report.decisionMatrixStatus == WhitePaperDecisionMatrixStatus.completed.rawValue
                    && (
                        !prevMeta.wasCompletedDecisionMatrix
                            || (report.decisionMatrixActiveVariantId != nil
                                && report.decisionMatrixActiveVariantId != prevMeta.decisionMatrixActiveVariantId)
                            || (report.decisionMatrixVariants?.count ?? 0) > prevMeta.decisionMatrixVariantCount
                    )
                if decisionMatrixJustCompleted {
                    cancelPoll(.decisionMatrix, id: report.id)
                    MeekerHaptics.actionApproved()
                    showToast("Decision Matrix ready!")
                } else if report.decisionMatrixStatus == WhitePaperDecisionMatrixStatus.failed.rawValue {
                    cancelPoll(.decisionMatrix, id: report.id)
                }
                let wpVariantCount = report.whitePaperVariants?.count ?? 0
                let wpVariantJustCompleted = !report.isWhitePaperVariantRunning
                    && report.whitePaperVariantStatus == "completed"
                    && (
                        prevMeta.wasWhitePaperVariantRunning
                            || (report.whitePaperActiveVariantId != nil
                                && report.whitePaperActiveVariantId != prevMeta.wpActiveVariantId)
                            || wpVariantCount > prevMeta.wpVariantCount
                    )
                if wpVariantJustCompleted {
                    cancelPoll(.whitePaperVariant, id: report.id)
                    MeekerHaptics.actionApproved()
                    showToast("White Paper ready!")
                } else if report.whitePaperVariantStatus == "failed" {
                    cancelPoll(.whitePaperVariant, id: report.id)
                }
                let enrichJustCompleted = !report.isEnrichingResearch
                    && report.enrichStatus == "completed"
                    && prevMeta.wasEnrichingResearch
                if enrichJustCompleted {
                    cancelPoll(.enrichResearch, id: report.id)
                    MeekerHaptics.actionApproved()
                    showToast("Web research added to project!")
                } else if report.enrichStatus == "failed" {
                    cancelPoll(.enrichResearch, id: report.id)
                }
            } else {
                whitePaperReports[report.id] = report
                wpCache.saveReport(report)
            }

        case .sessionUpsert(let session):
            mergeRemoteSession(session)
            persistAndReloadWidgets()

        case .sessionDelete(let sessionId):
            invalidateRecall(for: sessionId)
            sessions.removeAll { $0.id == sessionId }
            persistAndReloadWidgets()

        case .preferencesUpdate(let remotePrefs):
            if mergeCloudPreferences(remotePrefs, allowUntouchedOverride: false) {
                persistAndReloadWidgets()
            }
        }
    }

    /// Persists an in-progress transcript into SharedStore before iOS suspends the app so unsaved drafts survive jetsam.
    /// Runs asynchronously inside a managed `UIBackgroundTaskIdentifier` so `@MainActor` never blocks on `flock()`
    /// and never holds an App Group file lock across iOS process suspension (`0xdead10cc`).
    func checkpointActiveDraft() {
        guard !speech.isRecording else { return }
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = captureDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty || !draft.isEmpty else { return }
        upsertActiveSessionRecord(rawText: trimmed)
        let bgKey = "meeker-checkpoint-draft"
        beginManagedBackgroundTask(key: bgKey)
        persistAndReloadWidgets(reloadWidgets: false, synchronous: false) { [weak self] in
            self?.endManagedBackgroundTask(key: bgKey)
        }
    }

    private func applyState(
        _ state: SharedStore.PersistedState,
        actionItemsOverride: [ActionItem]? = nil,
        shouldWarmReports: Bool = true
    ) {
        let resolvedActions = actionItemsOverride ?? state.actionItems
        self.sessions = state.sessions
        self.preferences = state.preferences
        self.cloudSettings = state.cloudSettings
        self.actionItems = resolvedActions
        if let candidate = state.activeFocusSession {
            let account = state.cloudSettings.userId
            self.activeFocusSession = FocusCheckpoint(candidate, accountID: account)
                .restore(accountID: account, actions: resolvedActions)
        } else {
            self.activeFocusSession = nil
        }
        self.dailyBriefing = state.dailyBriefing
        self.pendingMutations = state.pendingMutations
        self.lastActionsETag = nil
        self.lastAppliedStoreVersion = max(self.lastAppliedStoreVersion, state.stateVersion)
        self.persistVersionTracker.advance(to: state.stateVersion)
        applyHapticsPreference(state.preferences.enableHaptics)
        if shouldWarmReports {
            warmCachedReportsForResearchItems()
        }
    }

    private func applyHapticsPreference(_ enabled: Bool) {
        MeekerHaptics.isEnabled = enabled
        if !enabled {
            AppleHapticsEngine.shared.stopEngine()
        }
    }

    private func persistAndReloadWidgets(
        markLocalMutation: Bool = false,
        reloadWidgets: Bool = true,
        indexSpotlight: Bool = true,
        synchronous: Bool = false,
        completion: (@MainActor () -> Void)? = nil
    ) {
        localWriteRevision += 1
        if indexSpotlight && !storageUnavailable {
            SpotlightIndexer.shared.scheduleSync(sessions: sessions, actionItems: actionItems)
        }
        if markLocalMutation {
            userMutationRevision += 1
            lastActionsETag = nil
        }
        let sessionsSnap = sessions
        let actionsSnap = actionItems
        let prefsSnap = preferences
        let cloudSnap = cloudSettings
        let briefingSnap = dailyBriefing
        let pendingSnap = pendingMutations
        let studyNudgesSnap = studyReviewNudges
        let nowISO = markLocalMutation ? DateFormatting.isoString() : nil
        let storeRef = store
        let revision = localWriteRevision
        let expectedVersion = lastAppliedStoreVersion

        let applySnapshot: @Sendable (inout SharedStore.PersistedState, Bool) -> Void = { state, hadExternalUpdates in
            if hadExternalUpdates,
               AccountSession.key(for: state.cloudSettings) == AccountSession.key(for: cloudSnap) {
                // Preserve out-of-process WidgetKit / Siri / AppIntent mutations instead of clobbering them.
                let unionPending = Self.mergePendingMutations(primary: pendingSnap, external: state.pendingMutations)
                state.pendingMutations = unionPending
                state.actionItems = ActionSyncMerger.mergeActions(
                    local: actionsSnap,
                    remote: state.actionItems,
                    pendingMutations: unionPending
                )
                state.sessions = ActionSyncMerger.mergeSessions(local: sessionsSnap, remote: state.sessions)
                // Keep whichever Firebase ID token expires later if a widget refreshed it out-of-process.
                var mergedCloud = cloudSnap
                if let diskToken = state.cloudSettings.firebaseIdToken, !diskToken.isEmpty {
                    let diskExp = CloudSettings.decodeJWTExpiration(diskToken) ?? .distantPast
                    let appExp = cloudSnap.firebaseIdToken.flatMap(CloudSettings.decodeJWTExpiration) ?? .distantPast
                    if diskExp > appExp {
                        mergedCloud.firebaseIdToken = diskToken
                        if let diskRefresh = state.cloudSettings.firebaseRefreshToken, !diskRefresh.isEmpty {
                            mergedCloud.firebaseRefreshToken = diskRefresh
                        }
                        mergedCloud.firebaseTokenExpiresAtISO = state.cloudSettings.firebaseTokenExpiresAtISO
                    }
                }
                state.cloudSettings = mergedCloud
            } else {
                state.sessions = sessionsSnap
                state.actionItems = actionsSnap
                state.cloudSettings = cloudSnap
                state.pendingMutations = pendingSnap
            }
            state.preferences = prefsSnap
            state.dailyBriefing = briefingSnap
            state.studyNudges = studyNudgesSnap
            if let nowISO {
                state.lastLocalMutationAtISO = nowISO
            }
        }

        let versionTracker = persistVersionTracker
        if synchronous {
            // Finish queued snapshots before a synchronous commit.
            persistQueue.sync {}
            let effectiveExpected = versionTracker.latest(atLeast: expectedVersion)
            var priorFocusTiming: FocusActivityState?
            let persisted = storeRef.persistAppSnapshot(expectedVersion: effectiveExpected) { state, hadExternal in
                priorFocusTiming = state.activeFocusSession.map(FocusActivityState.init)
                applySnapshot(&state, hadExternal)
            }
            guard !persisted.isReadOnlySnapshot else {
                showToast("Couldn’t save changes on this device. Please try again.")
                completion?()
                return
            }
            versionTracker.advance(to: persisted.stateVersion)
            lastAppliedStoreVersion = max(lastAppliedStoreVersion, persisted.stateVersion)
            if priorFocusTiming != persisted.activeFocusSession.map(FocusActivityState.init) {
                #if !targetEnvironment(macCatalyst)
                ControlCenter.shared.reloadControls(ofKind: FocusWidgetTimeline.controlKind)
                #endif
            }
            completion?()
        } else {
            let bgAssertion = persistBackgroundAssertion
            bgAssertion.acquire()
            persistQueue.async { [weak self] in
                let persisted: SharedStore.PersistedState
                var mergedExternal = false
                var priorFocusTiming: FocusActivityState?
                do {
                    defer { bgAssertion.release() }
                    let effectiveExpected = versionTracker.latest(atLeast: expectedVersion)
                    persisted = storeRef.persistAppSnapshot(expectedVersion: effectiveExpected) { state, hadExternal in
                        priorFocusTiming = state.activeFocusSession.map(FocusActivityState.init)
                        mergedExternal = hadExternal
                        applySnapshot(&state, hadExternal)
                    }
                    if !persisted.isReadOnlySnapshot {
                        versionTracker.advance(to: persisted.stateVersion)
                        if priorFocusTiming != persisted.activeFocusSession.map(FocusActivityState.init) {
                            #if !targetEnvironment(macCatalyst)
                            ControlCenter.shared.reloadControls(ofKind: FocusWidgetTimeline.controlKind)
                            #endif
                        }
                    }
                }
                let version = persisted.stateVersion
                let failed = persisted.isReadOnlySnapshot
                let hadMerge = mergedExternal
                Task { @MainActor [weak self] in
                    defer { completion?() }
                    guard let self else { return }
                    guard !failed else {
                        if self.localWriteRevision == revision {
                            self.showToast("Couldn’t save changes on this device. Please try again.")
                        }
                        return
                    }
                    self.lastAppliedStoreVersion = max(self.lastAppliedStoreVersion, version)
                    if hadMerge && self.localWriteRevision == revision && persisted.cloudSettings.userId == self.cloudSettings.userId {
                        self.actionItems = persisted.actionItems
                        self.pendingMutations = persisted.pendingMutations
                    }
                }
            }
        }

        if reloadWidgets {
            scheduleWidgetTimelineReload()
        }
    }

    private nonisolated static func mergePendingMutations(
        primary: [PendingCloudMutation],
        external: [PendingCloudMutation]
    ) -> [PendingCloudMutation] {
        guard !external.isEmpty else { return primary }
        var merged = primary
        for ext in external {
            if !merged.contains(where: { $0.id == ext.id || ($0.itemId == ext.itemId && $0.kind == ext.kind) }) {
                merged = OfflineMutationQueue.enqueue(ext, into: merged)
            }
        }
        return merged
    }

    /// Updates Cloud / OAuth settings in memory and debounces persistence off-MainActor
    /// so keystroke-by-keystroke typing never triggers synchronous disk/Keychain writes.
    func updateCloudCredentialSetting(
        _ update: (inout CloudSettings) -> Void,
        immediate: Bool = false
    ) {
        update(&cloudSettings)
        credentialSettingsSaveTask?.cancel()
        credentialSettingsSaveTask = nil
        if immediate {
            persistAndReloadWidgets(reloadWidgets: false)
        } else {
            credentialSettingsSaveTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard !Task.isCancelled, let self else { return }
                self.credentialSettingsSaveTask = nil
                self.persistAndReloadWidgets(reloadWidgets: false)
            }
        }
    }

    /// Flushes any pending debounced Cloud / OAuth settings write immediately.
    func flushPendingCredentialSettingsSave() {
        guard let pending = credentialSettingsSaveTask else { return }
        pending.cancel()
        credentialSettingsSaveTask = nil
        persistAndReloadWidgets(reloadWidgets: false)
    }

    /// Coalesces rapid bursts of state saves into a single off-main-thread WidgetKit timeline reload.
    private func scheduleWidgetTimelineReload() {
        widgetReloadDebounceTask?.cancel()
        widgetReloadDebounceTask = Task(priority: .utility) {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    /// Coalesces rapid delete/complete bursts into a single Daily Briefing refresh so we don't fire
    /// N overlapping AI calls and redundant widget timeline reloads.
    private func scheduleBriefingRefresh(delay: Duration = .milliseconds(800)) {
        briefingDebounceTask?.cancel()
        briefingDebounceTask = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, let self else { return }
            await self.refreshBriefing()
        }
    }

    func showToast(_ message: String) {
        toastMessage = message
        UIAccessibility.post(notification: .announcement, argument: message)
        toastDismissTask?.cancel()
        toastDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            guard !Task.isCancelled, let self else { return }
            if self.toastMessage == message { self.toastMessage = nil }
            self.toastDismissTask = nil
        }
    }

    func dismissToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        toastMessage = nil
    }

    // MARK: - Focus Sprint Timer

    private func refreshFocusAlert() {
        focusAlertIssue = nil
        MeekerNotificationManager.shared.syncFocusAlert(activeFocusSession) { [weak self] message in
            self?.focusAlertIssue = message
        }
    }

    /// Return false only for a permission failure. Bind the response to the
    /// same session, even if a permission dialog outlasts its original view.
    func toggleFinishAlert(for id: UUID) async -> Bool {
        guard !requestingFocusAlert, let timer = activeFocusSession, timer.id == id,
              !timer.isFinished() else { return true }
        requestingFocusAlert = true
        defer { requestingFocusAlert = false }
        let enabling = !timer.alertEnabled
        if enabling {
            let allowed = await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
            guard activeFocusSession?.id == id else { return true }
            guard allowed else { return false }
        }
        guard let current = activeFocusSession, current.id == id, !current.isFinished(),
              current.alertEnabled != enabling else { return true }
        if await saveFocus(current.withFinishAlert(enabling)) { MeekerHaptics.lightTap() }
        return true
    }

    // Queue only the timer change behind previous reminder saves. A timer
    // control must not replace newer actions from a widget with a UI snapshot.
    private func saveFocus(_ next: FocusSessionState?) async -> Bool {
        guard !savingFocus else { return false }
        savingFocus = true
        defer { savingFocus = false }
        let account = cloudSettings.userId
        let generation = accountSession.generation
        let previous = activeFocusSession.map { FocusCheckpoint($0, accountID: account) }
        let storeRef = store
        let bgAssertion = persistBackgroundAssertion
        let versionTracker = persistVersionTracker
        bgAssertion.acquire()
        let (saved, changed): (SharedStore.PersistedState, Bool) = await withCheckedContinuation { continuation in
            persistQueue.async {
                defer { bgAssertion.release() }
                var applied = false
                let snapshot = storeRef.mutate { state in
                    applied = state.replaceFocus(previous, with: next, accountID: account)
                }
                if !snapshot.isReadOnlySnapshot {
                    versionTracker.advance(to: snapshot.stateVersion)
                }
                continuation.resume(returning: (snapshot, applied))
            }
        }
        guard generation == accountSession.generation, account == cloudSettings.userId else { return false }
        guard !saved.isReadOnlySnapshot else {
            showToast("Couldn’t save the timer. Please try again.")
            return false
        }
        lastAppliedStoreVersion = max(lastAppliedStoreVersion, saved.stateVersion)
        let current = saved.activeFocusSession.flatMap {
            FocusCheckpoint($0, accountID: account).restore(accountID: account, actions: actionItems)
        }
        guard saved.cloudSettings.userId == account else { return false }
        let previousTiming = activeFocusSession.map(FocusActivityState.init)
        activeFocusSession = current
        if previousTiming != current.map(FocusActivityState.init) {
            WidgetCenter.shared.reloadTimelines(ofKind: FocusWidgetTimeline.kind)
        }
        guard changed, current?.id == next?.id else {
            showToast("The reminder or timer has changed.")
            return false
        }
        return true
    }

    func startFocusSession(for item: ActionItem, minutes: Int = 25) async -> Bool {
        guard item.kind == .task, item.status == .created else { return false }
        let timer = FocusSessionState(itemId: item.id, itemTitle: item.title, durationSeconds: max(5, minutes) * 60)
        guard await saveFocus(timer), let active = activeFocusSession, active.id == timer.id else { return false }
        FocusLiveActivityManager.shared.reconcile(active, allowStart: true)
        MeekerHaptics.actionApproved()
        return true
    }

    func restartFocus(minutes: Int) async {
        guard let timer = activeFocusSession, let task = actionItems.first(where: { $0.id == timer.itemId }) else { return }
        _ = await startFocusSession(for: task, minutes: minutes)
    }

    func toggleFocusPause() async {
        guard let session = activeFocusSession, !session.isFinished() else { return }
        if await saveFocus(session.isPaused ? session.resumed() : session.paused()) { MeekerHaptics.lightTap() }
    }

    func extendFocusSession(minutes: Int = 5) async {
        guard let session = activeFocusSession else { return }
        if await saveFocus(session.extended(bySeconds: minutes * 60)) { MeekerHaptics.lightTap() }
    }

    func endFocusSession() async {
        if await saveFocus(nil) { MeekerHaptics.lightTap() }
    }

    func completeFocusedTask() async {
        guard let session = activeFocusSession, await saveFocus(nil),
              let item = actionItems.first(where: { $0.id == session.itemId }),
              item.kind == .task, item.status == .created else { return }
        await toggleTaskCompleted(item, playFocusCompletionHaptic: true)
    }

    private static func isLegacyOfflineStubAnswer(_ text: String?) -> Bool {
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return false }
        return t.hasPrefix("Connect Meeker Cloud Run for live Gemini Google Search grounding")
            || t.hasPrefix("In offline sandbox mode, grounded web searches")
    }

    func checkCloudHealthAndSync(forceIfInFlight: Bool = false) async {
        guard !isUITest else { return }
        defer { resolveProjectLink() }
        if isSyncingCloud {
            if forceIfInFlight {
                pendingResyncRequested = true
            }
            return
        }
        isSyncingCloud = true
        defer {
            isSyncingCloud = false
            if pendingResyncRequested {
                pendingResyncRequested = false
                if consecutiveResyncRetries < 3 {
                    consecutiveResyncRetries += 1
                    Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(600))
                        guard !Task.isCancelled, let self else { return }
                        await self.checkCloudHealthAndSync()
                    }
                } else {
                    consecutiveResyncRetries = 0
                }
            } else {
                consecutiveResyncRetries = 0
            }
        }

        let generation = accountSession.generation
        let pingStart = Date()
        // Run public /api/config probe in parallel with Firebase auth refresh so cloudReachable flips immediately.
        async let configTask = api.fetchConfig()
        await ensureFirebaseAuthSession()
        do {
            let cfg = try await configTask
            guard generation == accountSession.generation, !Task.isCancelled else { return }
            lastHealthLatencyMs = max(1, Int((Date().timeIntervalSince(pingStart) * 1000).rounded()))
            cloudConfig = cfg
            cloudReachable = true
            if let iosId = cfg.googleIosClientId, !iosId.isEmpty, cloudSettings.googleIosClientId.isEmpty {
                cloudSettings.googleIosClientId = iosId
            }

            // 1. Flush ALL queued local mutations (creates, deletes, completions, edits) BEFORE pulling Firestore.
            let syncRequest = accountSession.request(for: cloudSettings)
            await syncPendingMemories()
            guard accountSession.accepts(syncRequest, in: cloudSettings) else { return }
            let flushedCount = await flushPendingCloudMutations()
            guard accountSession.accepts(syncRequest, in: cloudSettings) else { return }
            if flushedCount > 0 {
                lastActionsETag = nil
            }

            // Snapshot user-mutation revision (NOT background SSE/poller persist ticks!) so active
            // studio pollers can never livelock foreground sync into an infinite refetch storm.
            let preFetchUserRevision = userMutationRevision
            let etagToSend = pendingMutations.isEmpty ? lastActionsETag : nil

            // 2. Fetch authoritative remote state from Firestore (conditional ETag skips 200 payload + merge when unchanged).
            var actionsResult: ConditionalActionsResponse?
            do {
                actionsResult = try await api.fetchActionsConditional(ifNoneMatch: etagToSend)
            } catch let apiErr as MeekerAPIError where apiErr.isUnauthorized {
                guard accountSession.accepts(syncRequest, in: cloudSettings) else { return }
                await ensureFirebaseAuthSession(forceRefresh: true)
                guard accountSession.accepts(syncRequest, in: cloudSettings) else { return }
                actionsResult = try? await api.fetchActionsConditional(ifNoneMatch: etagToSend)
            } catch {
                actionsResult = nil
            }
            guard accountSession.accepts(syncRequest, in: cloudSettings) else { return }
            let sessionsETagToSend = sessions.isEmpty ? nil : lastSessionsETag
            let reportsETagToSend = whitePaperReports.isEmpty ? nil : lastReportsETag
            let prefsETagToSend = lastPreferencesETag
            async let remoteSessionsTask = fetchSyncSlice {
                try await self.api.fetchSessionsConditional(limit: 100, ifNoneMatch: sessionsETagToSend)
            }
            async let remoteStatsTask = fetchSyncSlice { try await self.api.fetchMemoryStats() }
            async let remoteReportsTask = fetchSyncSlice {
                try await self.api.fetchWhitePaperReportsConditional(limit: 50, ifNoneMatch: reportsETagToSend)
            }
            async let remotePrefsTask = fetchSyncSlice {
                try await self.api.fetchPreferencesConditional(ifNoneMatch: prefsETagToSend)
            }
            var (sessionsRes, statsRes, reportsRes, prefsRes) = await (
                remoteSessionsTask,
                remoteStatsTask,
                remoteReportsTask,
                remotePrefsTask
            )
            if sessionsRes.unauthorized || statsRes.unauthorized || reportsRes.unauthorized || prefsRes.unauthorized {
                guard accountSession.accepts(syncRequest, in: cloudSettings) else { return }
                await ensureFirebaseAuthSession(forceRefresh: true)
                guard accountSession.accepts(syncRequest, in: cloudSettings) else { return }
                if sessionsRes.unauthorized {
                    sessionsRes = await fetchSyncSlice {
                        try await self.api.fetchSessionsConditional(limit: 100, ifNoneMatch: sessionsETagToSend)
                    }
                }
                if statsRes.unauthorized {
                    statsRes = await fetchSyncSlice { try await self.api.fetchMemoryStats() }
                }
                if reportsRes.unauthorized {
                    reportsRes = await fetchSyncSlice {
                        try await self.api.fetchWhitePaperReportsConditional(limit: 50, ifNoneMatch: reportsETagToSend)
                    }
                }
                if prefsRes.unauthorized {
                    prefsRes = await fetchSyncSlice {
                        try await self.api.fetchPreferencesConditional(ifNoneMatch: prefsETagToSend)
                    }
                }
            }
            let sessionsConditional = sessionsRes.value
            let remoteStats = statsRes.value
            let reportsConditional = reportsRes.value
            let prefsConditional = prefsRes.value

            guard accountSession.accepts(syncRequest, in: cloudSettings) else { return }
            if userMutationRevision != preFetchUserRevision {
                // User mutated state while GET was in flight — discard this stale snapshot and re-sync cleanly.
                pendingResyncRequested = true
                return
            }

            let trimmedDraft = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            var protectedSessionIds = Set(sessions.filter {
                $0.composerDraft != nil || $0.captureAnswers != nil || $0.pendingMemorySync == true
            }.map(\.id))
            if !trimmedDraft.isEmpty && (busyPlan || busySummary || trimmedDraft != lastSyncedTranscript) {
                protectedSessionIds.insert(activeSessionId)
            }

            if let actionsResult {
                if actionsResult.notModified {
                    if let refreshedTag = actionsResult.etag {
                        lastActionsETag = refreshedTag
                    }
                } else if let remoteActions = actionsResult.items {
                    lastActionsETag = actionsResult.etag
                    let previousAppleById: [String: (kind: ActionItemKind, appleId: String)] = Dictionary(
                        actionItems.compactMap { item in
                            guard let appleId = item.appleEventId, !appleId.isEmpty else { return nil }
                            return (item.id, (item.kind, appleId))
                        },
                        uniquingKeysWith: { first, _ in first }
                    )
                    // Firestore is the ONE authoritative source of truth: prune stale cross-UID, demo,
                    // and hard-deleted local ghosts while keeping pending offline creates & monotonic tombstones.
                    var merged = ActionSyncMerger.mergeActions(
                        local: actionItems,
                        remote: remoteActions,
                        pendingMutations: pendingMutations,
                        authoritativeRemote: true,
                        protectedSessionIds: protectedSessionIds
                    )
                    var appleToCleanup: [(kind: ActionItemKind, appleId: String)] = []
                    for idx in merged.indices {
                        if (merged[idx].status == .dismissed || merged[idx].status == .undone),
                           let old = previousAppleById[merged[idx].id] {
                            appleToCleanup.append(old)
                            merged[idx].appleEventId = nil
                        }
                    }
                    actionItems = merged
                    resumeBackgroundResearchPollersIfNeeded()

                    // Propagate ANY remaining local terminal divergence (.dismissed, .completed, .undone)
                    // straight to Firestore so client and backend converge 100% identically.
                    let divergent = ActionSyncMerger.computeDivergentMutationsToPush(
                        merged: merged,
                        remote: remoteActions
                    )
                    if !divergent.isEmpty {
                        var pushedAny = false
                        for push in divergent {
                            guard accountSession.accepts(syncRequest, in: cloudSettings) else { return }
                            do {
                                let res: ActionMutationResponse
                                switch push.kind {
                                case .dismiss:
                                    res = try await performAuthedCloudCall {
                                        try await self.api.patchAction(id: push.itemId, patch: ActionItemPatch(status: .dismissed))
                                    }
                                case .undo:
                                    res = try await performAuthedCloudCall {
                                        try await self.api.undoAction(id: push.itemId)
                                    }
                                case .complete:
                                    res = try await performAuthedCloudCall {
                                        try await self.api.completeAction(id: push.itemId, completed: true)
                                    }
                                default:
                                    continue
                                }
                                guard accountSession.accepts(syncRequest, in: cloudSettings) else { return }
                                if let serverItem = res.item {
                                    replaceItem(serverItem)
                                }
                                pushedAny = true
                            } catch {
                                if error is CancellationError || !accountSession.accepts(syncRequest, in: cloudSettings) {
                                    break
                                }
                                if !isClientDropError(error) {
                                    queueOfflineMutation(itemId: push.itemId, kind: push.kind)
                                }
                            }
                        }
                        guard accountSession.accepts(syncRequest, in: cloudSettings) else { return }
                        if pushedAny {
                            lastActionsETag = nil
                            persistAndReloadWidgets(reloadWidgets: false)
                        }
                    }
                    if !appleToCleanup.isEmpty {
                        let cleanupList = appleToCleanup
                        Task {
                            for entry in cleanupList {
                                await self.removeAppleItem(kind: entry.kind, identifier: entry.appleId)
                            }
                        }
                    }
                }
            }
            guard accountSession.accepts(syncRequest, in: cloudSettings) else { return }
            if let reportsConditional {
                if reportsConditional.notModified {
                    if let refreshedTag = reportsConditional.etag {
                        lastReportsETag = refreshedTag
                    }
                } else if let remoteReports = reportsConditional.reports {
                    lastReportsETag = reportsConditional.etag
                    hydrateReportsFromCloud(remoteReports)
                }
            }
            resumeBackgroundResearchPollersIfNeeded()
            if let sessionsConditional {
                if sessionsConditional.notModified {
                    if let refreshedTag = sessionsConditional.etag {
                        lastSessionsETag = refreshedTag
                    }
                } else if let remoteSessions = sessionsConditional.sessions {
                    lastSessionsETag = sessionsConditional.etag
                    let previous = sessions
                    sessions = ActionSyncMerger.mergeSessions(
                        local: sessions,
                        remote: remoteSessions,
                        authoritativeRemote: true,
                        protectedSessionIds: protectedSessionIds
                    )
                    for record in sessions {
                        if let edited = record.memoryEditedAt, let old = previous.first(where: { $0.id == record.id }),
                           edited > (old.memoryEditedAt ?? "") {
                            applyCorrection(record)
                        }
                    }
                }
            }
            if let prefsConditional {
                if prefsConditional.notModified {
                    if let refreshedTag = prefsConditional.etag {
                        lastPreferencesETag = refreshedTag
                    }
                } else if let remotePrefs = prefsConditional.preferences {
                    lastPreferencesETag = prefsConditional.etag
                    mergeCloudPreferences(remotePrefs)
                }
            }
            let localStats = ActionSyncMerger.computeLocalMemoryStats(
                sessions: sessions,
                actionItems: actionItems,
                memoryBankConfigured: cfg.agentEngineId != nil
            )
            if let remoteStats, remoteStats.sessionCount >= localStats.sessionCount {
                memoryStats = remoteStats
            } else {
                memoryStats = localStats
            }
            refreshLocalConflicts()
            syncLocalBriefingWithCurrentActions()
            let now = Date()
            lastCloudSyncAt = now
            cloudSettings.lastSyncISO = DateFormatting.isoString(now)
            persistAndReloadWidgets()
            // Run slower secondary enrichments (AI briefing, EventKit reminders, legacy stub repair)
            // non-blockingly so core synced actions/tasks/research appear immediately.
            Task { [weak self] in
                guard let self, self.accountSession.accepts(syncRequest, in: self.cloudSettings) else { return }
                await self.refreshBriefing()
            }
            Task { [weak self] in
                guard let self, self.accountSession.accepts(syncRequest, in: self.cloudSettings) else { return }
                await self.refreshDueStudyDecksSummary()
            }
            Task { [weak self] in
                guard let self, self.accountSession.accepts(syncRequest, in: self.cloudSettings) else { return }
                await self.refreshAppleReminders(promptIfNeeded: false)
                guard self.accountSession.accepts(syncRequest, in: self.cloudSettings) else { return }
                await self.healLegacyOfflineResearchStubs()
            }
        } catch {
            guard generation == accountSession.generation, !Task.isCancelled else { return }
            cloudReachable = false
            lastHealthLatencyMs = nil
            memoryStats = ActionSyncMerger.computeLocalMemoryStats(sessions: sessions, actionItems: actionItems)
            buildLocalBriefingFallback()
        }
    }

    /// Automatically repairs any older research cards previously stamped with the offline placeholder stub.
    private func healLegacyOfflineResearchStubs() async {
        let broken = actionItems.filter {
            $0.kind == .searchQuery
                && $0.status != .dismissed
                && $0.status != .undone
                && Self.isLegacyOfflineStubAnswer($0.condensedAnswer)
        }
        guard !broken.isEmpty else { return }
        for item in broken.prefix(3) {
            await rerunResearch(item, depth: .brief)
        }
    }

    private func isDismissedOrUndoneLocally(id: String) -> Bool {
        guard let current = actionItems.first(where: { $0.id == id }) else { return false }
        return current.status == .dismissed || current.status == .undone
    }

    @discardableResult
    func clearExportedPDFCache() async -> Int {
        let removed = await ResearchPDFExporter.clearExportCacheAsync()
        MeekerHaptics.lightTap()
        if removed > 0 {
            showToast("Cleared \(removed) cached PDF export\(removed == 1 ? "" : "s").")
        } else {
            showToast("Export PDF cache is already empty.")
        }
        return removed
    }

    private func ensureFirebaseAuthSession(forceRefresh: Bool = false) async {
        guard !isUITest, !Task.isCancelled else { return }
        // Single-flight coalescing prevents concurrent cold-launch/resume callers from spawning
        // duplicate anonymous Firebase UIDs or 401 token-refresh storms.
        if let existing = activeAuthRefreshTask {
            if !forceRefresh || activeAuthRefreshIsForced {
                await existing.value
                return
            }
            await existing.value
            guard !Task.isCancelled else { return }
        }
        activeAuthRefreshIsForced = forceRefresh
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performFirebaseAuthSessionRefresh(forceRefresh: forceRefresh)
        }
        activeAuthRefreshTask = task
        defer {
            if activeAuthRefreshTask == task {
                activeAuthRefreshTask = nil
                activeAuthRefreshIsForced = false
            }
        }
        await task.value
    }

    private func performFirebaseAuthSessionRefresh(forceRefresh: Bool) async {
        guard !isUITest, !Task.isCancelled else { return }
        let request = accountSession.request(for: cloudSettings)
        // Transparently refresh Google Workspace access token when near expiry.
        if (forceRefresh || cloudSettings.needsGoogleTokenRefresh()),
           let gRefresh = cloudSettings.googleRefreshToken, !gRefresh.isEmpty,
           !cloudSettings.googleIosClientId.isEmpty {
            if let refreshedGoogle = try? await GoogleAuthManager.shared.refreshGoogleAccessToken(
                refreshToken: gRefresh,
                clientId: cloudSettings.googleIosClientId
            ) {
                guard accountSession.accepts(request, in: cloudSettings),
                      cloudSettings.googleRefreshToken == gRefresh else { return }
                cloudSettings.googleAccessToken = refreshedGoogle.accessToken
                cloudSettings.googleTokenExpiresAtISO = DateFormatting.isoString(
                    Date().addingTimeInterval(TimeInterval(max(300, refreshedGoogle.expiresIn - 60)))
                )
                persistAndReloadWidgets(reloadWidgets: false, indexSpotlight: false)
            }
        }

        guard accountSession.accepts(request, in: cloudSettings) else { return }
        var key = cloudSettings.firebaseWebApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if key.isEmpty {
            loadBundledFirebasePlistDefaults()
            key = cloudSettings.firebaseWebApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !key.isEmpty else { return }

        // 1. Cross-device Apple continuity: if this device is still in Guest / Anonymous mode and the user
        // hasn't explicitly signed out this device, automatically restore their verified Google Meeker
        // identity from iCloud Keychain BEFORE creating or continuing a separate anonymous guest bucket.
        if !isSigningInWithGoogle && cloudSettings.isGuestSession && !cloudSettings.suppressAutoCloudIdentityRestore {
            if await tryRestoreIdentityFromICloudKeychain(firebaseWebApiKey: key) {
                return
            }
        }

        guard accountSession.accepts(request, in: cloudSettings) else { return }
        // If already signed in with a verified non-anonymous account, keep iCloud Keychain seeded for
        // any new iPhone/iPad installed under the same Apple ID.
        if cloudSettings.isCloudAccountSignedIn {
            mirrorCloudIdentityToICloudKeychainIfVerified()
        }

        guard forceRefresh || cloudSettings.needsFirebaseTokenRefresh() else { return }

        if let refresh = cloudSettings.firebaseRefreshToken, !refresh.isEmpty {
            if let refreshed = try? await GoogleAuthManager.shared.refreshFirebaseIdToken(refreshToken: refresh, firebaseWebApiKey: key) {
                guard accountSession.accepts(request, in: cloudSettings),
                      cloudSettings.firebaseRefreshToken == refresh else { return }
                let resolvedExpiry = CloudSettings.decodeJWTExpiration(refreshed.idToken)
                    ?? Date().addingTimeInterval(55 * 60)
                let userChanged = cloudSettings.userId != refreshed.userId
                cloudSettings.firebaseIdToken = refreshed.idToken
                cloudSettings.firebaseRefreshToken = refreshed.refreshToken
                cloudSettings.firebaseTokenExpiresAtISO = DateFormatting.isoString(resolvedExpiry)
                cloudSettings.userId = refreshed.userId
                persistAndReloadWidgets(reloadWidgets: userChanged, indexSpotlight: userChanged)
                mirrorCloudIdentityToICloudKeychainIfVerified()
                return
            }
        }
        guard accountSession.accepts(request, in: cloudSettings) else { return }
        // Never overwrite a signed-in Google user with a random anonymous UID on a transient refresh error.
        let hasGoogleIdentity = cloudSettings.isGoogleConnected || !(cloudSettings.userEmail ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if !hasGoogleIdentity && (forceRefresh || cloudSettings.firebaseIdToken == nil || cloudSettings.firebaseIdToken?.isEmpty == true) {
            if let anon = try? await GoogleAuthManager.shared.signInAnonymously(firebaseWebApiKey: key) {
                guard accountSession.accepts(request, in: cloudSettings) else { return }
                let resolvedExpiry = CloudSettings.decodeJWTExpiration(anon.idToken)
                    ?? Date().addingTimeInterval(55 * 60)
                let userChanged = cloudSettings.userId != anon.userId
                cloudSettings.firebaseIdToken = anon.idToken
                cloudSettings.firebaseRefreshToken = anon.refreshToken
                cloudSettings.firebaseTokenExpiresAtISO = DateFormatting.isoString(resolvedExpiry)
                cloudSettings.userId = anon.userId
                persistAndReloadWidgets(reloadWidgets: userChanged, indexSpotlight: userChanged)
            }
        }
    }

    private func mirrorCloudIdentityToICloudKeychainIfVerified() {
        guard cloudSettings.isCloudAccountSignedIn,
              cloudSettings.firebaseSignInProvider != "anonymous",
              let fbRefresh = cloudSettings.firebaseRefreshToken, !fbRefresh.isEmpty,
              !cloudSettings.userId.isEmpty, cloudSettings.userId != "sandbox_user" else {
            return
        }
        let serverToSync: String? = {
            let trimmed = cloudSettings.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("https://") else { return nil }
            return trimmed
        }()
        let record = CloudIdentitySyncRecord(
            userId: cloudSettings.userId,
            userEmail: cloudSettings.userEmail,
            userDisplayName: cloudSettings.userDisplayName,
            firebaseRefreshToken: fbRefresh,
            googleRefreshToken: cloudSettings.googleRefreshToken,
            serverURL: serverToSync
        )
        identityMirrorTask?.cancel()
        identityMirrorTask = Task.detached(priority: .utility) {
            guard !Task.isCancelled else { return }
            let existing = ICloudKeychainIdentitySync.shared.read()
            if existing?.userId == record.userId,
               existing?.firebaseRefreshToken == record.firebaseRefreshToken,
               existing?.googleRefreshToken == record.googleRefreshToken,
               existing?.userEmail == record.userEmail,
               existing?.userDisplayName == record.userDisplayName,
               existing?.serverURL == record.serverURL {
                return
            }
            _ = ICloudKeychainIdentitySync.shared.write(record)
        }
    }

    private func tryRestoreIdentityFromICloudKeychain(firebaseWebApiKey: String) async -> Bool {
        let request = accountSession.request(for: cloudSettings)
        let initialGoogleRefresh = cloudSettings.googleRefreshToken
        guard !cloudSettings.suppressAutoCloudIdentityRestore,
              let synced = ICloudKeychainIdentitySync.shared.read(),
              !synced.firebaseRefreshToken.isEmpty else {
            return false
        }

        let previousAnonToken: String? = cloudSettings.firebaseSignInProvider == "anonymous"
            ? cloudSettings.firebaseIdToken
            : nil
        let previousUserId = cloudSettings.userId

        guard let refreshed = try? await GoogleAuthManager.shared.refreshFirebaseIdToken(
            refreshToken: synced.firebaseRefreshToken,
            firebaseWebApiKey: firebaseWebApiKey
        ) else {
            return false
        }
        guard StagedCloudIdentityRestore.canCommit(
            session: accountSession,
            request: request,
            in: cloudSettings,
            initialGoogleRefreshToken: initialGoogleRefresh
        ),
        var staged = StagedCloudIdentityRestore.stage(
            current: cloudSettings,
            request: request,
            initialGoogleRefreshToken: initialGoogleRefresh,
            synced: synced,
            refreshedIdToken: refreshed.idToken,
            refreshedRefreshToken: refreshed.refreshToken,
            refreshedUserId: refreshed.userId
        ) else {
            return false
        }

        if let gRefresh = synced.googleRefreshToken, !gRefresh.isEmpty,
           !staged.stagedSettings.googleIosClientId.isEmpty,
           let refreshedGoogle = try? await GoogleAuthManager.shared.refreshGoogleAccessToken(
               refreshToken: gRefresh,
               clientId: staged.stagedSettings.googleIosClientId
           ) {
            staged = staged.applyingGoogleAccessToken(
                .init(accessToken: refreshedGoogle.accessToken, expiresIn: refreshedGoogle.expiresIn)
            )
        }

        guard staged.canCommit(in: cloudSettings, session: accountSession) else {
            return false
        }
        cloudSettings = staged.stagedSettings

        let restored = accountSession.request(for: cloudSettings)
        iCloudIdentityRestored = true
        dismissedGuestSyncBanner = false
        lastActionsETag = nil
        persistAndReloadWidgets()
        mirrorCloudIdentityToICloudKeychainIfVerified()

        if let anonToken = previousAnonToken, !anonToken.isEmpty, previousUserId != refreshed.userId {
            try? await performAuthedCloudCall {
                try await self.api.mergeAnonymousAccount(previousFirebaseIdToken: anonToken)
            }
        }

        guard accountSession.accepts(restored, in: cloudSettings) else { return false }
        if let label = cloudSettings.userEmail ?? cloudSettings.userDisplayName {
            showToast("Synced Meeker account (\(label)) via iCloud Keychain.")
        }
        return true
    }

    /// Merges cloud preferences into this device when remote settings are newer, while keeping
    /// device-specific Apple hardware preferences (local timezone & local Reminders list ID) intact.
    @discardableResult
    private func mergeCloudPreferences(_ remote: UserPreferences, allowUntouchedOverride: Bool = true) -> Bool {
        let localUntouched = allowUntouchedOverride && sessions.isEmpty && actionItems.isEmpty
        let result = PreferencesSyncMerger.merge(
            local: preferences,
            remote: remote,
            localUntouched: localUntouched
        )
        guard result.didApply else { return false }
        preferences = result.preferences
        applyHapticsPreference(preferences.enableHaptics)
        if result.briefingScheduleChanged {
            syncMorningBriefingLocally()
        }
        return true
    }

    // MARK: - Deep Linking (from Interactive Widgets, Lock Screen, Control Center)

    func handleDeepLink(_ url: URL) {
        if url.isFileURL {
            Task { await importExternalFileURLs([url]) }
            return
        }
        guard url.scheme == "meeker" else { return }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        func value(_ name: String) -> String? { query?.first { $0.name == name }?.value }
        let bucket = value("bucket")?.lowercased()
        let id = value("id")
        if AppleCommandRoute.clearsPresentedContext(for: url) {
            showSettings = false
            deepLinkedResearchItem = nil
            requestedProjectID = nil
        }
        switch url.host {
        case "capture" where id == nil && bucket != "review":
            selectedTab = .capture
            let action = value("action")?.lowercased()
            if action == "new" {
                archiveAndStartNewSession()
            } else if action == "toggle-voice" {
                if pendingRetryAudioURL == nil {
                    Task { await toggleRecording() }
                }
            } else if action == "live" {
                requestedCaptureOverlay = .openLiveCompanion
            } else if action == "snap-tutor" {
                requestedCaptureOverlay = .openSnapTutor
            } else if action == "meeting" {
                requestedCaptureOverlay = .openMeetingMode
            } else if action == "stop", speech.isRecording {
                Task { await toggleRecording() }
            } else if value("autostart") == "true", !speech.isRecording, pendingRetryAudioURL == nil {
                Task { await toggleRecording() }
            }
        case "focus":
            if value("action")?.lowercased() == "toggle" {
                if activeFocusSession != nil {
                    Task { await toggleFocusPause() }
                }
            } else {
                requestedTodayBucket = "today"
                selectedTab = .today
            }
        case "today", "inbox", "capture", "research", "projects", "review":
            if bucket == "research" || url.host == "projects" || url.host == "research" {
                selectedTab = .projects
                requestedProjectID = id
                resolveProjectLink()
            } else if bucket == "review" || url.host == "review" || url.host == "capture" {
                if let target = actionItems.first(where: { item in
                    if let id { return item.id == id }
                    return item.status == .pending && !item.isAnyBackgroundJobActive
                }) {
                    reviewInCapture(target)
                } else {
                    selectedTab = .memory
                }
            } else {
                if let appleReminderId = value("appleReminderId"), !appleReminderId.isEmpty {
                    requestedTodayBucket = "apple-reminder:\(appleReminderId)"
                } else if let appleEventId = value("appleEventId"), !appleEventId.isEmpty {
                    let eventStart = value("eventStart") ?? ""
                    requestedTodayBucket = "apple-event:\(appleEventId)|\(eventStart)"
                } else {
                    requestedTodayBucket = id.map { "item:\($0)" } ?? bucket ?? "today"
                }
                selectedTab = .today
            }
        case "memory":
            selectedTab = .memory
            if let sessionId = AppleCommandRoute.memorySessionID(from: url) {
                requestedMemorySessionId = sessionId
            } else if value("focus")?.lowercased() == "search" {
                memorySearchFocusNonce &+= 1
            }
        case "quick-switcher":
            showQuickSwitcher = true
        case "settings":
            showSettings = true
        default:
            break
        }
    }

    // MARK: - Voice Capture & Debounced Live ADK Pipeline

    // The composer stays separate from the committed transcript until Send.
    var captureAnswers: [String: String] = [:]
    var captureMathCards: [String: LiveMathExpression] = [:]
    var captureVisualCards: [String: LiveGeneratedImage] = [:]
    var captureAssistantStatus: String?
    var captureComposerMode: CaptureIntent.CaptureComposerMode = .chat
    var stagedCaptureAttachments: [CaptureStagedAttachment] = []
    var busyIngestingCaptureAttachments = false

    private func resetCaptureConversationState() {
        captureAnswers = [:]
        captureMathCards = [:]
        captureVisualCards = [:]
        captureAssistantStatus = nil
        captureComposerMode = .chat
        stagedCaptureAttachments = []
        busyIngestingCaptureAttachments = false
    }

    @discardableResult
    func stageCaptureAttachments(
        _ incoming: [CaptureStagedAttachment],
        errors: [String] = []
    ) -> Int {
        let outcome = CaptureStagedAttachmentLoader.merge(
            existing: stagedCaptureAttachments,
            incoming: incoming
        )
        stagedCaptureAttachments = outcome.merged
        if outcome.addedCount > 0 {
            MeekerHaptics.lightTap()
        }
        if let firstError = errors.first {
            MeekerHaptics.warning()
            showToast(firstError)
        } else if outcome.droppedForCap > 0 {
            showToast("Attached up to \(CaptureStagedAttachment.maxAttachments) files per message.")
        } else if outcome.addedCount == 0 && outcome.skippedDuplicates > 0 {
            showToast(outcome.skippedDuplicates == 1 ? "That file is already attached." : "Those files are already attached.")
        }
        return outcome.addedCount
    }

    func removeStagedCaptureAttachment(id: UUID) {
        stagedCaptureAttachments.removeAll { $0.id == id }
        MeekerHaptics.lightTap()
    }

    func clearStagedCaptureAttachments() {
        guard !stagedCaptureAttachments.isEmpty else { return }
        stagedCaptureAttachments = []
        MeekerHaptics.lightTap()
    }

    func submitCaptureMessage(_ message: String) async {
        if !stagedCaptureAttachments.isEmpty {
            await submitCaptureAttachments(prompt: message)
            return
        }
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        dismissUndoClearBanner()
        let existing = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        transcript = existing.isEmpty ? text : existing + "\n\n" + text
        proofResult = nil
        await processCaptureTurn(text)
    }

    /// Creates a brand-new Project from one or more staged Capture attachments (PDFs, PPTX, DOCX,
    /// images, audio, Markdown/text) and kicks off any Studio artifact requested in `prompt`
    /// (e.g. "create a slide deck based on this pdf").
    func submitCaptureAttachments(prompt rawPrompt: String) async {
        guard !busyIngestingCaptureAttachments else { return }
        let attachments = stagedCaptureAttachments
        guard !attachments.isEmpty else { return }

        let trimmedPrompt = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard hasCloudURL() else {
            MeekerHaptics.warning()
            if captureDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !trimmedPrompt.isEmpty {
                captureDraft = trimmedPrompt
            }
            showToast("Connect your Meeker server in Settings to create projects from files.")
            return
        }

        let plan = CaptureAttachmentIntent.parse(trimmedPrompt)
        let turnText = CaptureAttachmentIntent.formatTurnTranscript(
            prompt: trimmedPrompt,
            fileNames: attachments.map(\.fileName)
        )
        let previousTranscript = transcript
        let sessionId = activeSessionId
        let accountReq = accountSession.request(for: cloudSettings)

        dismissUndoClearBanner()
        debounceTask?.cancel()
        pendingSince = nil
        activePipelineTask?.cancel()
        pipelineGeneration += 1

        stagedCaptureAttachments = []
        let existing = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        transcript = existing.isEmpty ? turnText : existing + "\n\n" + turnText
        proofResult = nil
        busyIngestingCaptureAttachments = true
        captureAssistantStatus = attachments.count == 1
            ? "Reading \(attachments[0].fileName)…"
            : "Reading 1 of \(attachments.count) files (\(attachments[0].fileName))…"

        defer {
            if activeSessionId == sessionId {
                busyIngestingCaptureAttachments = false
                captureAssistantStatus = nil
            }
        }

        // Normalize HEIC/HEIF photos to JPEG off the main actor before upload.
        let preparedAttachments = await Self.normalizeCaptureAttachmentsForUpload(attachments)

        guard accountSession.accepts(accountReq, in: cloudSettings) else { return }

        let first = preparedAttachments[0]
        let firstPayload = first.apiPayload
        var createdItem: ActionItem
        var latestReport: WhitePaperReport

        do {
            let ingested = try await ingestUserSource(
                kind: firstPayload.kind,
                fileName: firstPayload.fileName,
                mimeType: firstPayload.mimeType,
                dataBase64: firstPayload.dataBase64,
                text: firstPayload.text,
                title: nil,
                instructions: plan.instructions
            )
            createdItem = ingested.item
            latestReport = ingested.report
        } catch {
            guard accountSession.accepts(accountReq, in: cloudSettings) else { return }
            if activeSessionId == sessionId {
                transcript = previousTranscript
                stagedCaptureAttachments = attachments
                if captureDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !trimmedPrompt.isEmpty {
                    captureDraft = trimmedPrompt
                }
            }
            showToast("Could not create project from \(first.fileName): \(error.localizedDescription)")
            return
        }

        guard accountSession.accepts(accountReq, in: cloudSettings) else { return }

        var failedExtraFiles: [String] = []
        let extraAttachments = Array(preparedAttachments.dropFirst())
        if !extraAttachments.isEmpty {
            if activeSessionId == sessionId {
                captureAssistantStatus = extraAttachments.count == 1
                    ? "Attaching 2 of \(preparedAttachments.count) (\(extraAttachments[0].fileName))…"
                    : "Attaching \(extraAttachments.count) more files in parallel…"
            }
            let batch = await attachPreparedSourcesWithBoundedConcurrency(
                extraAttachments,
                to: createdItem,
                reportId: latestReport.id,
                maxConcurrent: 2
            ) { [weak self] completed, total, upcoming in
                guard let self, self.activeSessionId == sessionId else { return }
                if completed < total {
                    let suffix = upcoming.map { " (\($0))" } ?? ""
                    self.captureAssistantStatus = "Attached \(completed + 1) of \(total + 1) files\(suffix)…"
                }
            }
            if let rep = batch.latestReport {
                latestReport = rep
            }
            if let updated = actionItems.first(where: { $0.id == createdItem.id }) {
                createdItem = updated
            }
            failedExtraFiles = batch.failedNames
        }

        // Anchor the newly created project to this Capture turn and session so it renders inline
        // in the conversation thread with live progress and an "Open project" button.
        if var synced = actionItems.first(where: { $0.id == createdItem.id }) {
            if let reqKind = plan.requestedArtifactKind, synced.requestedArtifact == nil {
                synced.requestedArtifact = reqKind
            }
            if synced.sourceText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false
                || !turnText.localizedCaseInsensitiveContains(synced.sourceText ?? "") {
                synced.sourceText = first.fileName
            }
            replaceItem(synced)
            createdItem = synced
        }
        if activeSessionId == sessionId {
            lastPlannedText = transcript
            lastSentText = transcript
            checkpointActiveDraft()
            if let idx = sessions.firstIndex(where: { $0.id == sessionId }),
               !sessions[idx].actionItemIds.contains(createdItem.id) {
                sessions[idx].actionItemIds.append(createdItem.id)
                persistAndReloadWidgets()
            }
        }

        let attachedCount = preparedAttachments.count - failedExtraFiles.count
        let sourceSummaryLabel = attachedCount == 1
            ? first.fileName
            : "\(attachedCount) files"

        var launchedArtifacts: [PeerArtifactKind] = []
        var failedArtifacts: [(kind: PeerArtifactKind, error: String)] = []

        if !plan.artifacts.isEmpty {
            for (idx, artifact) in plan.artifacts.enumerated() {
                if activeSessionId == sessionId {
                    captureAssistantStatus = plan.artifacts.count == 1
                        ? "Starting \(artifact.displayName)…"
                        : "Starting \(idx + 1) of \(plan.artifacts.count): \(artifact.displayName)…"
                }
                do {
                    let currentReport = whitePaperReports[latestReport.id] ?? latestReport
                    let currentItem = actionItems.first(where: { $0.id == createdItem.id }) ?? createdItem
                    try await launchCaptureAttachmentArtifact(
                        plan: plan,
                        artifact: artifact,
                        item: currentItem,
                        report: currentReport
                    )
                    launchedArtifacts.append(artifact)
                } catch {
                    failedArtifacts.append((artifact, error.localizedDescription))
                }
            }
            if !failedArtifacts.isEmpty {
                MeekerHaptics.warning()
                if launchedArtifacts.isEmpty, let firstFail = failedArtifacts.first {
                    showToast("Project created, but couldn’t start \(firstFail.kind.displayName): \(firstFail.error)")
                } else {
                    let failedNames = failedArtifacts.map(\.kind.displayName).joined(separator: ", ")
                    showToast("Project created, but couldn’t start: \(failedNames).")
                }
            }
        }

        let artifactLaunchSucceeded = !launchedArtifacts.isEmpty

        guard accountSession.accepts(accountReq, in: cloudSettings) else { return }

        if activeSessionId == sessionId {
            var summaryParts: [String] = []
            if !plan.artifacts.isEmpty {
                let launchedLabels = launchedArtifacts.map { kind -> String in
                    let countNote = (kind == .slides && plan.slideCount != nil) ? " (\(plan.slideCount!) slides)" : ""
                    return "\(kind.displayName)\(countNote)"
                }
                if !launchedLabels.isEmpty {
                    let joined = launchedLabels.count == 2
                        ? "\(launchedLabels[0]) & \(launchedLabels[1])"
                        : launchedLabels.joined(separator: ", ")
                    summaryParts.append("Created project “\(createdItem.title)” from \(sourceSummaryLabel) and started \(joined).")
                } else if let firstFail = failedArtifacts.first {
                    summaryParts.append("Created project “\(createdItem.title)” from \(sourceSummaryLabel), but couldn’t start \(firstFail.kind.displayName): \(firstFail.error).")
                }
                if !launchedLabels.isEmpty && !failedArtifacts.isEmpty {
                    let failedList = failedArtifacts.map { "\($0.kind.displayName) (\($0.error))" }.joined(separator: ", ")
                    summaryParts.append("Couldn’t start: \(failedList).")
                }
            } else {
                summaryParts.append("Created project “\(createdItem.title)” from \(sourceSummaryLabel).")
            }
            if !failedExtraFiles.isEmpty {
                summaryParts.append("Couldn’t attach: \(failedExtraFiles.joined(separator: ", ")).")
            }
            captureAnswers[turnText] = summaryParts.joined(separator: " ")
            lastPlannedText = transcript
            lastSentText = transcript
            checkpointActiveDraft()
        }

        let freshItem = actionItems.first(where: { $0.id == createdItem.id }) ?? createdItem
        openProject(freshItem, initialLaunch: artifactLaunchSucceeded ? .tab(.artifacts) : .defaultTab)
    }

    private func launchCaptureAttachmentArtifact(
        plan: CaptureAttachmentPlan,
        artifact: PeerArtifactKind,
        item: ActionItem,
        report: WhitePaperReport
    ) async throws {
        switch artifact {
        case .slides:
            try await startGoogleSlidesDeck(
                for: item,
                report: report,
                style: nil,
                visualTheme: nil,
                createNewVariant: nil,
                deckMode: plan.slideDeckMode,
                targetSlideCount: plan.slideCount,
                audience: nil,
                instructions: plan.instructions,
                force: false
            )
        case .whitePaper:
            await generateWhitePaperVariant(
                for: report.id,
                style: report.style.rawValue,
                editorialVoice: preferences.editorialVoice.rawValue,
                instructions: plan.instructions
            )
            let wpRep = whitePaperReports[report.id]
            let wpStarted = wpRep?.isWhitePaperVariantRunning == true
                || wpRep?.whitePaperVariantStatus == "completed"
                || (wpRep?.whitePaperVariants?.isEmpty == false)
            if !wpStarted {
                throw MeekerAPIError.httpError(500, wpRep?.whitePaperVariantError ?? "White Paper could not be started.")
            }
        case .tutorial:
            await generateTutorial(
                for: report.id,
                style: ReportStyle.academic.rawValue,
                visualThemeId: preferences.defaultTutorialThemeId,
                learnerName: preferences.defaultTutorialLearnerName,
                subject: .auto,
                coachingMode: preferences.defaultTutorialCoachingMode,
                instructions: plan.instructions,
                forceRegenerate: false
            )
            let tutRep = whitePaperReports[report.id]
            let tutStarted = tutRep?.isTutorialRunning == true || tutRep?.hasTutorial == true
            if !tutStarted {
                throw MeekerAPIError.httpError(500, tutRep?.tutorialError ?? "Tutorial could not be started.")
            }
        case .studyDeck:
            let deckReport = await generateStudyDeck(
                for: report.id,
                subject: .auto,
                cardCount: 18,
                visualThemeId: preferences.defaultTutorialThemeId,
                instructions: plan.instructions,
                protocolStandard: nil,
                force: false
            )
            if deckReport == nil {
                let errMsg = whitePaperReports[report.id]?.studyDeckError ?? "Study Deck could not be started."
                throw MeekerAPIError.httpError(500, errMsg)
            }
        case .interactiveExplainer:
            let expReport = await generateInteractiveExplainer(
                for: report.id,
                domain: .auto,
                visualThemeId: nil,
                instructions: plan.instructions,
                sourceVariantId: nil,
                force: false
            )
            if expReport == nil {
                let errMsg = whitePaperReports[report.id]?.explainerError ?? "Interactive Explainer could not be started."
                throw MeekerAPIError.httpError(500, errMsg)
            }
        case .knowledgeMap:
            let kmReport = await generateKnowledgeMap(
                for: report.id,
                mode: nil,
                visualThemeId: nil,
                instructions: plan.instructions,
                force: false
            )
            if kmReport == nil {
                let errMsg = whitePaperReports[report.id]?.knowledgeMapError ?? "Knowledge Map could not be started."
                throw MeekerAPIError.httpError(500, errMsg)
            }
        case .practiceExam:
            let examReport = await generatePracticeExam(
                for: report.id,
                mode: .midterm,
                subject: .auto,
                instructions: plan.instructions,
                force: false
            )
            if examReport == nil {
                let errMsg = whitePaperReports[report.id]?.practiceExamError ?? "Practice Exam could not be started."
                throw MeekerAPIError.httpError(500, errMsg)
            }
        case .decisionMatrix:
            let dmReport = await generateDecisionMatrix(
                for: report.id,
                visualThemeId: nil,
                instructions: plan.instructions,
                force: false
            )
            if dmReport == nil {
                let errMsg = whitePaperReports[report.id]?.decisionMatrixError ?? "Decision Matrix could not be started."
                throw MeekerAPIError.httpError(500, errMsg)
            }
        case .video:
            _ = try await startVideo(
                for: item,
                mode: plan.videoMode,
                aspectRatio: plan.videoAspectRatio,
                instructions: plan.instructions
            )
        case .parallaxStory:
            await generateParallaxStory(
                for: report.id,
                style: report.style.rawValue,
                visualThemeId: preferences.defaultInfographicThemeId ?? preferences.defaultVideoThemeId,
                forceRegenerate: false
            )
            let storyRep = whitePaperReports[report.id]
            let storyStarted = storyRep?.isParallaxStoryRunning == true || storyRep?.hasParallaxStory == true
            if !storyStarted {
                throw MeekerAPIError.httpError(500, storyRep?.parallaxStoryError ?? "Interactive Story could not be started.")
            }
        case .infographic:
            try await startInfographic(
                for: item,
                report: report,
                orientation: plan.infographicOrientation,
                instructions: plan.instructions
            )
        case .audio:
            try await startFullWhitePaperAudio(
                report: report,
                format: plan.audioFormat ?? .podcast
            )
        case .googleSheet:
            try await startGoogleSheet(
                for: item,
                report: report,
                style: report.style,
                freshDataQuery: nil,
                force: false
            )
        case .googleDoc:
            _ = try await exportWhitePaperToGoogleDocs(
                report: report,
                style: report.style,
                templateKind: plan.documentTemplate,
                instructions: plan.instructions
            )
        }
    }

    private func processCaptureTurn(_ text: String) async {
        let id = activeSessionId
        let activeMode = captureComposerMode

        // Explicit composer modes bypass chat heuristics and directly launch Research Projects or Tasks.
        // Every research request ALWAYS creates a brand-new project with its own unique ID and sessionId
        // (never re-attaching to an existing project by prompt text!).
        if activeMode == .research {
            let requested = Self.inferredDeliverableArtifact(from: text) ?? .whitepaper
            await escalateCaptureTurnToProject(text, requestedArtifact: requested)
            return
        }

        if activeMode == .task {
            let beforeIDs = Set(activeSessionItems.map(\.id))
            await runPipelineNow(forcePlan: true)
            guard id == activeSessionId else { return }
            let addedAny = activeSessionItems.contains { !beforeIDs.contains($0.id) && $0.status != .dismissed }
            if !addedAny {
                await escalateCaptureTurnToTask(text, approveImmediately: false)
            }
            return
        }

        // If the user explicitly re-submits the same research prompt word-for-word in Capture chat,
        // create a brand-new project with a unique ID instead of matching the old project in mergePlanIntoActionItems.
        let matchingExistingResearch = activeSessionItems.contains { item in
            item.kind == .searchQuery
                && (item.status != .pending || item.isAnyBackgroundJobActive)
                && (PlanMerger.isSameishText(item.title, text) || PlanMerger.isSameishText(item.sourceText, text))
        }
        if matchingExistingResearch {
            let requested = Self.inferredDeliverableArtifact(from: text) ?? .whitepaper
            await escalateCaptureTurnToProject(text, requestedArtifact: requested)
            return
        }

        if let question = dayQuestion(for: text) {
            await answerDayQuestion(question, text: text)
        } else if let updated = CaptureIntent.retimedEvent(text, among: activeSessionItems) {
            if let old = activeSessionItems.first(where: { $0.id == updated.id }),
               let previous = CaptureExchange.group(text: transcript, actions: [old]).first(where: { !$0.items.isEmpty }) {
                captureAnswers[previous.text] = "Time updated below."
            }
            saveEditedAction(updated)
            lastPlannedText = transcript
            checkpointActiveDraft()
        } else if CaptureIntent.isRecall(text) {
            busySummary = true
            let revision = memoryRevision
            let result = await recallAnswer(for: text)
            guard id == activeSessionId else { return }
            busySummary = false
            guard revision == memoryRevision else { return }
            captureAnswers[text] = result
            lastPlannedText = transcript
            // The answer is already visible in the conversation. Keep it out of the next pipeline input.
            checkpointActiveDraft()
        } else if let mode = CaptureIntent.directAssistantMode(
            text,
            hasPriorMath: !captureMathCards.isEmpty,
            hasPriorVisual: !captureVisualCards.isEmpty,
            composerMode: .chat
        ), hasCloudURL() {
            await respondWithCaptureAssistant(text: text, mode: mode)
        } else if text.count < 4 {
            checkpointActiveDraft()
        } else {
            await runPipelineNow(forcePlan: true)
        }
    }

    private static func inferredDeliverableArtifact(from text: String) -> RequestedArtifactKind? {
        let lower = text.lowercased()
        if lower.range(of: #"\b(?:interactive\s+(?:explainer|simulat(?:or|ion)|model|sandbox|workbench)|explorable\s+explanation)\b"#, options: .regularExpression) != nil {
            return .interactiveExplainer
        }
        if lower.range(of: #"\b(?:knowledge\s+map|concept\s+(?:map|graph)|prerequisite\s+(?:graph|map|tree)|causal\s+(?:map|graph)|mind\s*map)\b"#, options: .regularExpression) != nil {
            return .knowledgeMap
        }
        if lower.range(of: #"\b(?:practice\s+(?:exam|test)|mock\s+(?:exam|test)|timed\s+(?:exam|quiz|test)|midterm\s+(?:exam|practice))\b"#, options: .regularExpression) != nil {
            return .practiceExam
        }
        if lower.range(of: #"\b(?:decision\s+matrix|weighted\s+matrix|trade[- ]?off\s+(?:matrix|workbench)|vendor\s+(?:matrix|scorecard))\b"#, options: .regularExpression) != nil {
            return .decisionMatrix
        }
        if lower.range(of: #"\b(?:study\s+deck|flash\s*cards?|spaced\s+repetition|quiz\s+deck|cloze\s+cards?|drill\s+deck)\b"#, options: .regularExpression) != nil {
            return .studyDeck
        }
        if lower.range(of: #"\b(?:tutor\s+these|create\s+(?:a\s+)?tutorial|make\s+(?:a\s+)?tutorial|study\s+guide|tutorial)\b"#, options: .regularExpression) != nil {
            return .tutorial
        }
        if lower.range(of: #"\b(?:google\s+slides?|slide\s*deck|make\s+(?:\d+\s+|six\s+|ten\s+)?slides\b)\b"#, options: .regularExpression) != nil {
            return .slides
        }
        if lower.range(of: #"\b(?:infographic|visual\s+poster)\b"#, options: .regularExpression) != nil {
            return .infographic
        }
        if lower.range(of: #"\b(?:video\s+overview|explainer\s+video|cinematic\s+video)\b"#, options: .regularExpression) != nil {
            return .video
        }
        if lower.range(of: #"\b(?:google\s+sheet|spreadsheet)\b"#, options: .regularExpression) != nil {
            return .sheet
        }
        if lower.range(of: #"\b(?:white\s*paper|deep\s+research)\b"#, options: .regularExpression) != nil {
            return .whitepaper
        }
        return nil
    }

    /// Promotes any Capture chat message or explicit Research-mode prompt into a brand-new Research Project
    /// with its own unique project ID and isolated session ID (never attaching to an older project by prompt text).
    func escalateCaptureTurnToProject(
        _ exchangeText: String,
        requestedArtifact: RequestedArtifactKind = .whitepaper
    ) async {
        let cleaned = exchangeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let answerContext = captureAnswers[cleaned]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes: String? = (answerContext?.isEmpty == false)
            ? String(answerContext!.prefix(600))
            : nil
        let isolatedProjectSessionId = "sess_proj_\(UUID().uuidString.lowercased())"
        if let created = await addManualAction(
            kind: .searchQuery,
            title: String(cleaned.prefix(240)),
            notes: notes,
            dueDate: nil,
            start: nil,
            end: nil,
            allDay: false,
            approveImmediately: true,
            requestedArtifact: requestedArtifact,
            sessionId: isolatedProjectSessionId,
            sourceText: cleaned
        ) {
            if let idx = sessions.firstIndex(where: { $0.id == activeSessionId }),
               !sessions[idx].actionItemIds.contains(created.id) {
                sessions[idx].actionItemIds.append(created.id)
            }
            lastPlannedText = transcript
            checkpointActiveDraft()
            MeekerHaptics.actionApproved()
            showToast(requestedArtifact == .whitepaper
                ? "Started Deep Research for “\(created.title)”"
                : "Started project “\(created.title)”")
        }
    }

    /// Promotes a Capture chat turn into a Today task linked inside the active conversation.
    func escalateCaptureTurnToTask(_ exchangeText: String, approveImmediately: Bool = true) async {
        let cleaned = exchangeText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        let answerContext = captureAnswers[cleaned]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes: String? = (answerContext?.isEmpty == false)
            ? String(answerContext!.prefix(600))
            : nil
        if let created = await addManualAction(
            kind: .task,
            title: String(cleaned.prefix(120)),
            notes: notes,
            dueDate: nil,
            start: nil,
            end: nil,
            allDay: false,
            approveImmediately: approveImmediately,
            sessionId: activeSessionId,
            sourceText: cleaned
        ) {
            lastPlannedText = transcript
            checkpointActiveDraft()
            MeekerHaptics.actionApproved()
            showToast(approveImmediately ? "Added task “\(created.title)” to Today" : "Drafted task “\(created.title)”")
        }
    }

    /// Calls Meeker's unified Capture assistant (`/api/capture/respond`) to solve math step-by-step,
    /// plot graphs/generate visuals, or reply directly in chat — without creating fake Research Projects.
    func askCaptureAssistant(
        message: String,
        sessionId: String? = nil,
        history: [CaptureAssistantTurn] = [],
        lastMath: LiveMathExpression? = nil,
        projectContext: String? = nil,
        preferredMode: CaptureIntent.DirectAssistantMode? = nil
    ) async throws -> CaptureAssistantResponse {
        await ensureFirebaseAuthSession()
        let request = CaptureAssistantRequest(
            sessionId: sessionId,
            message: message,
            history: history.isEmpty ? nil : history,
            lastMath: lastMath,
            projectContext: projectContext,
            preferredMode: preferredMode?.rawValue ?? "auto",
            timeZone: TimeZone.current.identifier
        )
        return try await performAuthedCloudCall {
            try await self.api.respondToCapture(request)
        }
    }

    private func respondWithCaptureAssistant(text: String, mode: CaptureIntent.DirectAssistantMode) async {
        debounceTask?.cancel()
        pendingSince = nil
        activePipelineTask?.cancel()
        pipelineGeneration += 1
        let generation = pipelineGeneration
        let sessionId = activeSessionId
        let turnsBefore = transcript.components(separatedBy: "\n\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        var history: [CaptureAssistantTurn] = []
        var latestMath: LiveMathExpression? = nil
        for turn in turnsBefore.dropLast().suffix(8) {
            history.append(CaptureAssistantTurn(role: "user", text: turn))
            var assistantBits: [String] = []
            if let math = captureMathCards[turn] {
                latestMath = math
                let p = math.problemLatex.map { "Problem: \($0). " } ?? ""
                assistantBits.append("\(math.title). \(p)Result: \(math.resultLatex)")
            }
            if let img = captureVisualCards[turn] {
                assistantBits.append("Displayed visual: \(img.title). \(img.caption ?? "")")
            }
            if assistantBits.isEmpty, let ans = captureAnswers[turn] {
                assistantBits.append(ans)
            }
            if !assistantBits.isEmpty {
                history.append(CaptureAssistantTurn(role: "assistant", text: assistantBits.joined(separator: "\n")))
            }
        }
        if latestMath == nil {
            latestMath = sessions.first(where: { $0.id == sessionId })?.mathExpressions?.last
        }

        busyPlan = false
        busySummary = true
        captureAssistantStatus = switch mode {
        case .math: "Solving equation…"
        case .visual: "Creating graph…"
        case .mathAndVisual: "Solving & graphing…"
        case .chat: "Thinking…"
        }
        defer {
            if pipelineGeneration == generation && activeSessionId == sessionId {
                busySummary = false
                captureAssistantStatus = nil
            }
        }

        do {
            let response = try await askCaptureAssistant(
                message: text,
                sessionId: sessionId,
                history: history,
                lastMath: latestMath,
                preferredMode: mode
            )
            guard !Task.isCancelled, pipelineGeneration == generation, activeSessionId == sessionId else { return }

            if response.kind == "action_plan" {
                busySummary = false
                captureAssistantStatus = nil
                await runPipelineNow(forcePlan: true)
                return
            }

            var attachedCard = false
            if let expr = response.mathExpression {
                captureMathCards[text] = expr
                attachedCard = true
            }
            if let img = response.image, !img.imageBase64.isEmpty {
                captureVisualCards[text] = img
                attachedCard = true
            }
            let cleanReply = response.reply.trimmingCharacters(in: .whitespacesAndNewlines)
            if attachedCard {
                if !cleanReply.isEmpty {
                    captureAnswers[text] = cleanReply
                }
                MeekerHaptics.actionApproved()
            } else {
                captureAnswers[text] = cleanReply.isEmpty ? "Done." : cleanReply
            }

            lastPlannedText = transcript
            lastSentText = transcript

            if let saved = response.session {
                mergeRemoteSession(saved)
                liveSummary = saved.liveSummary
                ideasSummary = saved.ideasSummary
                persistAndReloadWidgets()
            } else {
                checkpointActiveDraft()
            }
        } catch {
            guard !Task.isCancelled, pipelineGeneration == generation, activeSessionId == sessionId else { return }
            if mode == .chat {
                // Fall back to standard Capture pipeline if chat endpoint is unreachable.
                busySummary = false
                captureAssistantStatus = nil
                await runPipelineNow(forcePlan: true)
            } else {
                captureAnswers[text] = "I couldn’t finish that right now (\(error.localizedDescription)). Try again in a moment."
                lastPlannedText = transcript
                checkpointActiveDraft()
            }
        }
    }

    private func dayQuestion(for text: String) -> CaptureDayQuestion? {
        if let question = CaptureDayQuestion.parse(text) { return question }
        // A bare "What about Friday?" only refers to the calendar after another day question.
        let turns = transcript.components(separatedBy: "\n\n")
        for prior in turns.dropLast().reversed() {
            guard captureAnswers[prior] != nil else { break }
            if let question = CaptureDayQuestion.parse(prior) {
                return CaptureDayQuestion.parse(text, following: question.scope)
            }
            if CaptureDayQuestion.parse(prior, following: .day) == nil { break }
        }
        return nil
    }

    private func answerDayQuestion(_ question: CaptureDayQuestion, text: String) async {
        debounceTask?.cancel()
        pendingSince = nil
        activePipelineTask?.cancel()
        pipelineGeneration += 1
        let generation = pipelineGeneration
        let session = activeSessionId
        let input = transcript
        busyPlan = false
        busySummary = true
        defer { if pipelineGeneration == generation && activeSessionId == session { busySummary = false } }

        let bridge = EventKitBridge.shared
        let includeCalendar = question.scope != .reminders && preferences.syncAppleCalendar
        let includeReminders = question.scope != .calendar && preferences.syncAppleReminders
        let calendarStatus = EKEventStore.authorizationStatus(for: .event)
        if includeCalendar && (calendarStatus == .notDetermined || calendarStatus == .writeOnly) {
            _ = await bridge.ensureCalendarAccess()
        }
        if includeReminders && question.scope == .reminders && EKEventStore.authorizationStatus(for: .reminder) == .notDetermined {
            _ = await bridge.ensureRemindersAccess()
        }

        let calendarAllowed = includeCalendar && bridge.hasCalendarAuthorization
        let remindersAllowed = includeReminders && bridge.hasRemindersAuthorization
        let events = calendarAllowed ? await bridge.calendarEvents(in: question.interval) : []
        let reminders = remindersAllowed
            ? await bridge.fetchAllReminders(includeCompleted: false, promptIfNeeded: false).reminders : []
        guard !Task.isCancelled, generation == pipelineGeneration, session == activeSessionId, input == transcript else { return }

        // Only the local reply cache holds device data. The transcript and liveSummary
        // are reused as input for future cloud requests and must not contain this answer.
        captureAnswers[text] = question.answer(
            actions: actionItems, events: events, reminders: reminders,
            calendarAccess: !preferences.syncAppleCalendar ? .disabled :
                (calendarAllowed && bridge.hasCalendarAuthorization ? .available : .needsPermission),
            reminderAccess: !preferences.syncAppleReminders ? .disabled :
                (remindersAllowed && bridge.hasRemindersAuthorization ? .available : .needsPermission)
        )
        lastPlannedText = transcript
        lastSentText = transcript
        checkpointActiveDraft()
    }

    private func recallAnswer(for question: String) async -> String {
        if let answer = await recall(question).answer { return answer }
        let words = CaptureIntent.keywords(in: question)
        if let item = actionItems.first(where: { item in
            item.status.isDone && words.contains { item.title.localizedCaseInsensitiveContains($0) }
        }) {
            if let date = (item.start ?? item.dueDate).flatMap(DateFormatting.parseISO) {
                return "\(item.title) · \(date.formatted(date: .abbreviated, time: .shortened))"
            }
            return item.condensedAnswer ?? item.title
        }
        return "I couldn’t find a matching conversation on this device."
    }

    func cancelCurrentRecording() {
        guard speech.isRecording else { return }
        if let url = speech.stopRecording(allowFinalDrain: false) { try? FileManager.default.removeItem(at: url) }
        speech.finishDrainingFinalTranscript()
        LiveActivityManager.shared.end()
        transcript = transcriptAtRecordingStart
    }

    func scheduleConflict(for item: ActionItem) async -> ConflictAssessment? {
        guard item.kind == .calendarEvent, let start = item.start.flatMap(DateFormatting.parseISO) else { return nil }
        let blocks = await EventKitBridge.shared.busyBlocks(
            from: start.addingTimeInterval(-3600), to: start.addingTimeInterval(8 * 86400),
            excludingIdentifier: item.appleEventId
        )
        let local = ScheduleConflictEngine.busyBlocks(from: actionItems.filter { $0.status == .scheduled }, excludingId: item.id)
        return ScheduleConflictEngine.detectConflict(for: item, against: local + blocks)
    }

    func toggleRecording() async {
        if speech.isRecording {
            let recordedWavURL = speech.stopRecording()
            LiveActivityManager.shared.end()
            await finishStoppedRecording(recordedWavURL: recordedWavURL)
        } else {
            dismissUndoClearBanner()
            discardPendingRetryAudio()
            transcriptAtRecordingStart = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
            if transcriptAtRecordingStart.isEmpty {
                activeSessionId = "sess_\(UUID().uuidString.lowercased())"
                proofResult = nil
                lastPlannedText = ""
                lastSyncedTranscript = ""
            }
            LiveActivityManager.shared.start(sessionId: activeSessionId)
            await speech.startRecording(appendingTo: transcript)
            if !speech.isRecording { LiveActivityManager.shared.end() }
        }
    }

    private func finishStoppedRecording(recordedWavURL: URL?) async {
        // Cancel any in-flight mid-speech preview pipeline so stale fragments cannot race
        // with final audio transcription, proofreading, or post-stop auto-execution.
        let sessionGen = accountSession.generation
        isFinalizingRecording = true
        debounceTask?.cancel()
        activePipelineTask?.cancel()
        pendingSince = nil
        pipelineGeneration += 1
        let pipeGen = pipelineGeneration
        defer { isFinalizingRecording = false }

        try? await Task.sleep(for: .milliseconds(250))
        guard accountSession.generation == sessionGen, pipelineGeneration == pipeGen, !Task.isCancelled else {
            if let wavURL = recordedWavURL { try? FileManager.default.removeItem(at: wavURL) }
            return
        }
        speech.finishDrainingFinalTranscript()

        let afterStop = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if afterStop == transcriptAtRecordingStart, let wavURL = recordedWavURL {
            await transcribeCapturedAudioInCloud(fileURL: wavURL)
        } else if let wavURL = recordedWavURL {
            try? FileManager.default.removeItem(at: wavURL)
        }

        guard accountSession.generation == sessionGen, pipelineGeneration == pipeGen, !Task.isCancelled else {
            return
        }

        if transcript != transcriptAtRecordingStart {
            await finishVoiceTurn()
        } else if pendingRetryAudioURL == nil {
            showToast("No speech detected — check microphone permission or speak closer.")
        }
    }

    func retryPendingAudioTranscription() async {
        guard let url = pendingRetryAudioURL else { return }
        let sessionGen = accountSession.generation
        await transcribeCapturedAudioInCloud(fileURL: url)
        guard accountSession.generation == sessionGen, !Task.isCancelled else { return }
        if transcript != transcriptAtRecordingStart { await finishVoiceTurn() }
    }

    private func finishVoiceTurn() async {
        // A recognized day question can go straight to the local read path. Never
        // rewrite earlier chat turns during voice proofreading.
        if transcriptAtRecordingStart.isEmpty && CaptureDayQuestion.parse(transcript) == nil {
            await proofreadOnStop()
        } else {
            proofResult = nil
        }
        let prefix = transcriptAtRecordingStart + "\n\n"
        let text = transcript.hasPrefix(prefix) ? String(transcript.dropFirst(prefix.count)) : transcript
        isFinalizingRecording = false
        await processCaptureTurn(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func discardPendingRetryAudio() {
        if let url = pendingRetryAudioURL {
            try? FileManager.default.removeItem(at: url)
            pendingRetryAudioURL = nil
        }
    }

    private func transcribeCapturedAudioInCloud(fileURL: URL) async {
        let sessionGen = accountSession.generation
        let priorStatus = speech.statusMessage
        busyTranscribingAudio = true
        speech.statusMessage = "Transcribing audio with Gemini..."
        defer { busyTranscribingAudio = false }

        let plan: AudioChunker.WAVFileChunkPlan? = await Task.detached(priority: .userInitiated) {
            guard let planned = AudioChunker.planWAVFileChunks(at: fileURL),
                  planned.fileSize > 2000,
                  planned.chunkCount > 0 else {
                return nil
            }
            return planned
        }.value

        guard accountSession.generation == sessionGen, !Task.isCancelled else {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }

        guard let plan else {
            speech.statusMessage = priorStatus
            try? FileManager.default.removeItem(at: fileURL)
            pendingRetryAudioURL = nil
            return
        }

        await ensureFirebaseAuthSession()
        guard accountSession.generation == sessionGen, !Task.isCancelled else {
            try? FileManager.default.removeItem(at: fileURL)
            return
        }
        do {
            var parts: [String] = []
            for idx in 0..<plan.chunkCount {
                guard accountSession.generation == sessionGen, !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: fileURL)
                    return
                }
                if plan.chunkCount > 1 {
                    speech.statusMessage = "Transcribing chunk \(idx + 1) of \(plan.chunkCount)..."
                }
                let chunk: Data? = try await Task.detached(priority: .userInitiated) {
                    try AudioChunker.readWAVChunk(at: fileURL, plan: plan, index: idx)
                }.value
                guard accountSession.generation == sessionGen, !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: fileURL)
                    return
                }
                guard let chunk, !chunk.isEmpty else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let text = try await api.transcribeAudio(
                    audioData: chunk,
                    mimeType: "audio/wav",
                    enableDiarization: preferences.enableDiarization,
                    maxSpeakers: preferences.maxSpeakers
                ).trimmingCharacters(in: .whitespacesAndNewlines)
                guard accountSession.generation == sessionGen, !Task.isCancelled else {
                    try? FileManager.default.removeItem(at: fileURL)
                    return
                }
                if !text.isEmpty { parts.append(text) }
            }

            let transcribed = parts.joined(separator: " ")
            try? FileManager.default.removeItem(at: fileURL)
            pendingRetryAudioURL = nil

            if !transcribed.isEmpty {
                cloudReachable = true
                let existing = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
                transcript = existing.isEmpty ? transcribed : existing + "\n\n" + transcribed
                speech.statusMessage = "Transcribed via Cloud Gemini."
            } else {
                speech.statusMessage = "No speech found in recording."
            }
        } catch {
            guard accountSession.generation == sessionGen, !Task.isCancelled else {
                try? FileManager.default.removeItem(at: fileURL)
                return
            }
            // Preserve the captured WAV so the user can retry without losing their thoughts!
            pendingRetryAudioURL = fileURL
            speech.statusMessage = "Cloud transcription failed — tap Retry below to try again."
            showToast("Transcription failed: \(error.localizedDescription)")
        }
    }

    func onTranscriptChanged(_ newText: String) {
        transcript = newText
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !speech.isRecording, let proof = proofResult, newText != proof.corrected {
            proofResult = nil
        }
        if !trimmed.isEmpty && undoableCapture != nil {
            dismissUndoClearBanner()
        }

        if speech.isRecording {
            LiveActivityManager.shared.update(
                transcript: trimmed,
                detectedActions: activeSessionItems.count,
                isAnalyzing: busyPlan || busySummary,
                audioLevel: speech.audioLevel
            )
            // A recording remains provisional until Stop, so Cancel cannot alter saved work.
            return
        }

        if trimmed.isEmpty {
            debounceTask?.cancel()
            activePipelineTask?.cancel()
            pendingSince = nil
            pipelineGeneration += 1
            busySummary = false
            busyPlan = false
            liveSummary = ""
            ideasSummary = ""
            proofResult = nil
            compaction = nil
            lastSentText = ""
            lastPlannedText = ""
            lastSyncedTranscript = ""

            let nowISO = DateFormatting.isoString()
            var prunedIds: [String] = []
            var queuedMutations: [PendingCloudMutation] = []
            for idx in actionItems.indices {
                if actionItems[idx].sessionId == activeSessionId && actionItems[idx].status == .pending && !actionItems[idx].isAnyBackgroundJobActive {
                    actionItems[idx].status = .dismissed
                    actionItems[idx].externalId = nil
                    actionItems[idx].updatedAt = nowISO
                    let itemId = actionItems[idx].id
                    prunedIds.append(itemId)
                    let mut = PendingCloudMutation(itemId: itemId, kind: .dismiss)
                    pendingMutations = OfflineMutationQueue.enqueue(mut, into: pendingMutations)
                    queuedMutations.append(mut)
                }
            }
            refreshLocalConflicts()
            syncLocalBriefingWithCurrentActions()
            persistAndReloadWidgets()

            if !prunedIds.isEmpty && hasCloudURL() {
                let toSync = queuedMutations
                Task {
                    var changed = false
                    for mut in toSync {
                        do {
                            _ = try await self.performAuthedCloudCall {
                                try await self.api.patchAction(id: mut.itemId, patch: ActionItemPatch(status: .dismissed))
                            }
                            self.pendingMutations.removeAll { $0.id == mut.id }
                            changed = true
                        } catch {
                            if self.isClientDropError(error) {
                                self.pendingMutations.removeAll { $0.id == mut.id }
                                changed = true
                            }
                        }
                    }
                    if changed {
                        self.persistAndReloadWidgets()
                        await self.refreshBriefing()
                    }
                }
            }
            return
        }

        guard !isFinalizingRecording else { return }
        guard trimmed.count >= 4, trimmed != lastSentText else { return }
        if pendingSince == nil { pendingSince = Date() }
        let waited = Date().timeIntervalSince(pendingSince ?? Date())
        let delay: Duration = speech.isRecording
            ? (waited >= 2.5 ? .zero : .milliseconds(600))
            : .milliseconds(750)

        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            if delay > .zero {
                try? await Task.sleep(for: delay)
            }
            guard !Task.isCancelled, let self else { return }
            self.pendingSince = nil
            await self.runPipelineNow()
        }
    }

    func runPipelineNow(forcePlan: Bool = false) async {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 4 else { return }
        // Transcript corrections also arrive directly here, outside processCaptureTurn.
        if let question = CaptureDayQuestion.parse(trimmed) {
            await answerDayQuestion(question, text: trimmed)
            return
        }

        debounceTask?.cancel()
        pendingSince = nil
        activePipelineTask?.cancel()
        pipelineGeneration += 1
        let gen = pipelineGeneration
        let targetSessionId = activeSessionId
        lastSentText = trimmed

        let task = Task { [weak self] in
            guard let self else { return }
            let startedWhileRecording = self.speech.isRecording
            let isPureAppendWhileRecording = startedWhileRecording
                && !self.lastPlannedText.isEmpty
                && trimmed.hasPrefix(self.lastPlannedText)
                && (trimmed.count - self.lastPlannedText.count) < 15
            let withPlan = forcePlan || self.activeSessionItems.isEmpty || (trimmed != self.lastPlannedText && !isPureAppendWhileRecording)
            let reconcileEdits = !startedWhileRecording && !self.lastPlannedText.isEmpty &&
                trimmed != self.lastPlannedText && !trimmed.hasPrefix(self.lastPlannedText + "\n\n")

            self.busySummary = true
            self.busyPlan = withPlan

            await self.ensureFirebaseAuthSession()
            guard !Task.isCancelled, self.pipelineGeneration == gen, self.activeSessionId == targetSessionId else { return }

            // Older servers reconcile the entire session, including already approved calendar events.
            let legacyReplan = self.hasCloudURL() && self.cloudConfig?.conversationV1 != true
                && self.actionItems.contains { $0.sessionId == targetSessionId }
            if self.hasCloudURL() && !legacyReplan {
                for attempt in 0..<2 {
                    do {
                        let reminderListDescriptors = self.appleReminderLists.map {
                            ReminderListDescriptor(id: $0.id, title: $0.title)
                        }
                        let stream = self.api.streamLivePipeline(
                            text: trimmed,
                            liveSummary: self.liveSummary,
                            withPlan: withPlan,
                            withProof: false,
                            sessionId: targetSessionId,
                            reconcileEdits: reconcileEdits,
                            reminderLists: reminderListDescriptors
                        )
                        for try await frame in stream {
                            guard !Task.isCancelled, self.pipelineGeneration == gen, self.activeSessionId == targetSessionId else { return }
                            self.cloudReachable = true
                            self.handleLiveFrame(frame, sourceText: trimmed, editing: reconcileEdits)
                        }
                        guard !Task.isCancelled, self.pipelineGeneration == gen else { return }
                        self.busySummary = false
                        self.busyPlan = false
                        if withPlan {
                            self.lastPlannedText = trimmed
                        }
                        self.lastSyncedTranscript = trimmed
                        self.upsertActiveSessionRecord(rawText: trimmed)
                        if let index = self.sessions.firstIndex(where: { $0.id == targetSessionId }) {
                            self.sessions[index].pendingMemorySync = nil
                        }
                        if !startedWhileRecording && !self.speech.isRecording && !self.isFinalizingRecording {
                            await self.runAutonomyPassIfNeeded()
                        }
                        self.refreshLocalConflicts()
                        self.syncLocalBriefingWithCurrentActions()
                        self.persistAndReloadWidgets()
                        if reconcileEdits {
                            let currentSess = self.sessions.first(where: { $0.id == targetSessionId })
                            let patch = SessionPatch(
                                title: currentSess?.title,
                                ideasSummary: self.ideasSummary.isEmpty ? nil : self.ideasSummary,
                                liveSummary: self.liveSummary.isEmpty ? nil : self.liveSummary,
                                rawText: trimmed,
                                correctedText: self.proofResult?.corrected == trimmed ? trimmed : nil
                            )
                            Task {
                                _ = try? await self.performAuthedCloudCall {
                                    try await self.api.patchSession(id: targetSessionId, patch: patch)
                                }
                                await self.refreshBriefing()
                            }
                        }
                        return
                    } catch let apiErr as MeekerAPIError where apiErr.isUnauthorized && attempt == 0 {
                        await self.ensureFirebaseAuthSession(forceRefresh: true)
                        continue
                    } catch is CancellationError {
                        return
                    } catch {
                        guard !Task.isCancelled, self.pipelineGeneration == gen else { return }
                        self.cloudReachable = false
                        self.showToast("Cloud offline — using on-device parser.")
                        break
                    }
                }
            }

            guard !Task.isCancelled, self.pipelineGeneration == gen, self.activeSessionId == targetSessionId else { return }
            let previous = legacyReplan ? self.actionItems.filter { $0.sessionId == targetSessionId } : []
            let appendOnly = legacyReplan && !self.lastPlannedText.isEmpty && trimmed.hasPrefix(self.lastPlannedText + "\n\n")
            let input = appendOnly ? String(trimmed.dropFirst(self.lastPlannedText.count)) : trimmed
            let local = LocalFallbackParser.analyze(text: input, sessionId: targetSessionId, userId: self.cloudSettings.userId)
            self.liveSummary = local.liveSummary
            self.ideasSummary = local.ideasSummary
            self.compaction = TokenMetrics.computeCompaction(rawText: trimmed, summaryText: self.liveSummary)
            self.mergeSessionActionItems(incoming: local.items, editing: reconcileEdits)
            if legacyReplan {
                for item in self.actionItems where item.sessionId == targetSessionId && item.status == .pending && !item.isAnyBackgroundJobActive {
                    if let existing = previous.first(where: { $0.id == item.id }) {
                        if existing != item { self.queueOfflineMutation(itemId: item.id, kind: .update) }
                    } else {
                        self.queueOfflineMutation(itemId: item.id, kind: .create)
                    }
                }
            }
            self.lastPlannedText = trimmed
            self.busySummary = false
            self.busyPlan = false
            self.upsertActiveSessionRecord(rawText: trimmed)
            if self.hasCloudURL(), !legacyReplan, let index = self.sessions.firstIndex(where: { $0.id == targetSessionId }) {
                self.sessions[index].pendingMemorySync = true
            }
            if legacyReplan {
                self.persistAndReloadWidgets(markLocalMutation: true, reloadWidgets: false)
                await self.flushPendingCloudMutations()
                guard !Task.isCancelled, self.pipelineGeneration == gen, self.activeSessionId == targetSessionId else { return }
                _ = try? await self.performAuthedCloudCall {
                    try await self.api.patchSession(id: targetSessionId, patch: SessionPatch(rawText: trimmed))
                }
                guard !Task.isCancelled, self.pipelineGeneration == gen, self.activeSessionId == targetSessionId else { return }
            }
            if !startedWhileRecording && !self.speech.isRecording && !self.isFinalizingRecording {
                await self.runAutonomyPassIfNeeded()
            }
            self.refreshLocalConflicts()
            self.syncLocalBriefingWithCurrentActions()
            self.persistAndReloadWidgets()
        }
        activePipelineTask = task
        await task.value
    }

    private func handleLiveFrame(_ frame: LiveStreamFrame, sourceText: String, editing: Bool) {
        if let err = frame.error {
            showToast("Pipeline \(frame.stage): \(err)")
            return
        }
        switch frame.stage {
        case "summary":
            if let s = frame.summary {
                liveSummary = s
                compaction = TokenMetrics.computeCompaction(rawText: sourceText, summaryText: s)
            }
            busySummary = false
        case "plan":
            if let plan = frame.plan {
                if let ideas = plan.ideasSummary, !ideas.isEmpty { ideasSummary = ideas }
                let incoming = convertPlanToItems(plan, sessionId: activeSessionId)
                mergeSessionActionItems(incoming: incoming, editing: editing)
                lastPlannedText = sourceText
            }
            busyPlan = false
        case "synced":
            if let synced = frame.actionItems {
                reconcileSyncedSessionItems(serverItems: synced, sessionId: activeSessionId, sourceText: sourceText)
            }
            if let comp = frame.compaction { compaction = comp }
        default:
            break
        }
    }

    private func reconcileSyncedSessionItems(serverItems: [ActionItem], sessionId: String, sourceText: String) {
        let otherSessions = actionItems.filter { $0.sessionId != sessionId }
        let localSessionItems = actionItems.filter { $0.sessionId == sessionId }
        let previousLocalIds = Set(localSessionItems.map(\.id))

        let rec = ActionSyncMerger.reconcileSyncedSessionItems(
            serverItems: serverItems,
            localSessionItems: localSessionItems
        )
        actionItems = rec.merged + otherSessions
        lastActionsETag = nil
        lastPlannedText = sourceText
        lastSyncedTranscript = sourceText

        // Drop any queued mutations pointing to obsolete provisional local IDs that were replaced by server IDs.
        let currentIds = Set(actionItems.map(\.id))
        let obsoleteIds = previousLocalIds.subtracting(currentIds)
        if !obsoleteIds.isEmpty {
            pendingMutations.removeAll { obsoleteIds.contains($0.itemId) }
        }

        if let focus = activeFocusSession,
           let updatedFocusItem = rec.merged.first(where: { $0.id == focus.itemId }),
           updatedFocusItem.status == .dismissed || updatedFocusItem.status == .undone {
            activeFocusSession = nil
        }

        refreshLocalConflicts()
        syncLocalBriefingWithCurrentActions()

        if !rec.appleItemsToRemove.isEmpty {
            let toRemove = rec.appleItemsToRemove
            Task {
                for item in toRemove {
                    await self.removeAppleCalendarOrReminder(for: item)
                }
            }
        }

        if !rec.appleItemsToUpdate.isEmpty {
            let toUpdate = rec.appleItemsToUpdate
            Task {
                for item in toUpdate {
                    if item.kind == .calendarEvent && self.preferences.syncAppleCalendar {
                        _ = try? await EventKitBridge.shared.createOrUpdateCalendarEvent(for: item)
                    } else if item.kind == .task && self.preferences.syncAppleReminders {
                        _ = try? await EventKitBridge.shared.createOrUpdateReminder(
                            for: item,
                            preferredListId: item.suggestedReminderListId ?? self.preferences.appleRemindersDefaultListId
                        )
                    }
                }
            }
        }

        if !rec.mutationsToPush.isEmpty {
            let toPush = rec.mutationsToPush
            Task {
                for item in toPush {
                    await self.pushReconciledMutation(for: item)
                }
                await self.refreshBriefing()
            }
        }
    }

    private func pushReconciledMutation(for item: ActionItem) async {
        let mutationKind: CloudMutationKind
        switch item.status {
        case .dismissed:
            mutationKind = .dismiss
        case .undone:
            mutationKind = .undo
        case .completed:
            mutationKind = .complete
        default:
            mutationKind = .update
        }

        let outboxEntry = PendingCloudMutation(itemId: item.id, kind: mutationKind)
        pendingMutations = OfflineMutationQueue.enqueue(outboxEntry, into: pendingMutations)
        persistAndReloadWidgets()

        do {
            switch mutationKind {
            case .dismiss:
                _ = try await performAuthedCloudCall {
                    try await self.api.patchAction(id: item.id, patch: ActionItemPatch(status: .dismissed))
                }
            case .undo:
                _ = try await performAuthedCloudCall {
                    try await self.api.undoAction(id: item.id)
                }
            case .complete:
                _ = try await performAuthedCloudCall {
                    try await self.api.completeAction(id: item.id, completed: true)
                }
            case .update:
                let patch = makeUpdatePatch(for: item)
                _ = try await performAuthedCloudCall {
                    try await self.api.patchAction(id: item.id, patch: patch)
                }
            case .create, .approve, .uncomplete:
                break
            }
            pendingMutations.removeAll { $0.id == outboxEntry.id }
            persistAndReloadWidgets()
        } catch {
            if isClientDropError(error) {
                pendingMutations.removeAll { $0.id == outboxEntry.id }
                persistAndReloadWidgets()
            }
        }
    }

    func proofreadOnStop() async {
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 15, cloudReachable else { return }
        busyProof = true
        defer { busyProof = false }
        do {
            var result = try await api.proofread(text: trimmed)
            if result.text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != false {
                result.text = trimmed
            }
            proofResult = result
            if !result.corrected.isEmpty {
                transcript = result.corrected
                lastSentText = result.corrected
            }
        } catch {
            // Proofread is cosmetic; silently keep raw transcript if offline.
        }
    }

    func revertProofreadCorrections() {
        guard let original = proofResult?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !original.isEmpty else {
            return
        }
        proofResult = nil
        transcript = original
        MeekerHaptics.lightTap()
        showToast("Reverted AI proofread edits.")
        onTranscriptChanged(original)
    }

    func dismissProofreadCorrections() {
        guard var current = proofResult else { return }
        current.corrections = []
        proofResult = current
        MeekerHaptics.lightTap()
    }

    func replaceFlaggedWord(_ token: WordToken, with replacement: String) {
        let updated = TranscriptCorrector.applyCorrections(
            base: transcript,
            words: proofResult?.words ?? [token],
            corrections: [TranscriptCorrection(index: proofResult?.words.firstIndex(of: token) ?? 0, from: token.text, to: replacement)]
        )
        transcript = updated
        if var proof = proofResult, let idx = proof.words.firstIndex(of: token) {
            proof.words[idx].text = replacement
            proof.words[idx].confidence = 1.0
            proof.words[idx].alternatives = nil
            proofResult = proof
        }
        onTranscriptChanged(updated)
    }

    // MARK: - Action Execution, Autonomy Consent Gate & Undo

    private func runAutonomyPassIfNeeded() async {
        guard preferences.autonomyMode != .manual else { return }
        // Never auto-execute half-spoken fragments while the microphone is still open or finalizing.
        guard !speech.isRecording, !isFinalizingRecording else { return }
        for item in activeSessionItems {
            guard !autoExecutingIds.contains(item.id),
                  !inFlightActionIds.contains(item.id),
                  !item.isAnyBackgroundJobActive,
                  AutonomyGate.isAutoExecutable(item, mode: preferences.autonomyMode, allowUncertain: preferences.allowUncertain)
            else { continue }
            autoExecutingIds.insert(item.id)
            await approveAction(item)
            autoExecutingIds.remove(item.id)
        }
    }

    func approveAction(_ item: ActionItem) async {
        guard !inFlightActionIds.contains(item.id) else { return }
        inFlightActionIds.insert(item.id)
        defer { inFlightActionIds.remove(item.id) }
        let accountReq = accountSession.request(for: cloudSettings)
        // A conflict resolution or edit can be followed immediately by approval.
        // Finish its PATCH before the server reads the action for execution.
        await pendingActionWrites[item.id]?.task.value
        guard accountSession.accepts(accountReq, in: cloudSettings), !isDismissedOrUndoneLocally(id: item.id) else { return }
        if item.kind == .calendarEvent {
            guard !item.needsStartTime else {
                showToast("Choose a start time before scheduling.")
                return
            }
            if let overlap = await scheduleConflict(for: item) {
                if let index = actionItems.firstIndex(where: { $0.id == item.id }) {
                    actionItems[index].conflictWarning = overlap.warning
                }
                MeekerHaptics.scheduleConflict()
                showToast("This time overlaps \(overlap.conflictingTitle). Choose another time.")
                return
            }
        }

        if item.status == .failed, let idx = actionItems.firstIndex(where: { $0.id == item.id }) {
            actionItems[idx].error = nil
        }

        // 1. Optional native Apple Calendar / Reminders sync
        var appleId = item.appleEventId
        if item.kind == .calendarEvent && preferences.syncAppleCalendar {
            appleId = try? await EventKitBridge.shared.createOrUpdateCalendarEvent(for: item)
        } else if item.kind == .task && preferences.syncAppleReminders {
            appleId = try? await EventKitBridge.shared.createOrUpdateReminder(
                for: item,
                preferredListId: item.suggestedReminderListId ?? preferences.appleRemindersDefaultListId
            )
        }

        // 2. Live Cloud Run execution — ALWAYS attempt when a valid Cloud URL is configured
        //    (never skip due to a stale `cloudReachable == false` flag!) and auto-retry once on HTTP 401.
        let hasCloudURL = cloudSettings.serverURL.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http")
        var lastCloudError: Error?

        let hasUnsyncedEdit = pendingMutations.contains { $0.itemId == item.id && ($0.kind == .update || $0.kind == .create) }
        if hasCloudURL && !hasUnsyncedEdit {
            await ensureFirebaseAuthSession()

            // For Research queries: honor explicit Studio deliverables (Google Slides deck, Google Sheet,
            // or White Paper) directly — including retrying failed deliverables instead of falling back
            // to a quick text search!
            if item.kind == .searchQuery {
                guard !isDismissedOrUndoneLocally(id: item.id) else { return }
                if item.isAnyBackgroundJobActive && item.status != .failed {
                    showToast("Already generating \"\(item.title)\" in background.")
                    return
                }
                if preferences.enableCompletionNotifications {
                    Task { await MeekerNotificationManager.shared.requestAuthorizationIfNeeded() }
                }
                let effectiveArtifact: RequestedArtifactKind? = item.requestedArtifact
                    ?? (item.notes.hasPrefix("Full illustrated White Paper") ? .whitepaper : nil)

                if effectiveArtifact == .slides && (!item.hasCompletedGoogleSlides || item.status == .failed) && !item.isGeneratingGoogleSlides {
                    do {
                        try await startGoogleSlidesDeck(
                            for: item,
                            targetSlideCount: item.requestedSlideCount,
                            audience: item.deliverableAudience,
                            instructions: item.deliverableInstructions,
                            force: item.status == .failed || item.hasCompletedGoogleSlides
                        )
                    } catch {
                        showToast("Google Slides: \(error.localizedDescription)")
                    }
                    return
                }
                if effectiveArtifact == .sheet && (!item.hasCompletedGoogleSheet || item.status == .failed) && !item.isGeneratingGoogleSheet {
                    do {
                        try await startGoogleSheet(
                            for: item,
                            force: item.status == .failed || item.hasCompletedGoogleSheet
                        )
                    } catch {
                        showToast("Google Sheet: \(error.localizedDescription)")
                    }
                    return
                }
                if effectiveArtifact == .infographic && (!item.hasCompletedInfographic || item.status == .failed) && !item.isGeneratingInfographic {
                    do {
                        try await startInfographic(
                            for: item,
                            orientation: item.requestedInfographicOrientation ?? preferences.defaultInfographicOrientation,
                            instructions: item.deliverableInstructions,
                            force: item.status == .failed || item.hasCompletedInfographic
                        )
                    } catch {
                        showToast("Infographic: \(error.localizedDescription)")
                    }
                    return
                }
                if effectiveArtifact == .video && (!item.hasCompletedVideo || item.status == .failed) && !item.isGeneratingVideo {
                    do {
                        let hasCompletedWP = item.whitePaperId != nil && (whitePaperReport(for: item)?.status == .completed || item.hasCompletedWhitePaper)
                        let hasSubstantiveBrief = (item.detailedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines).count ?? 0) >= 180
                        if hasCompletedWP || hasSubstantiveBrief {
                            try await startVideo(
                                for: item,
                                instructions: item.deliverableInstructions,
                                force: item.status == .failed || item.hasCompletedVideo
                            )
                        } else {
                            try await startStandaloneVideo(
                                query: item.title,
                                actionItemId: item.id,
                                instructions: item.deliverableInstructions
                            )
                        }
                    } catch {
                        showToast("Video Overview: \(error.localizedDescription)")
                    }
                    return
                }
                if effectiveArtifact == .studyDeck,
                   let wpId = item.whitePaperId, !wpId.isEmpty,
                   (!item.hasCompletedStudyDeck || item.status == .failed),
                   !item.isGeneratingStudyDeck {
                    _ = await generateStudyDeck(
                        for: wpId,
                        instructions: item.deliverableInstructions,
                        force: item.status == .failed || item.hasCompletedStudyDeck
                    )
                    return
                }
                if effectiveArtifact == .interactiveExplainer,
                   let wpId = item.whitePaperId, !wpId.isEmpty,
                   (!item.hasCompletedInteractiveExplainer || item.status == .failed),
                   !item.isGeneratingInteractiveExplainer {
                    _ = await generateInteractiveExplainer(
                        for: wpId,
                        instructions: item.deliverableInstructions,
                        force: item.status == .failed || item.hasCompletedInteractiveExplainer
                    )
                    return
                }
                if effectiveArtifact == .knowledgeMap,
                   let wpId = item.whitePaperId, !wpId.isEmpty,
                   (!item.hasCompletedKnowledgeMap || item.status == .failed),
                   !item.isGeneratingKnowledgeMap {
                    _ = await generateKnowledgeMap(
                        for: wpId,
                        instructions: item.deliverableInstructions,
                        force: item.status == .failed || item.hasCompletedKnowledgeMap
                    )
                    return
                }
                if effectiveArtifact == .practiceExam,
                   let wpId = item.whitePaperId, !wpId.isEmpty,
                   (!item.hasCompletedPracticeExam || item.status == .failed),
                   !item.isGeneratingPracticeExam {
                    _ = await generatePracticeExam(
                        for: wpId,
                        instructions: item.deliverableInstructions,
                        force: item.status == .failed || item.hasCompletedPracticeExam
                    )
                    return
                }
                if effectiveArtifact == .decisionMatrix,
                   let wpId = item.whitePaperId, !wpId.isEmpty,
                   (!item.hasCompletedDecisionMatrix || item.status == .failed),
                   !item.isGeneratingDecisionMatrix {
                    _ = await generateDecisionMatrix(
                        for: wpId,
                        instructions: item.deliverableInstructions,
                        force: item.status == .failed || item.hasCompletedDecisionMatrix
                    )
                    return
                }
                if effectiveArtifact == .whitepaper && (!item.hasCompletedWhitePaper || item.status == .failed) && !item.isWhitePaperGenerating {
                    await upgradeToWhitePaper(item)
                    return
                }

                showToast("Researching \"\(item.title)\" with Gemini...")
                do {
                    let res = try await performAuthedCloudCall {
                        try await self.api.approveAction(id: item.id)
                    }
                    guard accountSession.accepts(accountReq, in: cloudSettings), !isDismissedOrUndoneLocally(id: item.id) else { return }
                    if var serverItem = res.item,
                       serverItem.isAnyBackgroundJobActive || serverItem.whitePaperStatus?.isInProgress == true {
                        cloudReachable = true
                        serverItem.appleEventId = appleId ?? serverItem.appleEventId
                        replaceItem(serverItem)
                        syncLocalBriefingWithCurrentActions()
                        persistAndReloadWidgets()
                        MeekerHaptics.actionApproved()
                        if let wpId = serverItem.whitePaperId, serverItem.whitePaperStatus?.isInProgress == true {
                            startPollingWhitePaper(reportId: wpId, itemId: serverItem.id)
                            showToast("Deep Research started — this can take several minutes; we'll notify you when ready.")
                        } else {
                            showToast("Started \"\(serverItem.title)\" in background.")
                        }
                        return
                    }
                    if var serverItem = res.item,
                       serverItem.status == .completed,
                       let ans = serverItem.condensedAnswer, !ans.isEmpty,
                       !Self.isLegacyOfflineStubAnswer(ans) {
                        cloudReachable = true
                        serverItem.appleEventId = appleId ?? serverItem.appleEventId
                        replaceItem(serverItem)
                        syncLocalBriefingWithCurrentActions()
                        persistAndReloadWidgets()
                        MeekerHaptics.actionApproved()
                        MeekerNotificationManager.shared.notifyResearchReady(
                            item: serverItem,
                            enabled: preferences.enableCompletionNotifications
                        )
                        showToast("Research brief ready for \"\(serverItem.title)\"")
                        return
                    }
                } catch is CancellationError {
                    return
                } catch {
                    lastCloudError = error
                }

                // Direct live Gemini Google Search grounding (/api/search) — works even for
                // local-only, QuickAdd, or starter research queries not yet stored in Firestore!
                guard accountSession.accepts(accountReq, in: cloudSettings), !isDismissedOrUndoneLocally(id: item.id) else { return }
                do {
                    let res = try await performAuthedCloudCall {
                        try await self.api.searchGrounded(query: item.title, depth: .brief)
                    }
                    guard accountSession.accepts(accountReq, in: cloudSettings), !isDismissedOrUndoneLocally(id: item.id) else { return }
                    cloudReachable = true
                    var updated = item
                    updated.status = .completed
                    updated.condensedAnswer = res.condensed
                    updated.detailedAnswer = res.inDepth
                    updated.sources = res.sources
                    updated.error = nil
                    updated.updatedAt = DateFormatting.isoString()
                    replaceItem(updated)
                    syncLocalBriefingWithCurrentActions()
                    persistAndReloadWidgets()
                    MeekerHaptics.actionApproved()
                    MeekerNotificationManager.shared.notifyResearchReady(
                        item: updated,
                        enabled: preferences.enableCompletionNotifications
                    )
                    showToast("Research brief ready for \"\(item.title)\"")
                    return
                } catch is CancellationError {
                    return
                } catch {
                    lastCloudError = error
                }

                guard accountSession.accepts(accountReq, in: cloudSettings), !isDismissedOrUndoneLocally(id: item.id) else { return }
                // NEVER stamp a fake ".completed" offline placeholder! Mark failed with the real reason
                // so the user sees why and can tap "Run Search" again in 1 tap.
                var failed = item
                failed.status = .failed
                failed.condensedAnswer = nil
                failed.detailedAnswer = nil
                let rawReason = (lastCloudError?.localizedDescription ?? "Unable to reach Meeker Cloud")
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "."))
                failed.error = "Live search failed: \(rawReason). Tap Retry Search to try again."
                failed.updatedAt = DateFormatting.isoString()
                replaceItem(failed)
                persistAndReloadWidgets()
                MeekerHaptics.warning()
                showToast("Search failed: \(lastCloudError?.localizedDescription ?? "Check connection")")
                return
            }

            // Tasks & Calendar Events: execute against Cloud Run with automatic 401 refresh retry and account fencing.
            guard accountSession.accepts(accountReq, in: cloudSettings), !isDismissedOrUndoneLocally(id: item.id) else {
                await removeAppleItem(kind: item.kind, identifier: appleId)
                return
            }
            do {
                let res = try await performAuthedCloudCall {
                    try await self.api.approveAction(id: item.id)
                }
                guard accountSession.accepts(accountReq, in: cloudSettings), !isDismissedOrUndoneLocally(id: item.id) else {
                    await removeAppleItem(kind: item.kind, identifier: appleId)
                    return
                }
                if var serverItem = res.item {
                    cloudReachable = true
                    serverItem.appleEventId = appleId ?? serverItem.appleEventId
                    replaceItem(serverItem)
                    syncLocalBriefingWithCurrentActions()
                    persistAndReloadWidgets()
                    MeekerHaptics.actionApproved()
                    showToast(approvalToast(for: serverItem))
                    return
                }
            } catch is CancellationError {
                return
            } catch {
                lastCloudError = error
            }
        }

        guard accountSession.accepts(accountReq, in: cloudSettings), !isDismissedOrUndoneLocally(id: item.id) else {
            await removeAppleItem(kind: item.kind, identifier: appleId)
            return
        }

        // 3. Offline / Local execution fallback for Tasks & Calendar Events (never for Research).
        var updated = item
        updated.appleEventId = appleId
        switch item.kind {
        case .calendarEvent:
            updated.status = .scheduled
            updated.externalId = updated.externalId ?? "local-evt-\(Int(Date().timeIntervalSince1970))"
        case .task:
            updated.status = .created
            updated.externalId = updated.externalId ?? "local-task-\(Int(Date().timeIntervalSince1970))"
        case .searchQuery:
            updated.status = .failed
            updated.error = hasCloudURL ? "Sync the edited proposal and retry research." : "Connect Meeker in Settings to start research."
        }
        updated.updatedAt = DateFormatting.isoString()
        replaceItem(updated)
        if (hasUnsyncedEdit || !cloudReachable) && item.kind != .searchQuery {
            queueOfflineMutation(itemId: item.id, kind: .approve)
        }
        syncLocalBriefingWithCurrentActions()
        persistAndReloadWidgets()
        MeekerHaptics.actionApproved()
        showToast(updated.error ?? approvalToast(for: updated))
    }

    func toggleTaskCompleted(
        _ item: ActionItem,
        syncToEventKit: Bool = true,
        playFocusCompletionHaptic: Bool = false
    ) async {
        let nextCompleted = item.status != .completed
        if nextCompleted {
            if playFocusCompletionHaptic {
                MeekerHaptics.focusCompleted()
            } else {
                MeekerHaptics.actionApproved()
            }
        } else {
            MeekerHaptics.taskCompleted()
        }
        if nextCompleted && activeFocusSession?.itemId == item.id {
            activeFocusSession = nil
        }
        var updated = item
        updated.status = nextCompleted ? .completed : (item.externalId != nil ? .created : .pending)
        updated.updatedAt = DateFormatting.isoString()
        replaceItem(updated)

        var spawnedOccurrence: ActionItem?
        var spawnedCreateMutationId: String?
        if nextCompleted, let nextOccurrence = RecurrenceRule.spawnNextOccurrence(from: item) {
            actionItems.insert(nextOccurrence, at: 0)
            spawnedOccurrence = nextOccurrence
            let createMut = PendingCloudMutation(itemId: nextOccurrence.id, kind: .create)
            pendingMutations = OfflineMutationQueue.enqueue(createMut, into: pendingMutations)
            spawnedCreateMutationId = createMut.id
            showToast("Completed — next \"\(item.title)\" due \(nextOccurrence.dueDate ?? "soon")")
        }
        let kind: CloudMutationKind = nextCompleted ? .complete : .uncomplete
        let mutation = PendingCloudMutation(itemId: item.id, kind: kind)
        pendingMutations = OfflineMutationQueue.enqueue(mutation, into: pendingMutations)
        syncLocalBriefingWithCurrentActions(removedTitle: nextCompleted ? item.title : nil)
        persistAndReloadWidgets(markLocalMutation: true)

        if syncToEventKit, let appleId = item.appleEventId, item.kind == .task {
            Task {
                await EventKitBridge.shared.setReminderCompleted(identifier: appleId, completed: nextCompleted)
            }
        }

        let bgKey = "meeker-complete-\(item.id)"
        beginManagedBackgroundTask(key: bgKey)
        defer { endManagedBackgroundTask(key: bgKey) }

        do {
            let res = try await performAuthedCloudCall {
                try await self.api.completeAction(id: item.id, completed: nextCompleted)
            }
            if let serverItem = res.item {
                var synced = serverItem
                if synced.appleEventId == nil { synced.appleEventId = item.appleEventId }
                replaceItem(synced)
            }
            pendingMutations.removeAll { $0.id == mutation.id }
            if let spawnedOccurrence {
                if let serverSpawn = try? await performAuthedCloudCall({ try await self.api.createAction(spawnedOccurrence) }) {
                    replaceItem(serverSpawn)
                    if let cid = spawnedCreateMutationId {
                        pendingMutations.removeAll { $0.id == cid }
                    }
                }
            }
            persistAndReloadWidgets(markLocalMutation: true)
            scheduleBriefingRefresh()
        } catch {
            if isClientDropError(error) {
                pendingMutations.removeAll { $0.id == mutation.id }
                persistAndReloadWidgets(markLocalMutation: true)
            }
        }
    }

    func undoAction(_ item: ActionItem) async {
        if activeFocusSession?.itemId == item.id {
            activeFocusSession = nil
        }
        let oldAppleId = item.appleEventId
        var updated = item
        updated.status = .undone
        updated.externalId = nil
        updated.appleEventId = nil
        updated.updatedAt = DateFormatting.isoString()
        replaceItem(updated)
        let mutation = PendingCloudMutation(itemId: item.id, kind: .undo)
        pendingMutations = OfflineMutationQueue.enqueue(mutation, into: pendingMutations)
        refreshLocalConflicts()
        syncLocalBriefingWithCurrentActions(removedTitle: item.title)
        persistAndReloadWidgets(markLocalMutation: true)
        MeekerHaptics.warning()
        showToast("Undid \"\(item.title)\"")

        let kind = item.kind
        Task {
            await self.removeAppleItem(kind: kind, identifier: oldAppleId)
        }

        let bgKey = "meeker-undo-\(item.id)"
        beginManagedBackgroundTask(key: bgKey)
        defer { endManagedBackgroundTask(key: bgKey) }

        do {
            let res = try await performAuthedCloudCall {
                try await self.api.undoAction(id: item.id)
            }
            if let serverItem = res.item {
                replaceItem(serverItem)
            }
            pendingMutations.removeAll { $0.id == mutation.id }
            persistAndReloadWidgets(markLocalMutation: true)
            scheduleBriefingRefresh()
        } catch {
            if isClientDropError(error) {
                pendingMutations.removeAll { $0.id == mutation.id }
                persistAndReloadWidgets(markLocalMutation: true)
            }
        }
    }

    private func queueOfflineMutation(itemId: String, kind: CloudMutationKind) {
        lastActionsETag = nil
        pendingMutations = OfflineMutationQueue.enqueue(
            PendingCloudMutation(itemId: itemId, kind: kind),
            into: pendingMutations
        )
    }

    @discardableResult
    func flushPendingCloudMutations() async -> Int {
        guard !isFlushingPendingMutations, hasCloudURL(), !pendingMutations.isEmpty else { return 0 }
        isFlushingPendingMutations = true
        defer { isFlushingPendingMutations = false }

        let flushRequest = accountSession.request(for: cloudSettings)
        let snapshot = OfflineMutationQueue.orderedForFlush(pendingMutations)
        var flushed = 0
        var didMutateQueueOrItems = false
        var blockedItems = Set<String>()

        flushLoop: for mutation in snapshot {
            guard accountSession.accepts(flushRequest, in: cloudSettings) else { break flushLoop }
            guard pendingActionWrites[mutation.itemId] == nil,
                  !inFlightActionIds.contains(mutation.itemId),
                  !blockedItems.contains(mutation.itemId),
                  pendingMutations.contains(where: { $0.id == mutation.id }) else { continue }
            do {
                let serverItem: ActionItem?
                switch mutation.kind {
                case .create:
                    if let localItem = actionItems.first(where: { $0.id == mutation.itemId }) {
                        let created = try await performAuthedCloudCall {
                            try await self.api.createAction(localItem)
                        }
                        guard accountSession.accepts(flushRequest, in: cloudSettings) else { break flushLoop }
                        var synced = created
                        let latestLocal = actionItems.first(where: { $0.id == mutation.itemId }) ?? localItem
                        if synced.appleEventId == nil {
                            synced.appleEventId = latestLocal.appleEventId
                        }
                        if synced.conflictWarning == nil {
                            synced.conflictWarning = latestLocal.conflictWarning
                        }
                        serverItem = synced
                    } else {
                        serverItem = nil
                    }
                case .approve:
                    let res = try await performAuthedCloudCall {
                        try await self.api.approveAction(id: mutation.itemId)
                    }
                    guard accountSession.accepts(flushRequest, in: cloudSettings) else { break flushLoop }
                    serverItem = res.item
                case .complete:
                    let res = try await performAuthedCloudCall {
                        try await self.api.completeAction(id: mutation.itemId, completed: true)
                    }
                    guard accountSession.accepts(flushRequest, in: cloudSettings) else { break flushLoop }
                    serverItem = res.item
                case .uncomplete:
                    let res = try await performAuthedCloudCall {
                        try await self.api.completeAction(id: mutation.itemId, completed: false)
                    }
                    guard accountSession.accepts(flushRequest, in: cloudSettings) else { break flushLoop }
                    serverItem = res.item
                case .undo:
                    let res = try await performAuthedCloudCall {
                        try await self.api.undoAction(id: mutation.itemId)
                    }
                    guard accountSession.accepts(flushRequest, in: cloudSettings) else { break flushLoop }
                    serverItem = res.item
                case .dismiss:
                    let res = try await performAuthedCloudCall {
                        try await self.api.patchAction(id: mutation.itemId, patch: ActionItemPatch(status: .dismissed))
                    }
                    guard accountSession.accepts(flushRequest, in: cloudSettings) else { break flushLoop }
                    serverItem = res.item
                case .update:
                    if let localItem = actionItems.first(where: { $0.id == mutation.itemId }) {
                        let patch = makeUpdatePatch(for: localItem)
                        let res = try await performAuthedCloudCall {
                            try await self.api.patchAction(id: mutation.itemId, patch: patch)
                        }
                        guard accountSession.accepts(flushRequest, in: cloudSettings) else { break flushLoop }
                        serverItem = res.item
                    } else {
                        serverItem = nil
                    }
                }
                let reconciled = ActionSyncMerger.reconcileIntentServerResponse(
                    serverItem: serverItem,
                    into: actionItems,
                    pendingMutations: pendingMutations,
                    expectedItemId: mutation.itemId,
                    activeUserId: cloudSettings.userId,
                    expectedMutationId: mutation.id
                )
                if reconciled.didRemoveMutation {
                    pendingMutations = reconciled.pendingMutations
                    flushed += 1
                    didMutateQueueOrItems = true
                }
                if reconciled.didUpdateItem {
                    actionItems = reconciled.actionItems
                    lastActionsETag = nil
                    didMutateQueueOrItems = true
                }
            } catch is CancellationError {
                break flushLoop
            } catch {
                guard accountSession.accepts(flushRequest, in: cloudSettings) else { break flushLoop }
                guard pendingMutations.contains(where: { $0.id == mutation.id }) else { continue }
                blockedItems.insert(mutation.itemId)
                let is404WithPendingCreate: Bool = {
                    guard mutation.kind != .create,
                          case let MeekerAPIError.httpError(code, _) = error,
                          code == 404 else {
                        return false
                    }
                    return pendingMutations.contains { $0.itemId == mutation.itemId && $0.kind == .create }
                }()
                if is404WithPendingCreate {
                    continue
                }
                // Drop 404/400 mutations for items absent from Firestore; if it was a dismiss, also drop the phantom locally.
                if isClientDropError(error) {
                    pendingMutations.removeAll { $0.id == mutation.id }
                    if mutation.kind == .dismiss {
                        actionItems.removeAll { $0.id == mutation.itemId && $0.sessionId != activeSessionId }
                    }
                    didMutateQueueOrItems = true
                } else {
                    pendingMutations = OfflineMutationQueue.markFailed(mutation.id, in: pendingMutations)
                    didMutateQueueOrItems = true
                }
            }
        }
        if didMutateQueueOrItems && accountSession.matches(flushRequest, in: cloudSettings) {
            persistAndReloadWidgets(markLocalMutation: flushed > 0, reloadWidgets: false)
        }
        return flushed
    }

    func dismissAction(_ item: ActionItem) {
        if activeFocusSession?.itemId == item.id {
            activeFocusSession = nil
        }
        let oldAppleId = item.appleEventId
        var updated = item
        updated.status = .dismissed
        updated.appleEventId = nil
        updated.externalId = nil
        updated.condensedAnswer = nil
        updated.detailedAnswer = nil
        updated.sources = nil
        cancelLiveResearchPollTask(itemId: item.id)
        var dismissedReportIds: [String] = []
        if let wpId = item.whitePaperId {
            dismissedReportIds.append(wpId)
            cancelAllPollTasks(forReportId: wpId)
            invalidateAllCachedInfographicImages(for: wpId)
            invalidateAllCachedVideos(for: wpId)
            whitePaperReports.removeValue(forKey: wpId)
            wpCache.removeReport(reportId: wpId)
        }
        let briefIds = [
            Self.briefSlidesReportId(for: item.id),
            Self.briefSheetReportId(for: item.id),
            Self.briefInfographicReportId(for: item.id),
            Self.briefVideoReportId(for: item.id),
            Self.briefTutorialReportId(for: item.id),
            Self.briefStudyDeckReportId(for: item.id),
            Self.briefExplainerReportId(for: item.id),
        ]
        for briefId in briefIds {
            dismissedReportIds.append(briefId)
            cancelAllPollTasks(forReportId: briefId)
            whitePaperReports.removeValue(forKey: briefId)
            wpCache.removeReport(reportId: briefId)
        }
        invalidateAllCachedInfographicImages(for: Self.briefInfographicReportId(for: item.id))
        invalidateAllCachedVideos(for: Self.briefVideoReportId(for: item.id))
        pruneRecentOpenedArtifactIds(forReportIds: dismissedReportIds)
        updated.clearResearchArtifacts()
        updated.error = nil
        updated.updatedAt = DateFormatting.isoString()
        replaceItem(updated)
        let mutation = PendingCloudMutation(itemId: item.id, kind: .dismiss)
        pendingMutations = OfflineMutationQueue.enqueue(mutation, into: pendingMutations)
        refreshLocalConflicts()
        syncLocalBriefingWithCurrentActions(removedTitle: item.title)
        persistAndReloadWidgets(markLocalMutation: true)
        MeekerHaptics.lightTap()
        showToast("Deleted \"\(item.title)\"")

        let itemId = item.id
        let itemSessionId = item.sessionId
        let kind = item.kind
        let mutationId = mutation.id

        // Clean up Apple Calendar / Reminders asynchronously so EventKit never blocks the cloud DELETE/PATCH.
        if let oldAppleId, !oldAppleId.isEmpty {
            Task {
                await self.removeAppleItem(kind: kind, identifier: oldAppleId)
            }
        }

        // Persist the deletion to Firestore inside a background-protected task so switching apps can't drop it.
        let dismissReq = accountSession.request(for: cloudSettings)
        Task {
            let bgKey = "meeker-dismiss-\(itemId)"
            self.beginManagedBackgroundTask(key: bgKey)
            defer { self.endManagedBackgroundTask(key: bgKey) }

            do {
                let res = try await self.performAuthedCloudCall {
                    try await self.api.patchAction(id: itemId, patch: ActionItemPatch(status: .dismissed))
                }
                guard self.accountSession.accepts(dismissReq, in: self.cloudSettings) else { return }
                if let serverItem = res.item {
                    self.replaceItem(serverItem)
                }
                self.pendingMutations.removeAll { $0.id == mutationId }
                self.persistAndReloadWidgets(markLocalMutation: true)
                self.scheduleBriefingRefresh()
            } catch is CancellationError {
                return
            } catch {
                guard self.accountSession.accepts(dismissReq, in: self.cloudSettings) else { return }
                if self.isClientDropError(error) {
                    // Item does not exist in Firestore (e.g. legacy cross-UID or local-only item) — remove phantom completely.
                    self.pendingMutations.removeAll { $0.id == mutationId }
                    if itemSessionId != self.activeSessionId {
                        self.actionItems.removeAll { $0.id == itemId }
                    }
                    self.persistAndReloadWidgets(markLocalMutation: true)
                    self.scheduleBriefingRefresh()
                } else {
                    self.persistAndReloadWidgets(markLocalMutation: true, reloadWidgets: false)
                    self.showToast("Offline — deletion queued and will sync automatically.")
                }
            }
        }
    }

    func togglePinAction(_ item: ActionItem) {
        var updated = item
        updated.pinned = !(item.pinned ?? false)
        updated.updatedAt = DateFormatting.isoString()
        replaceItem(updated)
        let mutation = PendingCloudMutation(itemId: item.id, kind: .update)
        pendingMutations = OfflineMutationQueue.enqueue(mutation, into: pendingMutations)
        syncLocalBriefingWithCurrentActions()
        persistAndReloadWidgets(markLocalMutation: true)
        MeekerHaptics.lightTap()
        let pinned = updated.pinned
        let itemId = item.id
        let mutationId = mutation.id
        Task {
            do {
                _ = try await self.performAuthedCloudCall {
                    try await self.api.patchAction(id: itemId, patch: ActionItemPatch(pinned: pinned))
                }
                self.pendingMutations.removeAll { $0.id == mutationId }
                self.persistAndReloadWidgets()
            } catch {
                if self.isClientDropError(error) {
                    self.pendingMutations.removeAll { $0.id == mutationId }
                    self.persistAndReloadWidgets()
                }
            }
        }
    }

    private func computeSnoozedTask(_ item: ActionItem, byDays days: Int, referenceDate: Date = Date()) -> ActionItem {
        let cal = Calendar.current
        let due = ReminderDeadline(item.dueDate, referenceDate: referenceDate, calendar: cal)
        let nextDate = cal.date(byAdding: .day, value: max(1, days), to: due.baseDay) ?? due.baseDay
        var snoozed = item
        snoozed.dueDate = due.moved(to: nextDate)
        snoozed.updatedAt = DateFormatting.isoString(referenceDate)
        return snoozed
    }

    func snoozeTask(_ item: ActionItem, byDays days: Int = 1) {
        guard item.kind == .task, item.status != .completed else { return }
        guard let live = actionItems.first(where: { $0.id == item.id }) else { return }
        let snoozed = computeSnoozedTask(live, byDays: days)
        replaceItem(snoozed)
        let mutation = PendingCloudMutation(itemId: snoozed.id, kind: .update)
        pendingMutations = OfflineMutationQueue.enqueue(mutation, into: pendingMutations)
        syncLocalBriefingWithCurrentActions()
        persistAndReloadWidgets(markLocalMutation: true)
        MeekerHaptics.lightTap()
        let label = snoozed.dueDate ?? "tomorrow"
        showToast("Snoozed \"\(item.title)\" to \(label)")
        let itemId = snoozed.id
        let dueDate = snoozed.dueDate
        let mutationId = mutation.id
        let snoozeReq = accountSession.request(for: cloudSettings)
        Task {
            if self.preferences.syncAppleReminders, snoozed.appleEventId != nil {
                _ = try? await EventKitBridge.shared.createOrUpdateReminder(
                    for: snoozed,
                    preferredListId: snoozed.suggestedReminderListId ?? self.preferences.appleRemindersDefaultListId
                )
            }
            guard self.accountSession.accepts(snoozeReq, in: self.cloudSettings) else { return }
            guard let dueDate else {
                self.pendingMutations.removeAll { $0.id == mutationId }
                self.persistAndReloadWidgets()
                return
            }
            do {
                _ = try await self.performAuthedCloudCall {
                    try await self.api.patchAction(id: itemId, patch: ActionItemPatch(dueDate: dueDate))
                }
                guard self.accountSession.accepts(snoozeReq, in: self.cloudSettings) else { return }
                self.pendingMutations.removeAll { $0.id == mutationId }
                self.persistAndReloadWidgets(markLocalMutation: true)
                self.scheduleBriefingRefresh()
            } catch is CancellationError {
                return
            } catch {
                guard self.accountSession.accepts(snoozeReq, in: self.cloudSettings) else { return }
                if self.isClientDropError(error) {
                    self.pendingMutations.removeAll { $0.id == mutationId }
                    self.persistAndReloadWidgets()
                }
            }
        }
    }

    func snoozeTaskToNextMonday(_ item: ActionItem) {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let due = item.dueDate.flatMap(DateFormatting.parseISO) ?? today
        let weekday = cal.component(.weekday, from: max(today, due))
        let daysUntilMonday = ((9 - weekday) % 7 == 0) ? 7 : ((9 - weekday) % 7)
        snoozeTask(item, byDays: daysUntilMonday)
    }

    func duplicateAction(_ item: ActionItem) {
        let nowISO = DateFormatting.isoString()
        let isProject = item.kind == .searchQuery
        let copyId = isProject
            ? "act_proj_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased())"
            : "act_\(UUID().uuidString.prefix(12).lowercased())"
        let copySessionId = isProject
            ? "sess_proj_\(UUID().uuidString.lowercased())"
            : item.sessionId
        let copy = ActionItem(
            id: copyId,
            userId: cloudSettings.userId,
            sessionId: copySessionId,
            kind: item.kind,
            title: item.title,
            notes: item.notes,
            status: .pending,
            start: item.start,
            end: item.end,
            allDay: item.allDay,
            timeZone: item.timeZone,
            dueDate: item.dueDate,
            uncertain: false,
            explicitCommand: true,
            sourceText: isProject ? nil : item.sourceText,
            speaker: item.speaker,
            assignee: item.assignee,
            requestedBy: item.requestedBy,
            requestedArtifact: item.requestedArtifact,
            requestedSlideCount: item.requestedSlideCount,
            requestedInfographicOrientation: item.requestedInfographicOrientation,
            deliverableAudience: item.deliverableAudience,
            deliverableInstructions: item.deliverableInstructions,
            suggestedReminderListId: item.suggestedReminderListId,
            suggestedReminderListName: item.suggestedReminderListName,
            pinned: false,
            priority: item.priority,
            tags: item.tags,
            recurrence: item.recurrence,
            createdAt: nowISO,
            updatedAt: nowISO
        )
        if let idx = actionItems.firstIndex(where: { $0.id == item.id }) {
            actionItems.insert(copy, at: idx + 1)
        } else {
            actionItems.insert(copy, at: 0)
        }
        let createMut = PendingCloudMutation(itemId: copy.id, kind: .create)
        pendingMutations = OfflineMutationQueue.enqueue(createMut, into: pendingMutations)
        refreshLocalConflicts()
        syncLocalBriefingWithCurrentActions()
        persistAndReloadWidgets(markLocalMutation: true)
        MeekerHaptics.lightTap()
        showToast("Duplicated \"\(item.title)\"")
        let createMutId = createMut.id
        Task {
            if let serverItem = try? await self.performAuthedCloudCall({ try await self.api.createAction(copy) }) {
                self.replaceItem(serverItem)
                self.pendingMutations.removeAll { $0.id == createMutId }
                self.persistAndReloadWidgets(markLocalMutation: true)
                self.scheduleBriefingRefresh()
            }
        }
    }

    func convertActionKind(_ item: ActionItem, startingAt: Date? = nil, endingAt: Date? = nil) {
        guard item.kind == .task || item.kind == .calendarEvent else { return }
        if activeFocusSession?.itemId == item.id {
            activeFocusSession = nil
        }
        let oldId = item.id
        let oldKind = item.kind
        let oldAppleId = item.appleEventId
        let now = Date()
        let nowISO = DateFormatting.isoString(now)
        let cal = Calendar.current

        var converted = item
        converted.id = "act_\(UUID().uuidString.prefix(12).lowercased())"
        if item.kind == .task {
            converted.kind = .calendarEvent
            let baseStart: Date
            if let startingAt {
                baseStart = startingAt
            } else if let due = item.dueDate, let parsed = DateFormatting.parseISO(due) {
                baseStart = due.contains("T") ? parsed : (cal.date(bySettingHour: 9, minute: 0, second: 0, of: parsed) ?? parsed)
            } else {
                let nextHour = cal.date(byAdding: .hour, value: 1, to: now) ?? now.addingTimeInterval(3600)
                baseStart = cal.date(bySetting: .minute, value: 0, of: nextHour) ?? nextHour
            }
            let baseEnd = max(endingAt ?? baseStart.addingTimeInterval(1800), baseStart.addingTimeInterval(900))
            converted.start = DateFormatting.localISOString(baseStart)
            converted.end = DateFormatting.localISOString(baseEnd)
            converted.allDay = false
            converted.timeZone = TimeZone.current.identifier
            converted.dueDate = nil
            converted.status = .pending
            converted.externalId = nil
            converted.appleEventId = nil
        } else {
            converted.kind = .task
            if let startStr = item.start, startStr.count >= 10 {
                converted.dueDate = item.allDay == true ? String(startStr.prefix(10)) : startStr
            } else {
                converted.dueDate = DateFormatting.ymdString(now)
            }
            converted.start = nil
            converted.end = nil
            converted.allDay = nil
            converted.conflictWarning = nil
            converted.status = .pending
            converted.externalId = nil
            converted.appleEventId = nil
        }
        converted.createdAt = nowISO
        converted.updatedAt = nowISO

        var dismissedOld = item
        dismissedOld.status = .dismissed
        dismissedOld.externalId = nil
        dismissedOld.appleEventId = nil
        dismissedOld.updatedAt = nowISO

        if let idx = actionItems.firstIndex(where: { $0.id == oldId }) {
            actionItems[idx] = dismissedOld
            actionItems.insert(converted, at: idx)
        } else {
            actionItems.insert(converted, at: 0)
        }

        let dismissOldMutation = PendingCloudMutation(itemId: oldId, kind: .dismiss)
        let createNewMutation = PendingCloudMutation(itemId: converted.id, kind: .create)
        pendingMutations = OfflineMutationQueue.enqueue(dismissOldMutation, into: pendingMutations)
        pendingMutations = OfflineMutationQueue.enqueue(createNewMutation, into: pendingMutations)
        refreshLocalConflicts()
        syncLocalBriefingWithCurrentActions()
        persistAndReloadWidgets(markLocalMutation: true)
        MeekerHaptics.actionApproved()
        showToast("Converted \"\(item.title)\" to \(converted.kind.displayName)")

        let dismissMutationId = dismissOldMutation.id
        let createMutationId = createNewMutation.id
        let newItem = converted
        Task {
            await self.removeAppleItem(kind: oldKind, identifier: oldAppleId)
        }
        let convertReq = accountSession.request(for: cloudSettings)
        Task {
            let bgKey = "meeker-convert-\(oldId)"
            self.beginManagedBackgroundTask(key: bgKey)
            defer { self.endManagedBackgroundTask(key: bgKey) }

            do {
                _ = try await self.performAuthedCloudCall {
                    try await self.api.patchAction(id: oldId, patch: ActionItemPatch(status: .dismissed))
                }
                guard self.accountSession.accepts(convertReq, in: self.cloudSettings) else { return }
                self.pendingMutations.removeAll { $0.id == dismissMutationId }
            } catch is CancellationError {
                return
            } catch {
                guard self.accountSession.accepts(convertReq, in: self.cloudSettings) else { return }
                if self.isClientDropError(error) {
                    self.pendingMutations.removeAll { $0.id == dismissMutationId }
                }
            }
            if let serverItem = try? await self.performAuthedCloudCall({ try await self.api.createAction(newItem) }),
               self.accountSession.accepts(convertReq, in: self.cloudSettings) {
                self.replaceItem(serverItem)
                self.pendingMutations.removeAll { $0.id == createMutationId }
            }
            guard self.accountSession.accepts(convertReq, in: self.cloudSettings) else { return }
            self.persistAndReloadWidgets(markLocalMutation: true)
            self.scheduleBriefingRefresh()
        }
    }

    func saveEditedAction(_ edited: ActionItem) {
        var next = edited
        next.updatedAt = DateFormatting.isoString()
        replaceItem(next)
        let mutation = PendingCloudMutation(itemId: next.id, kind: .update)
        pendingMutations = OfflineMutationQueue.enqueue(mutation, into: pendingMutations)
        refreshLocalConflicts()
        syncLocalBriefingWithCurrentActions()
        persistAndReloadWidgets(markLocalMutation: true)

        let patch = makeUpdatePatch(for: next)
        let itemId = next.id
        let mutationId = mutation.id
        let editedSnapshot = next
        let prior = pendingActionWrites[itemId]?.task
        let task = Task {
            defer {
                if self.pendingActionWrites[itemId]?.id == mutationId {
                    self.pendingActionWrites[itemId] = nil
                }
            }
            await prior?.value
            guard !Task.isCancelled, self.actionItems.contains(where: { $0.id == itemId }) else { return }
            if editedSnapshot.kind == .calendarEvent
                && (editedSnapshot.appleEventId != nil || (editedSnapshot.status == .scheduled && self.preferences.syncAppleCalendar)) {
                if let appleId = try? await EventKitBridge.shared.createOrUpdateCalendarEvent(for: editedSnapshot),
                   appleId != editedSnapshot.appleEventId,
                   var current = self.actionItems.first(where: { $0.id == itemId }) {
                    current.appleEventId = appleId
                    self.replaceItem(current)
                    self.persistAndReloadWidgets()
                }
            } else if editedSnapshot.kind == .task
                && (editedSnapshot.appleEventId != nil || (editedSnapshot.status == .created && self.preferences.syncAppleReminders)) {
                if let appleId = try? await EventKitBridge.shared.createOrUpdateReminder(
                    for: editedSnapshot,
                    preferredListId: editedSnapshot.suggestedReminderListId ?? self.preferences.appleRemindersDefaultListId
                ),
                   appleId != editedSnapshot.appleEventId,
                   var current = self.actionItems.first(where: { $0.id == itemId }) {
                    current.appleEventId = appleId
                    self.replaceItem(current)
                    self.persistAndReloadWidgets()
                }
            }

            do {
                _ = try await self.performAuthedCloudCall {
                    try await self.api.patchAction(id: itemId, patch: patch)
                }
                self.pendingMutations.removeAll { $0.id == mutationId }
                self.persistAndReloadWidgets(markLocalMutation: true)
                self.scheduleBriefingRefresh()
            } catch {
                if self.isClientDropError(error) {
                    self.pendingMutations.removeAll { $0.id == mutationId }
                    self.persistAndReloadWidgets()
                }
            }
        }
        pendingActionWrites[itemId] = (mutationId, task)
    }

    func rerunResearch(_ item: ActionItem, depth: ResearchDepth = .brief) async {
        guard item.kind == .searchQuery, !isDismissedOrUndoneLocally(id: item.id) else { return }
        let req = accountSession.request(for: cloudSettings)
        do {
            let res = try await performAuthedCloudCall {
                try await self.api.searchGrounded(query: item.title, depth: depth)
            }
            guard accountSession.accepts(req, in: cloudSettings), !isDismissedOrUndoneLocally(id: item.id) else { return }
            cloudReachable = true
            var updated = item
            updated.status = .completed
            updated.condensedAnswer = res.condensed
            updated.detailedAnswer = res.inDepth
            updated.sources = res.sources
            updated.error = nil
            updated.updatedAt = DateFormatting.isoString()
            replaceItem(updated)
            persistAndReloadWidgets()
            MeekerHaptics.actionApproved()
            MeekerNotificationManager.shared.notifyResearchReady(
                item: updated,
                enabled: preferences.enableCompletionNotifications
            )
            showToast("Updated \(depth.displayName.lowercased()) for \"\(item.title)\"")
        } catch is CancellationError {
            return
        } catch {
            guard accountSession.accepts(req, in: cloudSettings), !isDismissedOrUndoneLocally(id: item.id) else { return }
            MeekerHaptics.warning()
            showToast("Research refresh failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Publication White Paper Studio

    private struct ArtifactSummaryAccumulator {
        var summary = ResearchArtifactSummary()
        var foundSlides = false
        var foundSheet = false
        var foundInfographic = false
        var foundVideo = false
        var foundParallaxStory = false
        var foundDocUrl = false
        var foundDocVariantCount = false
        var foundAudio = false
        var primaryReportId: String?
        var briefInfographicReportId: String?
        var briefVideoReportId: String?
    }

    private enum ArtifactReportRole {
        case primary
        case briefVideo
        case briefInfographic
        case briefSheet
        case briefSlides
    }

    @inline(never)
    private func primaryMemoryReportLookup(for item: ActionItem) -> WhitePaperReport? {
        let candidateId = item.whitePaperId ?? "wp_\(item.id.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression))"
        if let mem = whitePaperReports[candidateId] { return mem }
        if let wpId = item.whitePaperId {
            return wpCache.memoryReport(reportId: wpId)
        }
        return nil
    }

    @inline(never)
    private func reportExistsInMemory(id: String) -> Bool {
        whitePaperReports.index(forKey: id) != nil || wpCache.memoryReport(reportId: id) != nil
    }

    @inline(never)
    private func reportIsCompleted(id: String) -> Bool {
        memoryReportLookup(id: id)?.status == .completed
    }

    @inline(never)
    private func reportHasInfographicActivity(id: String) -> Bool {
        guard let candidate = memoryReportLookup(id: id) else { return false }
        return candidate.hasCompletedInfographic || candidate.isGeneratingInfographic || candidate.infographicStatus == .failed
    }

    @inline(never)
    private func reportHasGoogleSheetActivity(id: String) -> Bool {
        guard let candidate = memoryReportLookup(id: id) else { return false }
        return candidate.hasCompletedGoogleSheet || candidate.isGeneratingGoogleSheet
    }

    @inline(never)
    private func reportHasGoogleSlidesActivity(id: String) -> Bool {
        guard let candidate = memoryReportLookup(id: id) else { return false }
        return candidate.hasCompletedGoogleSlides || candidate.isGeneratingGoogleSlides
    }

    @inline(never)
    private func foldArtifactSummary(
        reportId: String?,
        role: ArtifactReportRole,
        item: ActionItem,
        into acc: inout ArtifactSummaryAccumulator
    ) {
        let report: WhitePaperReport?
        switch role {
        case .primary:
            report = primaryMemoryReportLookup(for: item)
        case .briefVideo, .briefInfographic, .briefSheet, .briefSlides:
            report = reportId.flatMap { memoryReportLookup(id: $0) }
        }
        guard let report else { return }

        switch role {
        case .primary:
            acc.primaryReportId = report.id
            if !acc.foundSlides, report.isGeneratingGoogleSlides || report.hasCompletedGoogleSlides {
                acc.foundSlides = true
                acc.summary.googleSlidesUrl = report.googleSlidesUrl
                acc.summary.googleSlidesStatus = report.googleSlidesStatus
                acc.summary.googleSlidesProgress = report.googleSlidesProgress
                acc.summary.googleSlidesCount = report.googleSlidesCount
                let resolvedCount = report.resolvedSlidesVariants.count
                acc.summary.slidesVariantCount = resolvedCount > 0 ? resolvedCount : item.slidesVariantCount
            }
            if !acc.foundSheet, report.isGeneratingGoogleSheet || report.hasCompletedGoogleSheet {
                acc.foundSheet = true
                acc.summary.googleSheetUrl = report.googleSheetUrl
                acc.summary.googleSheetStatus = report.googleSheetStatus
                acc.summary.googleSheetProgress = report.googleSheetProgress
                acc.summary.googleSheetTabCount = report.googleSheetTabCount
            }
            if !acc.foundInfographic, report.isGeneratingInfographic || report.hasCompletedInfographic {
                acc.foundInfographic = true
                acc.summary.infographicStatus = report.infographicStatus
                acc.summary.infographicProgress = report.infographicProgress
                acc.summary.infographicOrientation = report.infographicOrientation
                acc.summary.infographicDriveUrl = report.infographicDriveUrl
                acc.summary.infographicReportId = report.id
                let resolvedCount = report.resolvedInfographicVariants.count
                acc.summary.infographicVariantCount = resolvedCount > 0 ? resolvedCount : item.infographicVariantCount
            }
            if !acc.foundDocUrl,
               let docUrl = report.googleDocUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
               !docUrl.isEmpty {
                acc.foundDocUrl = true
                acc.summary.googleDocUrl = docUrl
            }
            if !acc.foundDocVariantCount {
                let resolvedCount = report.resolvedGoogleDocVariants.count
                if resolvedCount > 0 {
                    acc.foundDocVariantCount = true
                    acc.summary.googleDocVariantCount = resolvedCount
                }
            }
            if !acc.foundVideo, report.isGeneratingVideo || report.hasCompletedVideo {
                acc.foundVideo = true
                acc.summary.videoStatus = report.videoStatus
                acc.summary.videoProgress = report.videoProgress
                acc.summary.videoMode = report.videoMode
                acc.summary.videoDurationSeconds = report.videoDurationSeconds
                acc.summary.videoDriveUrl = report.videoDriveUrl
                acc.summary.videoReportId = report.id
                let resolvedCount = report.resolvedVideoVariants.count
                acc.summary.videoVariantCount = resolvedCount > 0 ? resolvedCount : item.videoVariantCount
            }
            if !acc.foundParallaxStory, report.isParallaxStoryRunning || report.hasParallaxStory {
                acc.foundParallaxStory = true
                acc.summary.parallaxStoryStatus = report.parallaxStoryStatus
                    ?? (report.hasParallaxStory ? WhitePaperParallaxStoryStatus.completed.rawValue : nil)
                let variantCount = report.parallaxStoryVariants?.count ?? 0
                acc.summary.parallaxStoryCount = variantCount > 0
                    ? variantCount
                    : (item.parallaxStoryCount ?? (report.hasParallaxStory ? 1 : nil))
                acc.summary.parallaxStoryReportId = report.id
            }
            if !acc.foundAudio, report.isGeneratingFullAudio || report.hasCompletedFullAudio {
                acc.foundAudio = true
                acc.summary.fullAudioStatus = report.fullAudioStatus
                acc.summary.fullAudioProgress = report.fullAudioProgress
                acc.summary.fullAudioDurationSeconds = report.fullAudioDurationSeconds
                acc.summary.fullAudioFormat = report.fullAudioFormat
                acc.summary.fullAudioReportId = report.id
            }

        case .briefVideo:
            acc.briefVideoReportId = report.id
            if !acc.foundVideo, report.isGeneratingVideo || report.hasCompletedVideo {
                acc.foundVideo = true
                acc.summary.videoStatus = report.videoStatus
                acc.summary.videoProgress = report.videoProgress
                acc.summary.videoMode = report.videoMode
                acc.summary.videoDurationSeconds = report.videoDurationSeconds
                acc.summary.videoDriveUrl = report.videoDriveUrl
                acc.summary.videoReportId = report.id
                let resolvedCount = report.resolvedVideoVariants.count
                acc.summary.videoVariantCount = resolvedCount > 0 ? resolvedCount : item.videoVariantCount
            }
            if !acc.foundParallaxStory, report.isParallaxStoryRunning || report.hasParallaxStory {
                acc.foundParallaxStory = true
                acc.summary.parallaxStoryStatus = report.parallaxStoryStatus
                    ?? (report.hasParallaxStory ? WhitePaperParallaxStoryStatus.completed.rawValue : nil)
                let variantCount = report.parallaxStoryVariants?.count ?? 0
                acc.summary.parallaxStoryCount = variantCount > 0
                    ? variantCount
                    : (item.parallaxStoryCount ?? (report.hasParallaxStory ? 1 : nil))
                acc.summary.parallaxStoryReportId = report.id
            }

        case .briefInfographic:
            acc.briefInfographicReportId = report.id
            if !acc.foundInfographic, report.isGeneratingInfographic || report.hasCompletedInfographic {
                acc.foundInfographic = true
                acc.summary.infographicStatus = report.infographicStatus
                acc.summary.infographicProgress = report.infographicProgress
                acc.summary.infographicOrientation = report.infographicOrientation
                acc.summary.infographicDriveUrl = report.infographicDriveUrl
                acc.summary.infographicReportId = report.id
                let resolvedCount = report.resolvedInfographicVariants.count
                acc.summary.infographicVariantCount = resolvedCount > 0 ? resolvedCount : item.infographicVariantCount
            }
            if !acc.foundVideo, report.isGeneratingVideo || report.hasCompletedVideo {
                acc.foundVideo = true
                acc.summary.videoStatus = report.videoStatus
                acc.summary.videoProgress = report.videoProgress
                acc.summary.videoMode = report.videoMode
                acc.summary.videoDurationSeconds = report.videoDurationSeconds
                acc.summary.videoDriveUrl = report.videoDriveUrl
                acc.summary.videoReportId = report.id
                let resolvedCount = report.resolvedVideoVariants.count
                acc.summary.videoVariantCount = resolvedCount > 0 ? resolvedCount : item.videoVariantCount
            }
            if !acc.foundParallaxStory, report.isParallaxStoryRunning || report.hasParallaxStory {
                acc.foundParallaxStory = true
                acc.summary.parallaxStoryStatus = report.parallaxStoryStatus
                    ?? (report.hasParallaxStory ? WhitePaperParallaxStoryStatus.completed.rawValue : nil)
                let variantCount = report.parallaxStoryVariants?.count ?? 0
                acc.summary.parallaxStoryCount = variantCount > 0
                    ? variantCount
                    : (item.parallaxStoryCount ?? (report.hasParallaxStory ? 1 : nil))
                acc.summary.parallaxStoryReportId = report.id
            }

        case .briefSheet:
            if !acc.foundSheet, report.isGeneratingGoogleSheet || report.hasCompletedGoogleSheet {
                acc.foundSheet = true
                acc.summary.googleSheetUrl = report.googleSheetUrl
                acc.summary.googleSheetStatus = report.googleSheetStatus
                acc.summary.googleSheetProgress = report.googleSheetProgress
                acc.summary.googleSheetTabCount = report.googleSheetTabCount
            }

        case .briefSlides:
            if !acc.foundSlides, report.isGeneratingGoogleSlides || report.hasCompletedGoogleSlides {
                acc.foundSlides = true
                acc.summary.googleSlidesUrl = report.googleSlidesUrl
                acc.summary.googleSlidesStatus = report.googleSlidesStatus
                acc.summary.googleSlidesProgress = report.googleSlidesProgress
                acc.summary.googleSlidesCount = report.googleSlidesCount
                let resolvedCount = report.resolvedSlidesVariants.count
                acc.summary.slidesVariantCount = resolvedCount > 0 ? resolvedCount : item.slidesVariantCount
            }
            if !acc.foundInfographic, report.isGeneratingInfographic || report.hasCompletedInfographic {
                acc.foundInfographic = true
                acc.summary.infographicStatus = report.infographicStatus
                acc.summary.infographicProgress = report.infographicProgress
                acc.summary.infographicOrientation = report.infographicOrientation
                acc.summary.infographicDriveUrl = report.infographicDriveUrl
                acc.summary.infographicReportId = report.id
                let resolvedCount = report.resolvedInfographicVariants.count
                acc.summary.infographicVariantCount = resolvedCount > 0 ? resolvedCount : item.infographicVariantCount
            }
            if !acc.foundDocUrl,
               let docUrl = report.googleDocUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
               !docUrl.isEmpty {
                acc.foundDocUrl = true
                acc.summary.googleDocUrl = docUrl
            }
            if !acc.foundDocVariantCount {
                let resolvedCount = report.resolvedGoogleDocVariants.count
                if resolvedCount > 0 {
                    acc.foundDocVariantCount = true
                    acc.summary.googleDocVariantCount = resolvedCount
                }
            }
            if !acc.foundVideo, report.isGeneratingVideo || report.hasCompletedVideo {
                acc.foundVideo = true
                acc.summary.videoStatus = report.videoStatus
                acc.summary.videoProgress = report.videoProgress
                acc.summary.videoMode = report.videoMode
                acc.summary.videoDurationSeconds = report.videoDurationSeconds
                acc.summary.videoDriveUrl = report.videoDriveUrl
                acc.summary.videoReportId = report.id
                let resolvedCount = report.resolvedVideoVariants.count
                acc.summary.videoVariantCount = resolvedCount > 0 ? resolvedCount : item.videoVariantCount
            }
            if !acc.foundParallaxStory, report.isParallaxStoryRunning || report.hasParallaxStory {
                acc.foundParallaxStory = true
                acc.summary.parallaxStoryStatus = report.parallaxStoryStatus
                    ?? (report.hasParallaxStory ? WhitePaperParallaxStoryStatus.completed.rawValue : nil)
                let variantCount = report.parallaxStoryVariants?.count ?? 0
                acc.summary.parallaxStoryCount = variantCount > 0
                    ? variantCount
                    : (item.parallaxStoryCount ?? (report.hasParallaxStory ? 1 : nil))
                acc.summary.parallaxStoryReportId = report.id
            }
        }
    }

    /// Pure in-memory read-only lookup for SwiftUI cards: resolves Google Slides, Google Docs, and
    /// Full Audio states across `ActionItem` and hydrated/cached `WhitePaperReport` records without
    /// mutating state or ever touching disk inside `View.body`.
    /// Folds at most one `WhitePaperReport?` on the stack at a time to stay well below arm64 stack limits.
    @inline(never)
    func renderedArtifactSummary(for item: ActionItem) -> ResearchArtifactSummary {
        guard item.kind == .searchQuery, item.status != .dismissed, item.status != .undone else {
            return ResearchArtifactSummary()
        }
        var acc = ArtifactSummaryAccumulator()
        foldArtifactSummary(reportId: nil, role: .primary, item: item, into: &acc)
        foldArtifactSummary(reportId: Self.briefVideoReportId(for: item.id), role: .briefVideo, item: item, into: &acc)
        foldArtifactSummary(reportId: Self.briefInfographicReportId(for: item.id), role: .briefInfographic, item: item, into: &acc)
        foldArtifactSummary(reportId: Self.briefSheetReportId(for: item.id), role: .briefSheet, item: item, into: &acc)
        foldArtifactSummary(reportId: Self.briefSlidesReportId(for: item.id), role: .briefSlides, item: item, into: &acc)

        if !acc.foundSlides {
            acc.summary.googleSlidesUrl = item.googleSlidesUrl
            acc.summary.googleSlidesStatus = item.googleSlidesStatus
            acc.summary.googleSlidesProgress = item.googleSlidesProgress
            acc.summary.googleSlidesCount = item.googleSlidesCount
            acc.summary.slidesVariantCount = item.slidesVariantCount
        }
        if !acc.foundSheet {
            acc.summary.googleSheetUrl = item.googleSheetUrl
            acc.summary.googleSheetStatus = item.googleSheetStatus
            acc.summary.googleSheetProgress = item.googleSheetProgress
            acc.summary.googleSheetTabCount = item.googleSheetTabCount
        }
        if !acc.foundInfographic, item.isGeneratingInfographic || item.hasCompletedInfographic {
            acc.summary.infographicStatus = item.infographicStatus
            acc.summary.infographicProgress = item.infographicProgress
            acc.summary.infographicOrientation = item.infographicOrientation
            acc.summary.infographicDriveUrl = item.infographicDriveUrl
            acc.summary.infographicReportId = acc.primaryReportId ?? acc.briefInfographicReportId ?? item.whitePaperId
            acc.summary.infographicVariantCount = item.infographicVariantCount
        }
        if !acc.foundDocUrl,
           let itemDoc = item.googleDocUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !itemDoc.isEmpty {
            acc.summary.googleDocUrl = itemDoc
        }
        if !acc.foundDocVariantCount {
            acc.summary.googleDocVariantCount = item.googleDocVariantCount
        }
        if !acc.foundVideo, item.isGeneratingVideo || item.hasCompletedVideo {
            acc.summary.videoStatus = item.videoStatus
            acc.summary.videoProgress = item.videoProgress
            acc.summary.videoMode = item.videoMode
            acc.summary.videoDurationSeconds = item.videoDurationSeconds
            acc.summary.videoDriveUrl = item.videoDriveUrl
            acc.summary.videoReportId = acc.primaryReportId ?? acc.briefVideoReportId ?? item.whitePaperId
            acc.summary.videoVariantCount = item.videoVariantCount
        }
        if !acc.foundParallaxStory, item.isGeneratingParallaxStory || item.hasCompletedParallaxStory {
            acc.summary.parallaxStoryStatus = item.parallaxStoryStatus
            acc.summary.parallaxStoryCount = item.parallaxStoryCount
            acc.summary.parallaxStoryReportId = acc.primaryReportId ?? acc.briefVideoReportId ?? item.whitePaperId
        }
        if !acc.foundAudio, item.isGeneratingFullAudio || item.hasCompletedFullAudio {
            acc.summary.fullAudioStatus = item.fullAudioStatus
            acc.summary.fullAudioProgress = item.fullAudioProgress
            acc.summary.fullAudioDurationSeconds = item.fullAudioDurationSeconds
            acc.summary.fullAudioFormat = item.fullAudioFormat
            acc.summary.fullAudioReportId = acc.primaryReportId ?? item.whitePaperId
        }
        return acc.summary
    }

    /// Alias for `renderedArtifactSummary(for:)` for studio/sheet consumers.
    func researchArtifacts(for item: ActionItem) -> ResearchArtifactSummary {
        renderedArtifactSummary(for: item)
    }

    private func warmCachedReportsForResearchItems() {
        if !didScheduleLaunchMediaPrune {
            didScheduleLaunchMediaPrune = true
            let fullAudioDir = fullAudioRootDirectoryURL()
            Task(priority: .utility) {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                MeekerMediaCache.shared.pruneAllKnownCachesInBackground()
                MeekerMediaCache.shared.scheduleDiskPrune(
                    directory: fullAudioDir,
                    maxBytes: MeekerMediaCache.maxAudioDiskBytes
                )
                Task.detached(priority: .utility) {
                    ParallaxStoryCache.shared.pruneStoriesIfNeeded()
                }
            }
        }
        var idsToWarm: [String] = []
        for idx in actionItems.indices {
            warmCachedReports(for: actionItems[idx], into: &idsToWarm)
        }
        guard !idsToWarm.isEmpty else { return }
        warmCacheTask?.cancel()
        warmCacheTask = Task(priority: .utility) { [weak self] in
            guard let self else { return }
            let loaded = await self.wpCache.warmReportsInBackground(reportIds: idsToWarm)
            guard !Task.isCancelled, !loaded.isEmpty else { return }
            self.applyWarmedCachedReports(loaded, orderedIds: idsToWarm)
        }
    }

    @inline(never)
    private func warmCachedReports(for item: ActionItem, into idsToWarm: inout [String]) {
        guard item.kind == .searchQuery, item.status != .dismissed, item.status != .undone else { return }
        let briefId = Self.briefSlidesReportId(for: item.id)
        if whitePaperReports.index(forKey: briefId) == nil {
            idsToWarm.append(briefId)
        }
        let briefSheetId = Self.briefSheetReportId(for: item.id)
        if whitePaperReports.index(forKey: briefSheetId) == nil {
            idsToWarm.append(briefSheetId)
        }
        let briefInfoId = Self.briefInfographicReportId(for: item.id)
        if whitePaperReports.index(forKey: briefInfoId) == nil {
            idsToWarm.append(briefInfoId)
        }
        let briefVideoId = Self.briefVideoReportId(for: item.id)
        if whitePaperReports.index(forKey: briefVideoId) == nil {
            idsToWarm.append(briefVideoId)
        }
        if let wpId = item.whitePaperId, whitePaperReports.index(forKey: wpId) == nil {
            idsToWarm.append(wpId)
        }
    }

    @inline(never)
    private func applyWarmedCachedReports(_ loaded: [String: WhitePaperReport], orderedIds: [String]) {
        var infographicTargets: [(reportId: String, assetId: String?)] = []
        var videoThumbTargets: [(reportId: String, assetId: String?)] = []
        var seen = Set<String>()
        // Insert in reverse priority order so newest/top-of-list reports land at the MRU end
        // and stay deterministically retained when total disk reports exceed the memory cap.
        for id in orderedIds.reversed() where seen.insert(id).inserted {
            guard let report = loaded[id], whitePaperReports.index(forKey: id) == nil else { continue }
            whitePaperReports[id] = report
            if report.hasCompletedInfographic {
                infographicTargets.append((reportId: id, assetId: report.infographicAssetId))
            }
            if report.hasCompletedVideo {
                videoThumbTargets.append((reportId: id, assetId: report.videoThumbnailAssetId))
            }
        }
        if !infographicTargets.isEmpty {
            warmCachedInfographicImagesFromDisk(infographicTargets)
        }
        if !videoThumbTargets.isEmpty {
            warmCachedVideoThumbnailsFromDisk(videoThumbTargets)
        }
    }

    @inline(never)
    private func warmCachedInfographicImagesFromDisk(_ targets: [(reportId: String, assetId: String?)]) {
        let dir = infographicImageDirectoryURL()
        let boundedTargets = Array(targets.prefix(Self.maxInfographicMemoryEntries))
        Task.detached(priority: .utility) { [weak self] in
            var loadedImages: [(reportId: String, assetId: String?, data: Data)] = []
            for target in boundedTargets {
                if Task.isCancelled { return }
                let safeReport = Self.sanitizeInfographicFileToken(target.reportId, fallback: "infographic")
                let cleanAsset = target.assetId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let candidateNames: [String] = cleanAsset.isEmpty
                    ? ["infographic-\(safeReport).bin"]
                    : [
                        "infographic-\(safeReport)-\(Self.sanitizeInfographicFileToken(cleanAsset, fallback: "variant")).bin",
                        "infographic-\(safeReport).bin",
                    ]
                for fileName in candidateNames {
                    let url = dir.appendingPathComponent(fileName)
                    if let data = try? Data(contentsOf: url), data.count > 256 {
                        loadedImages.append((target.reportId, cleanAsset.isEmpty ? nil : cleanAsset, data))
                        break
                    }
                }
            }
            guard !Task.isCancelled, !loadedImages.isEmpty else { return }
            await MainActor.run { [weak self] in
                self?.applyWarmedInfographicImages(loadedImages)
            }
        }
    }

    @inline(never)
    private func applyWarmedInfographicImages(_ images: [(reportId: String, assetId: String?, data: Data)]) {
        for entry in images {
            if cachedInfographicImageData(reportId: entry.reportId, assetId: entry.assetId) == nil {
                storeCachedInfographicImageData(entry.data, reportId: entry.reportId, assetId: entry.assetId)
            }
        }
    }

    @inline(never)
    private func warmCachedVideoThumbnailsFromDisk(_ targets: [(reportId: String, assetId: String?)]) {
        let dir = videoThumbnailDirectoryURL()
        let boundedTargets = Array(targets.prefix(Self.maxVideoThumbnailMemoryEntries))
        Task.detached(priority: .utility) { [weak self] in
            var loadedThumbs: [(reportId: String, assetId: String?, data: Data)] = []
            for target in boundedTargets {
                if Task.isCancelled { return }
                let safeReport = Self.sanitizeVideoFileToken(target.reportId, fallback: "video")
                let cleanAsset = target.assetId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let candidateNames: [String] = cleanAsset.isEmpty
                    ? ["thumb-\(safeReport).jpg"]
                    : [
                        "thumb-\(safeReport)-\(Self.sanitizeVideoFileToken(cleanAsset, fallback: "main")).jpg",
                        "thumb-\(safeReport).jpg",
                    ]
                for fileName in candidateNames {
                    let url = dir.appendingPathComponent(fileName)
                    if let data = try? Data(contentsOf: url), data.count > 256 {
                        loadedThumbs.append((target.reportId, cleanAsset.isEmpty ? nil : cleanAsset, data))
                        break
                    }
                }
            }
            guard !Task.isCancelled, !loadedThumbs.isEmpty else { return }
            await MainActor.run { [weak self] in
                self?.applyWarmedVideoThumbnails(loadedThumbs)
            }
        }
    }

    @inline(never)
    private func applyWarmedVideoThumbnails(_ thumbs: [(reportId: String, assetId: String?, data: Data)]) {
        for entry in thumbs {
            if cachedVideoThumbnailData(reportId: entry.reportId, assetId: entry.assetId) == nil {
                storeCachedVideoThumbnailData(entry.data, reportId: entry.reportId, assetId: entry.assetId)
            }
        }
    }

    private func hydrateReportsFromCloud(_ reports: [WhitePaperReport]) {
        guard !reports.isEmpty else { return }
        let ordered = reports.sorted { lhs, rhs in
            let lhsBrief = lhs.id.hasPrefix("slides_") || lhs.id.hasPrefix("sheet_") || lhs.id.hasPrefix("wp_info_") || lhs.id.hasPrefix("info_") || lhs.id.hasPrefix("wp_vid_")
            let rhsBrief = rhs.id.hasPrefix("slides_") || rhs.id.hasPrefix("sheet_") || rhs.id.hasPrefix("wp_info_") || rhs.id.hasPrefix("info_") || rhs.id.hasPrefix("wp_vid_")
            if lhsBrief != rhsBrief { return lhsBrief }
            return lhs.updatedAt < rhs.updatedAt
        }

        for report in ordered {
            let isBriefSlides = report.id.hasPrefix("slides_")
            let isBriefSheet = report.id.hasPrefix("sheet_")
            let isBriefInfographic = report.id.hasPrefix("wp_info_") || report.id.hasPrefix("info_")
            let isBriefVideo = report.id.hasPrefix("wp_vid_")
            let isStandaloneBrief = isBriefSlides || isBriefSheet || isBriefInfographic || isBriefVideo
            let matchedIdx = actionItems.firstIndex { item in
                guard item.kind == .searchQuery, item.status != .dismissed, item.status != .undone else { return false }
                if !report.actionItemId.isEmpty && item.id == report.actionItemId { return true }
                if let wpId = item.whitePaperId, wpId == report.id { return true }
                if isBriefSlides && Self.briefSlidesReportId(for: item.id) == report.id { return true }
                if isBriefSheet && Self.briefSheetReportId(for: item.id) == report.id { return true }
                if isBriefInfographic && Self.briefInfographicReportId(for: item.id) == report.id { return true }
                if isBriefVideo && Self.briefVideoReportId(for: item.id) == report.id { return true }
                return false
            }

            if let idx = matchedIdx {
                whitePaperReports[report.id] = report
                wpCache.saveReport(report)
                let itemId = actionItems[idx].id
                actionItems[idx].applyArtifactMetadata(from: report, isStandaloneBrief: isStandaloneBrief)

                if !isStandaloneBrief && report.status.isInProgress && !isPolling(.whitePaper, id: report.id) {
                    startPollingWhitePaper(reportId: report.id, itemId: itemId)
                }
                if report.isGeneratingGoogleSlides && !isPolling(.googleSlides, id: report.id) {
                    startPollingGoogleSlides(reportId: report.id, itemId: itemId, isStandaloneBrief: isStandaloneBrief)
                }
                if report.isGeneratingGoogleSheet && !isPolling(.googleSheet, id: report.id) {
                    startPollingGoogleSheet(reportId: report.id, itemId: itemId, isStandaloneBrief: isStandaloneBrief)
                }
                if report.isGeneratingInfographic && !isPolling(.infographic, id: report.id) {
                    startPollingInfographic(reportId: report.id, itemId: itemId, isStandaloneBrief: isStandaloneBrief)
                }
                if report.isGeneratingVideo && !isPolling(.video, id: report.id) {
                    startPollingVideo(reportId: report.id, itemId: itemId, isStandaloneBrief: isStandaloneBrief)
                }
                if report.isParallaxStoryRunning && !isPolling(.parallaxStory, id: report.id) {
                    startPollingParallaxStory(reportId: report.id, itemId: itemId, isStandaloneBrief: isStandaloneBrief)
                }
                if report.isTutorialRunning && !isPolling(.tutorial, id: report.id) {
                    startPollingTutorial(reportId: report.id, itemId: itemId, isStandaloneBrief: isStandaloneBrief)
                }
                if report.isStudyDeckRunning && !isPolling(.studyDeck, id: report.id) {
                    startPollingStudyDeck(reportId: report.id, itemId: itemId, isStandaloneBrief: isStandaloneBrief)
                }
                if report.isInteractiveExplainerRunning && !isPolling(.explainer, id: report.id) {
                    startPollingExplainer(reportId: report.id, itemId: itemId, isStandaloneBrief: isStandaloneBrief)
                }
                if report.isKnowledgeMapRunning && !isPolling(.knowledgeMap, id: report.id) {
                    startPollingKnowledgeMap(reportId: report.id, itemId: itemId, isStandaloneBrief: isStandaloneBrief)
                }
                if report.isPracticeExamRunning && !isPolling(.practiceExam, id: report.id) {
                    startPollingPracticeExam(reportId: report.id, itemId: itemId, isStandaloneBrief: isStandaloneBrief)
                }
                if report.isDecisionMatrixRunning && !isPolling(.decisionMatrix, id: report.id) {
                    startPollingDecisionMatrix(reportId: report.id, itemId: itemId, isStandaloneBrief: isStandaloneBrief)
                }
                if report.isWhitePaperVariantRunning && !isPolling(.whitePaperVariant, id: report.id) {
                    startPollingWhitePaperVariant(reportId: report.id, itemId: itemId, isStandaloneBrief: isStandaloneBrief)
                }
                if report.isEnrichingResearch && !isPolling(.enrichResearch, id: report.id) {
                    startPollingEnrichResearch(reportId: report.id, itemId: itemId, isStandaloneBrief: isStandaloneBrief)
                }
                if !isStandaloneBrief && report.isGeneratingFullAudio && !isPolling(.fullAudio, id: report.id) {
                    startPollingFullAudio(reportId: report.id, itemId: itemId)
                }
            }
        }
    }

    /// Plays or pauses the rendered audiobook or podcast directly from a research card pill,
    /// sharing the exact same playback identifier (`full-audio-<reportId>`) as `ResearchReportSheet`.
    func togglePlayFullAudio(for item: ActionItem) {
        let summary = renderedArtifactSummary(for: item)
        guard summary.hasCompletedAudio else { return }
        let safeItemId = item.id.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        let reportId = summary.fullAudioReportId ?? item.whitePaperId ?? "wp_\(safeItemId)"
        let audioId = "full-audio-\(reportId)"

        AudioBriefPlayer.shared.togglePlayFile(id: audioId) { [weak self] in
            guard let self else { throw MeekerAPIError.offline }
            do {
                if let existing = await MainActor.run(body: { self.whitePaperReports[reportId] ?? self.wpCache.loadReport(reportId: reportId) }),
                   existing.hasCompletedFullAudio {
                    return try await self.downloadFullWhitePaperAudioFile(report: existing)
                }
                await self.loadWhitePaperReport(for: item)
                guard let hydrated = await MainActor.run(body: { self.whitePaperReports[reportId] ?? self.whitePaperReport(for: item) }),
                      hydrated.hasCompletedFullAudio else {
                    throw MeekerAPIError.httpError(404, "Full white paper audio is not available yet.")
                }
                return try await self.downloadFullWhitePaperAudioFile(report: hydrated)
            } catch {
                await MainActor.run {
                    MeekerHaptics.warning()
                    self.showToast("Could not play full audio: \(error.localizedDescription)")
                }
                throw error
            }
        }
    }

    /// Pure read-only lookup for SwiftUI views (never mutates `@Observable` state or hits disk in `View.body`).
    @inline(never)
    func whitePaperReport(for item: ActionItem) -> WhitePaperReport? {
        guard let reportId = item.whitePaperId else { return nil }
        return memoryReportLookup(id: reportId)
    }

    /// Pure memory-only asset lookup safe for SwiftUI `View.body` — never performs filesystem I/O on `@MainActor`.
    func whitePaperAssetPayload(reportId: String, asset: WhitePaperAsset) -> WhitePaperAssetPayload? {
        let key = "\(reportId)::\(asset.id)"
        if let mem = whitePaperAssetPayloads[key] { return mem }
        return wpCache.memoryPayload(reportId: reportId, fileName: asset.fileName)
    }

    func cachedAssetMap(for report: WhitePaperReport) -> [String: WhitePaperAssetPayload] {
        var map = wpCache.cachedPayloads(for: report)
        for asset in report.assets {
            if let mem = whitePaperAssetPayloads["\(report.id)::\(asset.id)"] {
                map[asset.fileName] = mem
                map[asset.id] = mem
            }
        }
        return map
    }

    /// Asynchronously gathers all locally cached visual assets for `report` off `@MainActor` (for PDF export).
    func cachedAssetMapAsync(for report: WhitePaperReport) async -> [String: WhitePaperAssetPayload] {
        var map = await wpCache.cachedPayloadsAsync(for: report)
        for asset in report.assets {
            if let mem = whitePaperAssetPayloads["\(report.id)::\(asset.id)"] {
                map[asset.fileName] = mem
                map[asset.id] = mem
            }
        }
        return map
    }

    func upgradeToWhitePaper(
        _ item: ActionItem,
        style: ReportStyle? = nil,
        editorialVoice: EditorialVoice? = nil,
        instructions: String? = nil
    ) async {
        do { try requireSourceScope(item) }
        catch { showToast(error.localizedDescription); return }
        guard item.kind == .searchQuery, !isDismissedOrUndoneLocally(id: item.id) else { return }
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        let chosenStyle = style ?? preferences.reportStyle
        let chosenVoice = editorialVoice ?? preferences.editorialVoice
        let resolvedInstructions: String? = {
            for candidate in [instructions, item.deliverableInstructions, item.notes] {
                guard let trimmed = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { continue }
                if trimmed.lowercased().hasPrefix("full illustrated white paper") { continue }
                return trimmed
            }
            return nil
        }()
        let safeId = item.id.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        let optimisticReportId = item.whitePaperId ?? String("wp_\(safeId)".prefix(64))
        let rollbackRequest = accountSession.request(for: cloudSettings)
        let previousItem = actionItems.first(where: { $0.id == item.id })
        let previousReport = whitePaperReports[optimisticReportId]

        // Immediate optimistic in-progress state so BOTH ResearchReportSheet and ActionItemCard update in <16ms
        var optimisticItem = previousItem ?? item
        optimisticItem.requestedArtifact = .whitepaper
        optimisticItem.whitePaperId = optimisticReportId
        optimisticItem.whitePaperStatus = .queued
        optimisticItem.whitePaperStage = "Starting Google Deep Research..."
        optimisticItem.whitePaperProgress = 4
        optimisticItem.error = nil
        if optimisticItem.status == .failed { optimisticItem.status = .pending }
        replaceItem(optimisticItem)
        var optimisticReport = previousReport ?? WhitePaperReport(
            id: optimisticReportId,
            userId: cloudSettings.userId,
            actionItemId: item.id,
            query: item.title,
            title: item.title,
            abstract: item.condensedAnswer ?? "",
            markdown: item.detailedAnswer ?? "",
            sources: item.sources ?? [],
            style: chosenStyle,
            editorialVoice: chosenVoice,
            status: .queued,
            stageLabel: "Starting Google Deep Research...",
            progressPercent: 4
        )
        optimisticReport.editorialVoice = chosenVoice
        optimisticReport.status = .queued
        optimisticReport.stageLabel = "Starting Google Deep Research..."
        optimisticReport.progressPercent = 4
        optimisticReport.error = nil
        whitePaperReports[optimisticReportId] = optimisticReport

        await ensureFirebaseAuthSession()
        guard accountSession.accepts(rollbackRequest, in: cloudSettings),
              !isDismissedOrUndoneLocally(id: item.id),
              previousItem == nil || actionItems.contains(where: { $0.id == item.id }) else {
            rollbackOptimisticStudioMutation(
                request: rollbackRequest,
                targetItemID: item.id,
                reportID: optimisticReportId,
                previousReport: previousReport,
                previousItem: previousItem
            )
            return
        }

        do {
            let response = try await performAuthedCloudCall {
                try await self.api.startWhitePaper(
                    itemId: item.id,
                    style: chosenStyle,
                    query: item.title,
                    editorialVoice: chosenVoice,
                    instructions: resolvedInstructions
                )
            }
            guard !isDismissedOrUndoneLocally(id: item.id) else { return }
            cloudReachable = true

            let report = response.report
            if report.id != optimisticReportId {
                whitePaperReports.removeValue(forKey: optimisticReportId)
            }
            whitePaperReports[report.id] = report
            wpCache.saveReport(report)

            var updated = response.item ?? item
            updated.whitePaperId = report.id
            updated.whitePaperStatus = report.status
            updated.whitePaperStage = report.stageLabel
            updated.whitePaperProgress = report.progressPercent
            updated.googleDocUrl = nil
            updated.fullAudioStatus = nil
            updated.fullAudioProgress = nil
            updated.fullAudioDurationSeconds = nil
            let briefId = Self.briefSlidesReportId(for: item.id)
            let hasBriefSlides = (whitePaperReports[briefId] ?? wpCache.loadReport(reportId: briefId))?.hasCompletedGoogleSlides == true
            if !hasBriefSlides {
                updated.googleSlidesUrl = nil
                updated.googleSlidesStatus = nil
                updated.googleSlidesProgress = nil
                updated.googleSlidesCount = nil
            }
            updated.updatedAt = DateFormatting.isoString()
            replaceItem(updated)
            persistAndReloadWidgets()
            MeekerHaptics.actionApproved()
            showToast("Deep Research started — this can take several minutes; we'll notify you when ready.")
            startPollingWhitePaper(reportId: report.id, itemId: item.id)
        } catch {
            rollbackOptimisticStudioMutation(
                request: rollbackRequest,
                targetItemID: item.id,
                reportID: optimisticReportId,
                previousReport: previousReport,
                previousItem: previousItem,
                emitWarningHaptic: true,
                toastMessage: "Could not start white paper: \(error.localizedDescription)"
            )
        }
    }

    func loadWhitePaperReport(for item: ActionItem) async {
        let sessionGen = accountSession.generation
        guard !Task.isCancelled, !isDismissedOrUndoneLocally(id: item.id) else { return }
        let briefSlidesId = Self.briefSlidesReportId(for: item.id)
        let briefSheetId = Self.briefSheetReportId(for: item.id)
        let briefInfoId = Self.briefInfographicReportId(for: item.id)
        let briefVideoId = Self.briefVideoReportId(for: item.id)

        // Hydrate any locally cached standalone Slides / Sheet / Infographic / Video reports off `@MainActor` in one batch.
        let briefIdsToWarm = [briefSlidesId, briefSheetId, briefInfoId, briefVideoId].filter {
            whitePaperReports[$0] == nil && wpCache.memoryReport(reportId: $0) == nil
        }
        if !briefIdsToWarm.isEmpty {
            _ = await wpCache.warmReportsInBackground(reportIds: briefIdsToWarm)
            guard accountSession.generation == sessionGen, !Task.isCancelled, !isDismissedOrUndoneLocally(id: item.id) else { return }
        }
        if whitePaperReports[briefSlidesId] == nil, let cachedSlides = wpCache.memoryReport(reportId: briefSlidesId) {
            applyBriefSlidesReport(cachedSlides, itemId: item.id)
            if cachedSlides.isGeneratingGoogleSlides {
                startPollingGoogleSlides(reportId: briefSlidesId, itemId: item.id, isStandaloneBrief: true)
            }
        }
        if whitePaperReports[briefSheetId] == nil, let cachedSheet = wpCache.memoryReport(reportId: briefSheetId) {
            applyBriefSheetReport(cachedSheet, itemId: item.id)
            if cachedSheet.isGeneratingGoogleSheet {
                startPollingGoogleSheet(reportId: briefSheetId, itemId: item.id, isStandaloneBrief: true)
            }
        }
        if whitePaperReports[briefInfoId] == nil, let cachedInfo = wpCache.memoryReport(reportId: briefInfoId) {
            applyBriefInfographicReport(cachedInfo, itemId: item.id)
            if cachedInfo.isGeneratingInfographic {
                startPollingInfographic(reportId: briefInfoId, itemId: item.id, isStandaloneBrief: true)
            } else if cachedInfo.hasCompletedInfographic,
                      cachedInfographicImageData(reportId: briefInfoId, assetId: cachedInfo.infographicAssetId) == nil {
                let targetAssetId = cachedInfo.infographicAssetId
                Task { [weak self] in
                    _ = try? await self?.loadInfographicImageData(reportId: briefInfoId, assetId: targetAssetId)
                }
            }
        }
        if whitePaperReports[briefVideoId] == nil, let cachedVideo = wpCache.memoryReport(reportId: briefVideoId) {
            applyBriefVideoReport(cachedVideo, itemId: item.id)
            if cachedVideo.isGeneratingVideo {
                startPollingVideo(reportId: briefVideoId, itemId: item.id, isStandaloneBrief: true)
            } else if cachedVideo.hasCompletedVideo,
                      cachedVideoThumbnailData(reportId: briefVideoId, assetId: cachedVideo.videoThumbnailAssetId) == nil {
                let targetThumbId = cachedVideo.videoThumbnailAssetId
                Task { [weak self] in
                    _ = try? await self?.loadVideoThumbnailData(reportId: briefVideoId, assetId: targetThumbId)
                }
            }
            if cachedVideo.isParallaxStoryRunning {
                startPollingParallaxStory(reportId: briefVideoId, itemId: item.id, isStandaloneBrief: true)
            }
        }

        let shouldFetchBriefSlides = item.isGeneratingGoogleSlides || item.hasCompletedGoogleSlides || item.requestedArtifact == .slides
        let shouldFetchBriefSheet = item.isGeneratingGoogleSheet || item.hasCompletedGoogleSheet || item.requestedArtifact == .sheet
        let shouldFetchBriefInfographic = item.isGeneratingInfographic || item.hasCompletedInfographic || item.requestedArtifact == .infographic
        let shouldFetchBriefVideo = item.isGeneratingVideo || item.hasCompletedVideo || item.requestedArtifact == .video

        for candidateId in candidateReportIds(for: item) {
            touchWhitePaperReport(candidateId)
        }
        guard let reportId = item.whitePaperId else {
            if shouldFetchBriefSlides || shouldFetchBriefSheet || shouldFetchBriefInfographic || shouldFetchBriefVideo {
                await ensureFirebaseAuthSession()
                if shouldFetchBriefSlides {
                    if let remoteSlides = try? await performAuthedCloudCall({
                        try await self.api.fetchWhitePaperReport(reportId: briefSlidesId)
                    }), !isDismissedOrUndoneLocally(id: item.id) {
                        applyBriefSlidesReport(remoteSlides, itemId: item.id)
                        if remoteSlides.isGeneratingGoogleSlides {
                            startPollingGoogleSlides(reportId: briefSlidesId, itemId: item.id, isStandaloneBrief: true)
                        }
                    }
                }
                if shouldFetchBriefSheet {
                    if let remoteSheet = try? await performAuthedCloudCall({
                        try await self.api.fetchWhitePaperReport(reportId: briefSheetId)
                    }), !isDismissedOrUndoneLocally(id: item.id) {
                        applyBriefSheetReport(remoteSheet, itemId: item.id)
                        if remoteSheet.isGeneratingGoogleSheet {
                            startPollingGoogleSheet(reportId: briefSheetId, itemId: item.id, isStandaloneBrief: true)
                        }
                    }
                }
                if shouldFetchBriefInfographic {
                    if let remoteInfo = try? await performAuthedCloudCall({
                        try await self.api.fetchWhitePaperReport(reportId: briefInfoId)
                    }), !isDismissedOrUndoneLocally(id: item.id) {
                        applyBriefInfographicReport(remoteInfo, itemId: item.id)
                        if remoteInfo.isGeneratingInfographic {
                            startPollingInfographic(reportId: briefInfoId, itemId: item.id, isStandaloneBrief: true)
                        } else if remoteInfo.hasCompletedInfographic,
                                  cachedInfographicImageData(reportId: remoteInfo.id, assetId: remoteInfo.infographicAssetId) == nil {
                            let targetAssetId = remoteInfo.infographicAssetId
                            Task { [weak self] in
                                _ = try? await self?.loadInfographicImageData(reportId: remoteInfo.id, assetId: targetAssetId)
                            }
                        }
                    }
                }
                if shouldFetchBriefVideo {
                    if let remoteVideo = try? await performAuthedCloudCall({
                        try await self.api.fetchWhitePaperReport(reportId: briefVideoId)
                    }), !isDismissedOrUndoneLocally(id: item.id) {
                        applyBriefVideoReport(remoteVideo, itemId: item.id)
                        if remoteVideo.isGeneratingVideo {
                            startPollingVideo(reportId: briefVideoId, itemId: item.id, isStandaloneBrief: true)
                        } else if remoteVideo.hasCompletedVideo,
                                  cachedVideoThumbnailData(reportId: remoteVideo.id, assetId: remoteVideo.videoThumbnailAssetId) == nil {
                            let targetThumbId = remoteVideo.videoThumbnailAssetId
                            Task { [weak self] in
                                _ = try? await self?.loadVideoThumbnailData(reportId: remoteVideo.id, assetId: targetThumbId)
                            }
                        }
                    }
                }
            }
            return
        }
        if let cached = await wpCache.loadReportAsync(reportId: reportId) {
            guard accountSession.generation == sessionGen, !Task.isCancelled, !isDismissedOrUndoneLocally(id: item.id) else { return }
            if whitePaperReports[reportId] == nil {
                whitePaperReports[reportId] = cached
            }
            touchWhitePaperReport(reportId)
            let activeReport = whitePaperReports[reportId] ?? cached
            for asset in activeReport.assets {
                guard accountSession.generation == sessionGen, !Task.isCancelled, !isDismissedOrUndoneLocally(id: item.id) else { return }
                let key = "\(reportId)::\(asset.id)"
                if whitePaperAssetPayloads[key] != nil { continue }
                if let disk = await wpCache.loadAssetAsync(reportId: reportId, asset: asset) {
                    guard accountSession.generation == sessionGen, !Task.isCancelled, !isDismissedOrUndoneLocally(id: item.id) else { return }
                    setWhitePaperAssetPayload(disk, forKey: key)
                }
            }
        }

        await ensureFirebaseAuthSession()
        do {
            let remote = try await performAuthedCloudCall {
                try await self.api.fetchWhitePaperReport(reportId: reportId)
            }
            guard !isDismissedOrUndoneLocally(id: item.id) else { return }
            applyFetchedWhitePaper(remote, itemId: item.id)
            if remote.status.isInProgress {
                startPollingWhitePaper(reportId: remote.id, itemId: item.id)
            } else if remote.status == .completed {
                await preloadWhitePaperAssets(for: remote)
                prefetchResearchAudio(for: item, whitePaper: remote)
                if remote.isGeneratingFullAudio {
                    startPollingFullAudio(reportId: remote.id, itemId: item.id)
                }
                if remote.isGeneratingGoogleSlides {
                    startPollingGoogleSlides(reportId: remote.id, itemId: item.id, isStandaloneBrief: false)
                }
                if remote.isGeneratingGoogleSheet {
                    startPollingGoogleSheet(reportId: remote.id, itemId: item.id, isStandaloneBrief: false)
                }
                if remote.isGeneratingInfographic {
                    startPollingInfographic(reportId: remote.id, itemId: item.id, isStandaloneBrief: false)
                } else if remote.hasCompletedInfographic,
                          cachedInfographicImageData(reportId: remote.id, assetId: remote.infographicAssetId) == nil {
                    let targetAssetId = remote.infographicAssetId
                    Task { [weak self] in
                        _ = try? await self?.loadInfographicImageData(reportId: remote.id, assetId: targetAssetId)
                    }
                }
                if remote.isGeneratingVideo {
                    startPollingVideo(reportId: remote.id, itemId: item.id, isStandaloneBrief: false)
                } else if remote.hasCompletedVideo,
                          cachedVideoThumbnailData(reportId: remote.id, assetId: remote.videoThumbnailAssetId) == nil {
                    let targetThumbId = remote.videoThumbnailAssetId
                    Task { [weak self] in
                        _ = try? await self?.loadVideoThumbnailData(reportId: remote.id, assetId: targetThumbId)
                    }
                }
                if remote.isParallaxStoryRunning && !isPolling(.parallaxStory, id: remote.id) {
                    startPollingParallaxStory(reportId: remote.id, itemId: item.id, isStandaloneBrief: false)
                }
                if remote.isTutorialRunning && !isPolling(.tutorial, id: remote.id) {
                    startPollingTutorial(reportId: remote.id, itemId: item.id, isStandaloneBrief: false)
                }
                if remote.isStudyDeckRunning && !isPolling(.studyDeck, id: remote.id) {
                    startPollingStudyDeck(reportId: remote.id, itemId: item.id, isStandaloneBrief: false)
                }
                if remote.isInteractiveExplainerRunning && !isPolling(.explainer, id: remote.id) {
                    startPollingExplainer(reportId: remote.id, itemId: item.id, isStandaloneBrief: false)
                }
                if remote.isKnowledgeMapRunning && !isPolling(.knowledgeMap, id: remote.id) {
                    startPollingKnowledgeMap(reportId: remote.id, itemId: item.id, isStandaloneBrief: false)
                }
                if remote.isPracticeExamRunning && !isPolling(.practiceExam, id: remote.id) {
                    startPollingPracticeExam(reportId: remote.id, itemId: item.id, isStandaloneBrief: false)
                }
                if remote.isDecisionMatrixRunning && !isPolling(.decisionMatrix, id: remote.id) {
                    startPollingDecisionMatrix(reportId: remote.id, itemId: item.id, isStandaloneBrief: false)
                }
                if remote.isWhitePaperVariantRunning && !isPolling(.whitePaperVariant, id: remote.id) {
                    startPollingWhitePaperVariant(reportId: remote.id, itemId: item.id, isStandaloneBrief: false)
                }
                if remote.isEnrichingResearch && !isPolling(.enrichResearch, id: remote.id) {
                    startPollingEnrichResearch(reportId: remote.id, itemId: item.id, isStandaloneBrief: false)
                }
            }
            // If standalone Slides/Sheets/Infographics/Videos exist alongside a White Paper, fetch them too when active.
            if shouldFetchBriefSlides && !remote.isGeneratingGoogleSlides && !remote.hasCompletedGoogleSlides {
                if let remoteSlides = try? await performAuthedCloudCall({
                    try await self.api.fetchWhitePaperReport(reportId: briefSlidesId)
                }), !isDismissedOrUndoneLocally(id: item.id) {
                    applyBriefSlidesReport(remoteSlides, itemId: item.id)
                    if remoteSlides.isGeneratingGoogleSlides {
                        startPollingGoogleSlides(reportId: briefSlidesId, itemId: item.id, isStandaloneBrief: true)
                    }
                }
            }
            if shouldFetchBriefSheet && !remote.isGeneratingGoogleSheet && !remote.hasCompletedGoogleSheet {
                if let remoteSheet = try? await performAuthedCloudCall({
                    try await self.api.fetchWhitePaperReport(reportId: briefSheetId)
                }), !isDismissedOrUndoneLocally(id: item.id) {
                    applyBriefSheetReport(remoteSheet, itemId: item.id)
                    if remoteSheet.isGeneratingGoogleSheet {
                        startPollingGoogleSheet(reportId: briefSheetId, itemId: item.id, isStandaloneBrief: true)
                    }
                }
            }
            if shouldFetchBriefInfographic && !remote.isGeneratingInfographic && !remote.hasCompletedInfographic {
                if let remoteInfo = try? await performAuthedCloudCall({
                    try await self.api.fetchWhitePaperReport(reportId: briefInfoId)
                }), !isDismissedOrUndoneLocally(id: item.id) {
                    applyBriefInfographicReport(remoteInfo, itemId: item.id)
                    if remoteInfo.isGeneratingInfographic {
                        startPollingInfographic(reportId: briefInfoId, itemId: item.id, isStandaloneBrief: true)
                    } else if remoteInfo.hasCompletedInfographic,
                              cachedInfographicImageData(reportId: remoteInfo.id, assetId: remoteInfo.infographicAssetId) == nil {
                        let targetAssetId = remoteInfo.infographicAssetId
                        Task { [weak self] in
                            _ = try? await self?.loadInfographicImageData(reportId: remoteInfo.id, assetId: targetAssetId)
                        }
                    }
                }
            }
            if shouldFetchBriefVideo && !remote.isGeneratingVideo && !remote.hasCompletedVideo {
                if let remoteVideo = try? await performAuthedCloudCall({
                    try await self.api.fetchWhitePaperReport(reportId: briefVideoId)
                }), !isDismissedOrUndoneLocally(id: item.id) {
                    applyBriefVideoReport(remoteVideo, itemId: item.id)
                    if remoteVideo.isGeneratingVideo {
                        startPollingVideo(reportId: briefVideoId, itemId: item.id, isStandaloneBrief: true)
                    } else if remoteVideo.hasCompletedVideo,
                              cachedVideoThumbnailData(reportId: remoteVideo.id, assetId: remoteVideo.videoThumbnailAssetId) == nil {
                        let targetThumbId = remoteVideo.videoThumbnailAssetId
                        Task { [weak self] in
                            _ = try? await self?.loadVideoThumbnailData(reportId: remoteVideo.id, assetId: targetThumbId)
                        }
                    }
                }
            }
        } catch {
            // Keep locally cached copy if offline
        }
    }

    /// Guarantees a completed white paper report AND all its visual assets are hydrated before PDF export,
    /// eliminating silent fallbacks to the text-only Research Brief exporter.
    func ensureWhitePaperHydratedForExport(for item: ActionItem) async -> WhitePaperReport? {
        guard item.whitePaperId != nil || item.hasCompletedWhitePaper else { return nil }
        if let existing = whitePaperReport(for: item), existing.status == .completed {
            await preloadWhitePaperAssets(for: existing)
            prefetchResearchAudio(for: item, whitePaper: existing)
            return existing
        }
        await loadWhitePaperReport(for: item)
        if let hydrated = whitePaperReport(for: item), hydrated.status == .completed {
            await preloadWhitePaperAssets(for: hydrated)
            prefetchResearchAudio(for: item, whitePaper: hydrated)
            return hydrated
        }
        return nil
    }

    /// Pre-renders the executive audio summary in the background and caches the WAV on disk
    /// so tapping "Listen" plays immediately with zero network/synthesis lag.
    func prefetchResearchAudio(for item: ActionItem, whitePaper: WhitePaperReport? = nil) {
        let resolvedWP = whitePaper ?? whitePaperReport(for: item)
        let activeWP = (resolvedWP?.status == .completed) ? resolvedWP : nil
        let script = AudioBriefPlayer.researchScript(for: item, whitePaper: activeWP)
        let voice = preferences.voiceName
        AudioBriefPlayer.shared.prefetch(
            script: script,
            style: "research",
            voiceName: voice
        ) { [weak self] text, voiceName, style in
            guard let self else {
                let settings = SharedStore.shared.load().cloudSettings
                return try await MeekerAPIClient(settings: settings).synthesizeSpeech(text: text, voiceName: voiceName, style: style)
            }
            return try await self.synthesizeResearchSpeech(text: text, voiceName: voiceName, style: style)
        }
    }

    func synthesizeResearchSpeech(text: String, voiceName: String, style: String) async throws -> Data {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.synthesizeSpeech(text: text, voiceName: voiceName, style: style)
        }
    }

    private func setWhitePaperAssetPayload(_ payload: WhitePaperAssetPayload, forKey key: String) {
        whitePaperAssetPayloads[key] = payload
        ByteBoundedLRUPolicy.touch(key, in: &whitePaperAssetPayloadOrder)
        ByteBoundedLRUPolicy.enforceBudget(
            storage: &whitePaperAssetPayloads,
            order: &whitePaperAssetPayloadOrder,
            protectedKeys: [key],
            maxEntries: Self.maxWhitePaperAssetPayloadEntries,
            maxBytes: Self.maxWhitePaperAssetPayloadBytes,
            byteCount: { $0.data.count }
        )
    }

    private func removeWhitePaperAssetPayload(forKey key: String) {
        whitePaperAssetPayloads.removeValue(forKey: key)
        whitePaperAssetPayloadOrder.removeAll { $0 == key }
    }

    func preloadWhitePaperAssets(for report: WhitePaperReport) async {
        let sessionGen = accountSession.generation
        for asset in report.assets {
            guard !Task.isCancelled, accountSession.generation == sessionGen else { return }
            let key = "\(report.id)::\(asset.id)"
            if whitePaperAssetPayloads[key] != nil {
                ByteBoundedLRUPolicy.touch(key, in: &whitePaperAssetPayloadOrder)
                continue
            }
            if let disk = await wpCache.loadAssetAsync(reportId: report.id, asset: asset) {
                guard !Task.isCancelled, accountSession.generation == sessionGen else { return }
                setWhitePaperAssetPayload(disk, forKey: key)
                continue
            }
            guard !Task.isCancelled, accountSession.generation == sessionGen else { return }
            if whitePaperLoadingAssetKeys.contains(key) { continue }
            whitePaperLoadingAssetKeys.insert(key)
            defer { whitePaperLoadingAssetKeys.remove(key) }
            do {
                let fetched = try await performAuthedCloudCall {
                    try await self.api.fetchWhitePaperAssetData(reportId: report.id, assetId: asset.id)
                }
                guard !Task.isCancelled, accountSession.generation == sessionGen else { return }
                let payload = WhitePaperAssetPayload(mimeType: fetched.contentType, data: fetched.data)
                setWhitePaperAssetPayload(payload, forKey: key)
                wpCache.saveAsset(reportId: report.id, asset: asset, data: fetched.data, mimeType: fetched.contentType)
            } catch {
                if error is CancellationError || Task.isCancelled { return }
                // Individual asset load failure shouldn't block remaining visuals
            }
        }
    }

    func regenerateWhitePaperAsset(
        reportId: String,
        asset: WhitePaperAsset,
        direction: String?
    ) async {
        await ensureFirebaseAuthSession()
        do {
            let res = try await performAuthedCloudCall {
                try await self.api.regenerateWhitePaperAsset(
                    reportId: reportId,
                    assetId: asset.id,
                    direction: direction
                )
            }
            wpCache.invalidateAsset(reportId: reportId, asset: asset)
            removeWhitePaperAssetPayload(forKey: "\(reportId)::\(asset.id)")
            applyFetchedWhitePaper(res.report, itemId: res.report.actionItemId)
            await preloadWhitePaperAssets(for: res.report)
            MeekerHaptics.actionApproved()
            showToast("Regenerated \"\(res.asset.title)\"")
        } catch {
            MeekerHaptics.warning()
            showToast("Visual regeneration failed: \(error.localizedDescription)")
        }
    }

    func downloadWhitePaperBundleZip(report: WhitePaperReport, style: ReportStyle) async throws -> URL {
        await ensureFirebaseAuthSession()
        let zipData = try await performAuthedCloudCall {
            try await self.api.downloadWhitePaperBundleZip(reportId: report.id, style: style)
        }
        return try await ResearchPDFExporter.writeBundleZip(data: zipData, title: report.title)
    }

    /// Generates a purpose-built native Document (.docx, Markdown, HTML) with zero Google OAuth
    /// required, and automatically syncs to Google Docs when Google Drive is connected.
    func exportWhitePaperToGoogleDocs(
        report: WhitePaperReport,
        style: ReportStyle? = nil,
        visualTheme: String? = nil,
        templateKind: DocumentTemplateKind? = nil,
        instructions: String? = nil
    ) async throws -> WhitePaperGoogleDocExportResponse {
        await ensureFirebaseAuthSession()
        let chosenStyle = style ?? preferences.reportStyle
        let trimmedTheme = visualTheme?.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosenTheme: String? = (trimmedTheme?.isEmpty == false)
            ? trimmedTheme
            : preferences.defaultDocThemeId
        let response = try await performAuthedCloudCall {
            try await self.api.exportWhitePaperToGoogleDocs(
                reportId: report.id,
                style: chosenStyle,
                visualTheme: chosenTheme,
                templateKind: templateKind,
                instructions: instructions
            )
        }
        applyFetchedWhitePaper(response.report, itemId: report.actionItemId)
        MeekerHaptics.actionApproved()
        if !response.googleDocUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            showToast("Document ready & saved to Google Docs!")
        } else {
            let label = templateKind?.shortName ?? "Document"
            showToast("\(label) ready (.docx & PDF export available)!")
        }
        return response
    }

    func fetchDocumentContent(
        reportId: String,
        variantId: String? = nil
    ) async throws -> DocumentContentResponse {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.fetchDocumentContent(reportId: reportId, variantId: variantId)
        }
    }

    func exportDocumentFile(
        reportId: String,
        title: String,
        format: String = "docx",
        variantId: String? = nil
    ) async throws -> URL {
        await ensureFirebaseAuthSession()
        let data = try await performAuthedCloudCall {
            try await self.api.downloadDocumentExport(
                reportId: reportId,
                format: format,
                variantId: variantId
            )
        }
        let cleanTitle = title
            .replacingOccurrences(of: #"[^A-Za-z0-9_-]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let baseName = cleanTitle.isEmpty ? "Meeker-Document" : String(cleanTitle.prefix(64))
        let ext = format.lowercased() == "md" ? "md" : format.lowercased() == "html" ? "html" : "docx"
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(baseName)-\(UUID().uuidString.prefix(6)).\(ext)")
        try data.write(to: outURL, options: .atomic)
        return outURL
    }

    func syncDocumentToGoogleDocs(
        reportId: String,
        variantId: String? = nil
    ) async throws -> DocumentSyncResponse {
        await ensureFirebaseAuthSession(forceRefresh: cloudSettings.needsGoogleTokenRefresh())
        if (cloudSettings.googleAccessToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await signInWithGoogle()
            await ensureFirebaseAuthSession()
        }
        guard let gToken = cloudSettings.googleAccessToken, !gToken.isEmpty else {
            throw MeekerAPIError.httpError(401, "Connect your Google account in Settings to save to Google Docs.")
        }
        let response = try await performAuthedCloudCall {
            try await self.api.syncDocumentToGoogleDocs(reportId: reportId, variantId: variantId)
        }
        applyFetchedWhitePaper(response.report, itemId: response.report.actionItemId)
        MeekerHaptics.actionApproved()
        showToast("Saved to Google Docs!")
        return response
    }

    /// Convenience non-throwing overload for exporting a research item's White Paper to Google Docs.
    func exportWhitePaperToGoogleDocs(
        for item: ActionItem,
        reportId: String? = nil,
        style: ReportStyle? = nil,
        visualTheme: String? = nil
    ) async {
        let trimmedId = reportId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedReport: WhitePaperReport? = {
            if let id = trimmedId, !id.isEmpty {
                return whitePaperReports[id] ?? wpCache.loadReport(reportId: id)
            }
            return whitePaperReport(for: item)
        }()
        guard let targetReport = resolvedReport else {
            MeekerHaptics.warning()
            showToast("White paper is not ready to export yet.")
            return
        }
        do {
            _ = try await exportWhitePaperToGoogleDocs(
                report: targetReport,
                style: style,
                visualTheme: visualTheme
            )
        } catch {
            MeekerHaptics.warning()
            showToast("Google Docs export: \(error.localizedDescription)")
        }
    }

    static func briefSlidesReportId(for itemId: String) -> String {
        let safe = itemId.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        return String("slides_\(safe)".prefix(64))
    }

    static func briefSheetReportId(for itemId: String) -> String {
        let safe = itemId.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        return String("sheet_\(safe)".prefix(64))
    }

    static func briefInfographicReportId(for itemId: String) -> String {
        let cleaned = itemId.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        let safe = cleaned.isEmpty ? "item" : cleaned
        return String("wp_info_\(safe)".prefix(64))
    }

    /// Pure read-only lookup for SwiftUI views (never mutates `@Observable` state or hits disk in `View.body`).
    /// Keeps at most one `WhitePaperReport?` on the stack at a time to stay well below arm64 stack limits.
    @inline(never)
    func infographicReport(for item: ActionItem) -> WhitePaperReport? {
        let briefInfoId = Self.briefInfographicReportId(for: item.id)
        let briefSlidesId = Self.briefSlidesReportId(for: item.id)

        if let wpId = item.whitePaperId, reportExistsInMemory(id: wpId) {
            if reportHasInfographicActivity(id: wpId) {
                return memoryReportLookup(id: wpId)
            }
            if reportHasInfographicActivity(id: briefInfoId) {
                return memoryReportLookup(id: briefInfoId)
            }
            if reportHasInfographicActivity(id: briefSlidesId) {
                return memoryReportLookup(id: briefSlidesId)
            }
            if reportIsCompleted(id: wpId) {
                return memoryReportLookup(id: wpId)
            }
        }
        if reportExistsInMemory(id: briefInfoId) {
            return memoryReportLookup(id: briefInfoId)
        }
        if reportHasInfographicActivity(id: briefSlidesId) {
            return memoryReportLookup(id: briefSlidesId)
        }
        return nil
    }

    /// Generates a publication-grade Portrait (3:4) or Landscape (16:9) visual infographic from a
    /// White Paper, Research Brief, or pending deliverable item. Google Sign-In is optional (Drive upload is best-effort).
    func startInfographic(
        for item: ActionItem,
        report: WhitePaperReport? = nil,
        orientation: InfographicOrientation? = nil,
        format: InfographicFormat? = nil,
        renderMode: InfographicRenderMode? = nil,
        style: ReportStyle? = nil,
        visualTheme: String? = nil,
        createNewVariant: Bool? = nil,
        instructions: String? = nil,
        force: Bool = false
    ) async throws {
        try requireSourceScope(item, origin: report?.effectiveOriginKind)
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()

        let resolvedReport = report ?? (whitePaperReport(for: item)?.status == .completed ? whitePaperReport(for: item) : nil)
        let chosenOrientation = orientation ?? item.requestedInfographicOrientation ?? preferences.defaultInfographicOrientation
        let chosenStyle = style ?? resolvedReport?.style ?? preferences.reportStyle
        let trimmedTheme = visualTheme?.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosenTheme: String? = (trimmedTheme?.isEmpty == false)
            ? trimmedTheme
            : preferences.defaultInfographicThemeId
        let trimmedInstructions = (instructions ?? item.deliverableInstructions)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveInstructions = (trimmedInstructions?.isEmpty == false) ? trimmedInstructions : nil

        let isStandaloneBrief = (resolvedReport == nil || resolvedReport?.status != .completed)
        let targetReportId = isStandaloneBrief ? Self.briefInfographicReportId(for: item.id) : resolvedReport!.id

        let existingSeedMarkdown = (resolvedReport?.status == .completed ? resolvedReport?.markdown : nil)
            ?? whitePaperReports[targetReportId]?.markdown
            ?? item.detailedAnswer
            ?? ""
        let hasSubstantiveResearch = existingSeedMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).count >= 180

        let fallbackSeed: WhitePaperReport? = {
            if let existing = resolvedReport, existing.status == .completed,
               !existing.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return existing
            }
            guard let bodyMd = [
                whitePaperReports[targetReportId]?.markdown.trimmingCharacters(in: .whitespacesAndNewlines),
                item.detailedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines),
                item.condensedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines),
            ]
            .compactMap({ $0 })
            .first(where: { $0.count >= 40 }) else {
                return nil
            }
            let wc = max(1, bodyMd.split(whereSeparator: \.isWhitespace).count)
            return WhitePaperReport(
                id: targetReportId,
                userId: cloudSettings.userId,
                actionItemId: item.id,
                query: item.title,
                title: item.title,
                abstract: item.condensedAnswer ?? String(bodyMd.prefix(280)),
                markdown: bodyMd,
                sources: item.sources ?? [],
                style: chosenStyle,
                status: .completed,
                stageLabel: "Complete",
                progressPercent: 100,
                wordCount: wc,
                estimatedReadMinutes: max(1, Int((Double(wc) / 220.0).rounded(.up)))
            )
        }()

        // Immediate optimistic in-progress state on BOTH whitePaperReports and actionItems
        let rollbackRequest = accountSession.request(for: cloudSettings)
        let previousReport = whitePaperReports[targetReportId]
        let previousItem = actionItems.first(where: { $0.id == item.id })
        var optimisticReport = previousReport ?? fallbackSeed ?? WhitePaperReport(
            id: targetReportId,
            userId: cloudSettings.userId,
            actionItemId: item.id,
            query: item.title,
            title: item.title,
            abstract: item.condensedAnswer ?? "",
            markdown: item.detailedAnswer ?? "",
            sources: item.sources ?? [],
            style: chosenStyle,
            status: .completed,
            stageLabel: "Complete",
            progressPercent: 100
        )
        optimisticReport.infographicStatus = .queued
        optimisticReport.infographicProgress = 6
        optimisticReport.infographicOrientation = chosenOrientation
        optimisticReport.infographicStyle = chosenStyle
        if let chosenTheme, !chosenTheme.isEmpty {
            optimisticReport.infographicThemeId = chosenTheme
        }
        let themeShortName = chosenTheme.flatMap { VisualThemePreset.find($0)?.shortName }
        optimisticReport.infographicStage = themeShortName.map {
            "Planning \(chosenOrientation.displayName) \($0) infographic..."
        } ?? "Planning \(chosenOrientation.displayName) infographic..."
        optimisticReport.infographicError = nil
        whitePaperReports[targetReportId] = optimisticReport
        if var optItem = previousItem {
            optItem.infographicStatus = .queued
            optItem.infographicProgress = 6
            optItem.infographicOrientation = chosenOrientation
            optItem.error = nil
            if optItem.status == .failed { optItem.status = .pending }
            replaceItem(optItem)
        }

        if createNewVariant != true {
            let sameOrientation = previousReport?.infographicOrientation == chosenOrientation
            let prevTheme = previousReport?.infographicThemeId
            let sameTheme = prevTheme == chosenTheme || (prevTheme == nil && chosenTheme == nil)
            if force && sameOrientation && sameTheme {
                invalidateCachedInfographicImage(reportId: targetReportId, assetId: previousReport?.infographicAssetId)
            } else if force || !sameOrientation || !sameTheme {
                // Only clear legacy reportId alias; NEVER wipe other variant entries in infographicImageCache.
                removeInfographicCacheEntry(forKey: targetReportId)
            }
        }

        do {
            let updated: WhitePaperReport
            if hasSubstantiveResearch || !isStandaloneBrief {
                updated = try await performAuthedCloudCall {
                    try await self.api.startWhitePaperInfographic(
                        reportId: targetReportId,
                        orientation: chosenOrientation,
                        format: format,
                        renderMode: renderMode,
                        style: chosenStyle,
                        instructions: effectiveInstructions,
                        force: force,
                        fallbackReport: fallbackSeed,
                        visualTheme: chosenTheme,
                        createNewVariant: createNewVariant
                    )
                }
            } else {
                // If this item has a queued offline `.create` mutation (not yet persisted to Firestore),
                // flush it best-effort first so `POST /api/research/infographic` finds & reuses `item.id` in place.
                if let pendingCreate = pendingMutations.first(where: { $0.itemId == item.id && $0.kind == .create }) {
                    if (try? await performAuthedCloudCall({ try await self.api.createAction(item) })) != nil {
                        pendingMutations.removeAll { $0.id == pendingCreate.id }
                    }
                }
                updated = try await performAuthedCloudCall {
                    try await self.api.startStandaloneInfographic(
                        query: item.title,
                        orientation: chosenOrientation,
                        format: format,
                        renderMode: renderMode,
                        style: chosenStyle,
                        actionItemId: item.id,
                        instructions: effectiveInstructions,
                        visualTheme: chosenTheme
                    )
                }
            }

            if isStandaloneBrief {
                applyBriefInfographicReport(updated, itemId: item.id)
            } else {
                applyFetchedWhitePaper(updated, itemId: item.id)
            }

            if updated.isGeneratingInfographic {
                MeekerHaptics.lightTap()
                showToast(
                    createNewVariant == true
                        ? "Designing new \(chosenOrientation.shortName) infographic variant..."
                        : "Designing \(chosenOrientation.displayName) infographic..."
                )
                startPollingInfographic(reportId: updated.id, itemId: item.id, isStandaloneBrief: isStandaloneBrief)
            } else if updated.hasCompletedInfographic {
                _ = try? await loadInfographicImageData(
                    reportId: updated.id,
                    assetId: updated.infographicAssetId,
                    forceRefresh: true
                )
                MeekerHaptics.actionApproved()
                MeekerNotificationManager.shared.notifyInfographicReady(
                    report: updated,
                    enabled: preferences.enableCompletionNotifications
                )
                showToast("\(chosenOrientation.shortName) infographic ready!")
            }
        } catch {
            rollbackOptimisticStudioMutation(
                request: rollbackRequest,
                targetItemID: item.id,
                reportID: targetReportId,
                previousReport: previousReport,
                previousItem: previousItem,
                emitWarningHaptic: true
            )
            throw error
        }
    }

    /// Launches a standalone grounded research + Infographic Studio job right from Today Quick Add or shortcuts.
    func startStandaloneInfographic(
        query: String,
        orientation: InfographicOrientation? = nil,
        style: ReportStyle? = nil,
        visualTheme: String? = nil,
        instructions: String? = nil
    ) async throws -> ActionItem {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MeekerAPIError.httpError(400, "Enter a topic or question for the infographic.")
        }
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()

        let chosenOrientation = orientation ?? preferences.defaultInfographicOrientation
        let chosenStyle = style ?? preferences.reportStyle
        let trimmedTheme = visualTheme?.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosenTheme: String? = (trimmedTheme?.isEmpty == false)
            ? trimmedTheme
            : preferences.defaultInfographicThemeId
        let trimmedInstructions = instructions?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveInstructions = (trimmedInstructions?.isEmpty == false) ? trimmedInstructions : nil

        let nowISO = DateFormatting.isoString()
        let itemId = "act_info_\(UUID().uuidString.prefix(10).lowercased())"
        let optimisticItem = ActionItem(
            id: itemId,
            userId: cloudSettings.userId,
            sessionId: activeSessionId,
            kind: .searchQuery,
            title: trimmed,
            notes: "\(chosenOrientation.displayName) Infographic",
            status: .pending,
            explicitCommand: true,
            infographicStatus: .queued,
            infographicProgress: 6,
            infographicOrientation: chosenOrientation,
            requestedArtifact: .infographic,
            requestedInfographicOrientation: chosenOrientation,
            deliverableInstructions: effectiveInstructions,
            createdAt: nowISO,
            updatedAt: nowISO
        )
        let targetReportId = Self.briefInfographicReportId(for: itemId)
        let optimisticReport = WhitePaperReport(
            id: targetReportId,
            userId: cloudSettings.userId,
            actionItemId: itemId,
            query: trimmed,
            title: trimmed,
            style: chosenStyle,
            status: .completed,
            stageLabel: "Complete",
            progressPercent: 100,
            infographicStatus: .queued,
            infographicProgress: 6,
            infographicStage: "Planning \(chosenOrientation.displayName) infographic...",
            infographicOrientation: chosenOrientation,
            infographicStyle: chosenStyle,
            infographicThemeId: chosenTheme
        )

        let rollbackRequest = accountSession.request(for: cloudSettings)
        replaceItem(optimisticItem)
        whitePaperReports[targetReportId] = optimisticReport
        persistAndReloadWidgets()

        do {
            // Persist the action item in Firestore first so backend infographic progress mirrors cleanly across devices.
            _ = try? await performAuthedCloudCall {
                try await self.api.createAction(optimisticItem)
            }
            let report = try await performAuthedCloudCall {
                try await self.api.startStandaloneInfographic(
                    query: trimmed,
                    orientation: chosenOrientation,
                    style: chosenStyle,
                    actionItemId: itemId,
                    instructions: effectiveInstructions,
                    visualTheme: chosenTheme
                )
            }
            if report.id != targetReportId {
                whitePaperReports.removeValue(forKey: targetReportId)
            }
            applyBriefInfographicReport(report, itemId: itemId)
            MeekerHaptics.actionApproved()
            if report.isGeneratingInfographic {
                showToast("Researching & designing \(chosenOrientation.displayName) infographic...")
                startPollingInfographic(reportId: report.id, itemId: itemId, isStandaloneBrief: true)
            } else if report.hasCompletedInfographic {
                _ = try? await loadInfographicImageData(
                    reportId: report.id,
                    assetId: report.infographicAssetId,
                    forceRefresh: true
                )
                MeekerNotificationManager.shared.notifyInfographicReady(
                    report: report,
                    enabled: preferences.enableCompletionNotifications
                )
                showToast("\(chosenOrientation.shortName) infographic ready!")
            }
            return actionItems.first(where: { $0.id == itemId }) ?? optimisticItem
        } catch {
            rollbackOptimisticStudioMutation(
                request: rollbackRequest,
                previousItemID: itemId,
                emitWarningHaptic: true
            ) {
                self.actionItems.removeAll { $0.id == itemId }
                self.lastActionsETag = nil
                self.whitePaperReports.removeValue(forKey: targetReportId)
                self.persistAndReloadWidgets()
            }
            throw error
        }
    }

    /// Surgically refines an existing Infographic from voice or text instructions (optionally switching orientation, style, or theme).
    func refineInfographic(
        for item: ActionItem,
        report: WhitePaperReport,
        instructions: String,
        orientation: InfographicOrientation? = nil,
        style: ReportStyle? = nil,
        visualTheme: String? = nil,
        sourceVariantId: String? = nil,
        createNewVariant: Bool? = nil
    ) async throws {
        try requireSourceScope(item, origin: report.effectiveOriginKind)
        let trimmed = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return }
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()

        let trimmedTheme = visualTheme?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTheme: String? = (trimmedTheme?.isEmpty == false) ? trimmedTheme : nil
        let isStandaloneBrief = report.id == Self.briefInfographicReportId(for: item.id)
            || report.id.hasPrefix("wp_info_")
            || report.id.hasPrefix("info_")
            || report.id.hasPrefix("slides_")
            || report.id.hasPrefix("sheet_")

        let rollbackRequest = accountSession.request(for: cloudSettings)
        let previousReport = whitePaperReports[report.id]
        let previousItem = actionItems.first(where: { $0.id == item.id })
        var optimistic = report
        optimistic.infographicStatus = .planning
        optimistic.infographicProgress = 10
        optimistic.infographicStage = createNewVariant == true
            ? "Creating new infographic variant..."
            : "Refining infographic..."
        if let orientation { optimistic.infographicOrientation = orientation }
        if let style { optimistic.infographicStyle = style }
        if let cleanTheme { optimistic.infographicThemeId = cleanTheme }
        optimistic.infographicError = nil
        whitePaperReports[report.id] = optimistic
        if var optItem = previousItem {
            optItem.infographicStatus = .planning
            optItem.infographicProgress = 10
            if let orientation { optItem.infographicOrientation = orientation }
            replaceItem(optItem)
        }

        do {
            let updated = try await performAuthedCloudCall {
                try await self.api.refineWhitePaperInfographic(
                    reportId: report.id,
                    instructions: trimmed,
                    orientation: orientation,
                    style: style,
                    visualTheme: cleanTheme,
                    sourceVariantId: sourceVariantId,
                    createNewVariant: createNewVariant
                )
            }
            if createNewVariant == false {
                let targetAssetId: String? = {
                    if let sourceVariantId,
                       let matched = report.resolvedInfographicVariants.first(where: {
                           $0.id == sourceVariantId || $0.assetId == sourceVariantId
                       }) {
                        return matched.assetId
                    }
                    return report.infographicAssetId
                }()
                invalidateCachedInfographicImage(reportId: report.id, assetId: targetAssetId)
                if updated.id != report.id {
                    invalidateCachedInfographicImage(reportId: updated.id, assetId: updated.infographicAssetId)
                }
            }
            if isStandaloneBrief {
                applyBriefInfographicReport(updated, itemId: item.id)
            } else {
                applyFetchedWhitePaper(updated, itemId: item.id)
            }
            MeekerHaptics.lightTap()
            showToast(createNewVariant == true ? "Creating new infographic variant..." : "Refining infographic...")
            startPollingInfographic(reportId: updated.id, itemId: item.id, isStandaloneBrief: isStandaloneBrief)
        } catch {
            rollbackOptimisticStudioMutation(
                request: rollbackRequest,
                targetItemID: item.id,
                reportID: report.id,
                previousReport: previousReport,
                previousItem: previousItem,
                emitWarningHaptic: true
            )
            throw error
        }
    }

    /// Convenience non-throwing `reportId` overload for refining an infographic gallery variant.
    func refineInfographic(
        for item: ActionItem,
        reportId: String,
        instructions: String,
        orientation: InfographicOrientation? = nil,
        style: ReportStyle? = nil,
        visualTheme: String? = nil,
        sourceVariantId: String? = nil,
        createNewVariant: Bool? = nil
    ) async {
        let rollbackRequest = accountSession.request(for: cloudSettings)
        let previousItemID = actionItems.first(where: { $0.id == item.id })?.id
        let resolvedReport = whitePaperReports[reportId]
            ?? wpCache.loadReport(reportId: reportId)
            ?? infographicReport(for: item)
            ?? WhitePaperReport(
                id: reportId,
                userId: cloudSettings.userId,
                actionItemId: item.id,
                query: item.title,
                title: item.title,
                style: style ?? preferences.reportStyle,
                status: .completed
            )
        do {
            try await refineInfographic(
                for: item,
                report: resolvedReport,
                instructions: instructions,
                orientation: orientation,
                style: style,
                visualTheme: visualTheme,
                sourceVariantId: sourceVariantId,
                createNewVariant: createNewVariant
            )
        } catch {
            rollbackOptimisticStudioMutation(
                request: rollbackRequest,
                previousItemID: previousItemID,
                targetItemID: item.id,
                emitWarningHaptic: true,
                toastMessage: "Infographic refinement failed: \(error.localizedDescription)"
            )
        }
    }

    /// Deletes a specific infographic gallery variant from Cloud Run, purges its local memory & disk cache,
    /// mirrors updated variant count & status onto the linked `ActionItem`, and persists via `SharedStore`.
    func deleteInfographicVariant(for item: ActionItem, reportId: String, variantId: String) async {
        let existingReport = whitePaperReports[reportId] ?? wpCache.loadReport(reportId: reportId)
        let deletedAssetId = existingReport?.resolvedInfographicVariants
            .first(where: { $0.id == variantId || $0.assetId == variantId })?.assetId
            ?? variantId

        await ensureFirebaseAuthSession()
        do {
            let updated = try await performAuthedCloudCall {
                try await self.api.deleteInfographicVariant(reportId: reportId, variantId: variantId)
            }
            invalidateCachedInfographicImage(reportId: reportId, assetId: deletedAssetId)

            whitePaperReports[reportId] = updated
            wpCache.saveReport(updated)

            let remainingVariants = updated.resolvedInfographicVariants
            if let nextActiveAsset = updated.infographicAssetId?.trimmingCharacters(in: .whitespacesAndNewlines),
               !nextActiveAsset.isEmpty {
                let nextKey = Self.infographicCacheKey(reportId: reportId, assetId: nextActiveAsset)
                if let existingBytes = infographicImageCache[nextKey], !existingBytes.isEmpty {
                    setInfographicCacheEntries(existingBytes, forKeys: [nextKey, reportId])
                } else {
                    removeInfographicCacheEntry(forKey: reportId)
                }
            } else if remainingVariants.isEmpty {
                removeInfographicCacheEntry(forKey: reportId)
                try? FileManager.default.removeItem(at: infographicImageDiskURL(for: reportId, assetId: nil))
            }

            if var linked = actionItems.first(where: { $0.id == item.id }),
               linked.status != .dismissed, linked.status != .undone {
                let isStandaloneBrief = reportId == Self.briefInfographicReportId(for: item.id)
                    || reportId.hasPrefix("wp_info_")
                    || reportId.hasPrefix("info_")
                linked.applyArtifactMetadata(from: updated, isStandaloneBrief: isStandaloneBrief)
                linked.infographicVariantCount = remainingVariants.isEmpty ? nil : remainingVariants.count
                linked.infographicStatus = updated.infographicStatus
                linked.infographicProgress = updated.infographicProgress
                linked.infographicOrientation = updated.infographicOrientation
                linked.infographicDriveUrl = updated.infographicDriveUrl
                linked.updatedAt = updated.updatedAt
                replaceItem(linked)
            }

            persistAndReloadWidgets()
            MeekerHaptics.lightTap()
            showToast("Removed infographic variant")
        } catch {
            MeekerHaptics.warning()
            showToast("Could not remove infographic variant: \(error.localizedDescription)")
        }
    }

    nonisolated static func infographicCacheKey(reportId: String, assetId: String?) -> String {
        let cleanAssetId = assetId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return cleanAssetId.isEmpty ? reportId : "\(reportId)::\(cleanAssetId)"
    }

    /// Pure read-only cache lookup for SwiftUI views (checks variant-specific key first, then legacy `reportId` mirror).
    func cachedInfographicImageData(reportId: String, assetId: String? = nil) -> Data? {
        let cleanAsset = assetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveAsset = (cleanAsset?.isEmpty == false) ? cleanAsset : nil
        let key = Self.infographicCacheKey(reportId: reportId, assetId: effectiveAsset)
        if let cached = infographicImageCache[key], !cached.isEmpty {
            return cached
        }
        let activeAsset = whitePaperReports[reportId]?.infographicAssetId?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if effectiveAsset == nil {
            if let activeAsset, !activeAsset.isEmpty {
                let activeKey = Self.infographicCacheKey(reportId: reportId, assetId: activeAsset)
                if let activeData = infographicImageCache[activeKey], !activeData.isEmpty {
                    return activeData
                }
            }
            if let fallback = infographicImageCache[reportId], !fallback.isEmpty {
                return fallback
            }
        } else if effectiveAsset == activeAsset || (activeAsset == nil && effectiveAsset == "infographic-main") {
            if let fallback = infographicImageCache[reportId], !fallback.isEmpty {
                return fallback
            }
        }
        return nil
    }

    nonisolated private static func sanitizeInfographicFileToken(_ raw: String, fallback: String) -> String {
        let cleaned = raw.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        return cleaned.isEmpty ? fallback : cleaned
    }

    private func infographicImageDirectoryURL() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("MeekerInfographics", isDirectory: true)
    }

    private func infographicImageDiskURL(for reportId: String, assetId: String? = nil) -> URL {
        let safeReport = Self.sanitizeInfographicFileToken(reportId, fallback: "infographic")
        let cleanAsset = assetId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fileName: String
        if cleanAsset.isEmpty {
            fileName = "infographic-\(safeReport).bin"
        } else {
            let safeAsset = Self.sanitizeInfographicFileToken(cleanAsset, fallback: "variant")
            fileName = "infographic-\(safeReport)-\(safeAsset).bin"
        }
        return infographicImageDirectoryURL().appendingPathComponent(fileName)
    }

    private func setInfographicCacheEntries(_ data: Data, forKeys keys: [String]) {
        guard !keys.isEmpty else { return }
        for key in keys {
            infographicImageCache[key] = data
            ByteBoundedLRUPolicy.touch(key, in: &infographicImageCacheOrder)
        }
        ByteBoundedLRUPolicy.enforceBudget(
            storage: &infographicImageCache,
            order: &infographicImageCacheOrder,
            protectedKeys: Set(keys),
            maxEntries: Self.maxInfographicMemoryEntries,
            maxBytes: Self.maxInfographicMemoryBytes,
            byteCount: \.count
        )
    }

    private func removeInfographicCacheEntry(forKey key: String) {
        infographicImageCache.removeValue(forKey: key)
        infographicImageCacheOrder.removeAll { $0 == key }
    }

    @inline(never)
    private func storeCachedInfographicImageData(_ data: Data, reportId: String, assetId: String?) {
        let cleanAsset = assetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveAsset = (cleanAsset?.isEmpty == false) ? cleanAsset : nil
        var keys = [Self.infographicCacheKey(reportId: reportId, assetId: effectiveAsset)]

        let activeAsset = whitePaperReports[reportId]?.infographicAssetId?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if effectiveAsset == nil {
            if let activeAsset, !activeAsset.isEmpty {
                keys.append(Self.infographicCacheKey(reportId: reportId, assetId: activeAsset))
            }
        } else if effectiveAsset == activeAsset || (activeAsset == nil && effectiveAsset == "infographic-main") {
            keys.append(reportId)
        }
        setInfographicCacheEntries(data, forKeys: keys)
    }

    /// Removes ONLY the specified infographic slot (never wipes other gallery variant entries).
    private func invalidateCachedInfographicImage(reportId: String, assetId: String? = nil) {
        let cleanAsset = assetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveAsset = (cleanAsset?.isEmpty == false) ? cleanAsset : nil
        let activeAsset = whitePaperReports[reportId]?.infographicAssetId?
            .trimmingCharacters(in: .whitespacesAndNewlines)

        var urlsToRemove: [URL] = []
        if let effectiveAsset {
            let key = Self.infographicCacheKey(reportId: reportId, assetId: effectiveAsset)
            removeInfographicCacheEntry(forKey: key)
            urlsToRemove.append(infographicImageDiskURL(for: reportId, assetId: effectiveAsset))
            if effectiveAsset == activeAsset || (activeAsset == nil && effectiveAsset == "infographic-main") {
                removeInfographicCacheEntry(forKey: reportId)
                urlsToRemove.append(infographicImageDiskURL(for: reportId, assetId: nil))
            }
        } else {
            removeInfographicCacheEntry(forKey: reportId)
            urlsToRemove.append(infographicImageDiskURL(for: reportId, assetId: nil))
            if let activeAsset, !activeAsset.isEmpty {
                let activeKey = Self.infographicCacheKey(reportId: reportId, assetId: activeAsset)
                removeInfographicCacheEntry(forKey: activeKey)
                urlsToRemove.append(infographicImageDiskURL(for: reportId, assetId: activeAsset))
            }
        }
        let urls = urlsToRemove
        mediaDiskQueue.async {
            for url in urls {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// Purges every infographic variant cache entry and disk file for a report (used when deleting an ActionItem).
    private func invalidateAllCachedInfographicImages(for reportId: String) {
        let prefix = "\(reportId)::"
        let keysToRemove = infographicImageCache.keys.filter { $0 == reportId || $0.hasPrefix(prefix) }
        for key in keysToRemove {
            removeInfographicCacheEntry(forKey: key)
        }
        let safeReport = Self.sanitizeInfographicFileToken(reportId, fallback: "infographic")
        let dir = infographicImageDirectoryURL()
        mediaDiskQueue.async {
            if let files = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
                for file in files {
                    let name = file.lastPathComponent
                    if name == "infographic-\(safeReport).bin"
                        || name.hasPrefix("infographic-\(safeReport)-")
                        || name == "\(safeReport).img" {
                        try? FileManager.default.removeItem(at: file)
                    }
                }
            }
        }
    }

    /// Downloads true selectable-text vector SVG markup for a hybrid-vector infographic variant.
    func fetchInfographicSVG(reportId: String, variantId: String) async throws -> String {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.fetchInfographicSVG(reportId: reportId, variantId: variantId)
        }
    }

    /// Fetches structured infographic sections for instant inline copy editing.
    func fetchInfographicPlan(reportId: String, variantId: String) async throws -> InfographicPlanPayload {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.fetchInfographicPlan(reportId: reportId, variantId: variantId)
        }
    }

    /// Patches inline copy on a hybrid-vector infographic/carousel, re-composes vector/PNG immediately, and invalidates cached image bytes.
    func patchInfographicVariantText(
        reportId: String,
        variantId: String,
        assetId: String,
        carouselAssetIds: [String]?,
        title: String,
        subtitle: String,
        footerSourceLine: String?,
        sections: [InfographicSectionPlan]
    ) async throws -> WhitePaperReport {
        await ensureFirebaseAuthSession()
        let result = try await performAuthedCloudCall {
            try await self.api.patchInfographicVariantText(
                reportId: reportId,
                variantId: variantId,
                title: title,
                subtitle: subtitle,
                footerSourceLine: footerSourceLine,
                sections: sections
            )
        }
        invalidateCachedInfographicImage(reportId: reportId, assetId: assetId)
        for cid in carouselAssetIds ?? [] {
            invalidateCachedInfographicImage(reportId: reportId, assetId: cid)
        }
        applyFetchedWhitePaper(result.report, itemId: result.report.actionItemId)
        MeekerHaptics.actionApproved()
        showToast("Infographic copy updated!")
        return result.report
    }

    /// Loads rendered Infographic PNG/JPEG bytes from memory cache, variant-specific disk cache
    /// (`Caches/MeekerInfographics`), or Cloud Run `/api/research/reports/:id/infographic/image`.
    func loadInfographicImageData(
        reportId: String,
        assetId: String? = nil,
        forceRefresh: Bool = false
    ) async throws -> Data {
        let sessionGen = accountSession.generation
        let diskGen = mediaDiskGeneration.current()
        let cleanAsset = assetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveAsset = (cleanAsset?.isEmpty == false) ? cleanAsset : nil
        let cacheKey = Self.infographicCacheKey(reportId: reportId, assetId: effectiveAsset)

        if !forceRefresh, let cached = infographicImageCache[cacheKey], !cached.isEmpty {
            storeCachedInfographicImageData(cached, reportId: reportId, assetId: effectiveAsset)
            return cached
        }
        let diskURL = infographicImageDiskURL(for: reportId, assetId: effectiveAsset)
        if !forceRefresh {
            let diskQueue = mediaDiskQueue
            let diskData: Data? = await withCheckedContinuation { continuation in
                diskQueue.async {
                    guard let data = try? Data(contentsOf: diskURL), data.count > 256 else {
                        continuation.resume(returning: nil)
                        return
                    }
                    continuation.resume(returning: data)
                }
            }
            guard accountSession.generation == sessionGen else { throw CancellationError() }
            if let diskData {
                storeCachedInfographicImageData(diskData, reportId: reportId, assetId: effectiveAsset)
                return diskData
            }
        }
        await ensureFirebaseAuthSession()
        guard accountSession.generation == sessionGen else { throw CancellationError() }
        let fetched = try await performAuthedCloudCall {
            try await self.api.fetchWhitePaperInfographicImage(reportId: reportId, assetId: effectiveAsset)
        }
        guard accountSession.generation == sessionGen else { throw CancellationError() }
        let activeURL: URL? = {
            guard effectiveAsset == nil,
                  let activeAsset = whitePaperReports[reportId]?.infographicAssetId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !activeAsset.isEmpty else {
                return nil
            }
            return infographicImageDiskURL(for: reportId, assetId: activeAsset)
        }()
        let fetchedData = fetched.data
        let pruneDir = infographicImageDirectoryURL()
        let genBox = mediaDiskGeneration
        mediaDiskQueue.async {
            guard genBox.current() == diskGen else { return }
            let dir = diskURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? fetchedData.write(to: diskURL, options: AppleDataProtection.cacheWriteOptions)
            AppleDataProtection.applyProtection(to: diskURL, excludeFromBackup: true)
            if let activeURL {
                try? fetchedData.write(to: activeURL, options: AppleDataProtection.cacheWriteOptions)
                AppleDataProtection.applyProtection(to: activeURL, excludeFromBackup: true)
            }
            Task { @MainActor in
                MeekerMediaCache.shared.scheduleDiskPrune(
                    directory: pruneDir,
                    maxBytes: MeekerMediaCache.maxInfographicDiskBytes
                )
            }
        }
        storeCachedInfographicImageData(fetched.data, reportId: reportId, assetId: effectiveAsset)
        return fetched.data
    }

    private func startPollingInfographic(reportId: String, itemId: String, isStandaloneBrief: Bool) {
        registerPollTask(channel: .infographic, targetId: reportId) { [weak self] token, bgKey in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(1800)
            var lastETag: String?
            while Date() < deadline {
                if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                try? await Task.sleep(for: self.adaptivePollInterval(fast: .seconds(2.5)))
                if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                do {
                    guard let remote = try await self.pollWhitePaperReportIfModified(reportId: reportId, lastETag: &lastETag) else {
                        continue
                    }
                    if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                    if isStandaloneBrief {
                        self.applyBriefInfographicReport(remote, itemId: itemId)
                    } else {
                        self.applyFetchedWhitePaper(remote, itemId: itemId)
                    }
                    if remote.hasCompletedInfographic {
                        _ = try? await self.loadInfographicImageData(
                            reportId: remote.id,
                            assetId: remote.infographicAssetId,
                            forceRefresh: true
                        )
                        MeekerHaptics.actionApproved()
                        MeekerNotificationManager.shared.notifyInfographicReady(
                            report: remote,
                            enabled: self.preferences.enableCompletionNotifications
                        )
                        let orient = (remote.infographicOrientation ?? .portrait).shortName
                        self.showToast("\(orient) infographic ready!")
                        return
                    }
                    if remote.infographicStatus == .failed {
                        MeekerHaptics.warning()
                        MeekerNotificationManager.shared.notifyJobFailed(
                            title: "Infographic Failed",
                            detail: "\(remote.title): \(remote.infographicError ?? "Could not generate infographic.")",
                            itemId: itemId,
                            enabled: self.preferences.enableCompletionNotifications
                        )
                        self.showToast("Infographic failed: \(remote.infographicError ?? "Unknown error")")
                        return
                    }
                } catch {
                    // Keep polling through brief network hiccups
                }
            }
        }
    }

    // MARK: - Video Studio

    nonisolated static func briefVideoReportId(for actionItemId: String) -> String {
        WhitePaperReport.briefVideoReportId(for: actionItemId)
    }

    nonisolated static func videoCacheKey(reportId: String, assetId: String?) -> String {
        let clean = assetId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return clean.isEmpty ? reportId : "\(reportId)::\(clean)"
    }

    @inline(never)
    private func memoryReportLookup(id: String) -> WhitePaperReport? {
        whitePaperReports[id] ?? wpCache.memoryReport(reportId: id)
    }

    @inline(never)
    private func reportWithVideoActivity(id: String) -> WhitePaperReport? {
        guard let candidate = memoryReportLookup(id: id) else { return nil }
        if candidate.hasCompletedVideo || candidate.isGeneratingVideo || candidate.videoStatus == .failed {
            return candidate
        }
        return nil
    }

    /// Pure read-only lookup for SwiftUI views (never mutates `@Observable` state or hits disk in `View.body`).
    /// Keeps at most one `WhitePaperReport?` on the stack at a time to stay well below arm64 stack limits.
    @inline(never)
    func videoReport(for item: ActionItem) -> WhitePaperReport? {
        let briefVidId = Self.briefVideoReportId(for: item.id)
        let briefInfoId = Self.briefInfographicReportId(for: item.id)
        let briefSlidesId = Self.briefSlidesReportId(for: item.id)

        if let wp = whitePaperReport(for: item) {
            if wp.hasCompletedVideo || wp.isGeneratingVideo || wp.videoStatus == .failed {
                return wp
            }
            if let vid = reportWithVideoActivity(id: briefVidId) { return vid }
            if let info = reportWithVideoActivity(id: briefInfoId) { return info }
            if let slides = reportWithVideoActivity(id: briefSlidesId) { return slides }
            if wp.status == .completed {
                return wp
            }
        }
        if let briefVid = memoryReportLookup(id: briefVidId) {
            return briefVid
        }
        if let info = reportWithVideoActivity(id: briefInfoId) { return info }
        if let slides = reportWithVideoActivity(id: briefSlidesId) { return slides }
        return nil
    }

    nonisolated private static func sanitizeVideoFileToken(_ raw: String, fallback: String) -> String {
        let cleaned = raw.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        return cleaned.isEmpty ? fallback : cleaned
    }

    private func videoMediaDirectoryURL() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("MeekerVideos", isDirectory: true)
    }

    private func videoThumbnailDirectoryURL() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("MeekerVideoThumbs", isDirectory: true)
    }

    private func videoMediaDiskURL(for reportId: String, assetId: String? = nil) -> URL {
        let safeReport = Self.sanitizeVideoFileToken(reportId, fallback: "video")
        let cleanAsset = assetId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fileName: String
        if cleanAsset.isEmpty {
            fileName = "video-\(safeReport).mp4"
        } else {
            let safeAsset = Self.sanitizeVideoFileToken(cleanAsset, fallback: "main")
            fileName = "video-\(safeReport)-\(safeAsset).mp4"
        }
        return videoMediaDirectoryURL().appendingPathComponent(fileName)
    }

    private func videoThumbnailDiskURL(for reportId: String, assetId: String? = nil) -> URL {
        let safeReport = Self.sanitizeVideoFileToken(reportId, fallback: "video")
        let cleanAsset = assetId?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let fileName: String
        if cleanAsset.isEmpty {
            fileName = "thumb-\(safeReport).jpg"
        } else {
            let safeAsset = Self.sanitizeVideoFileToken(cleanAsset, fallback: "main")
            fileName = "thumb-\(safeReport)-\(safeAsset).jpg"
        }
        return videoThumbnailDirectoryURL().appendingPathComponent(fileName)
    }

    @inline(never)
    private func resolveVideoThumbnailLookupMeta(
        reportId: String,
        effectiveAsset: String?
    ) -> (activeVideo: String?, activeThumb: String?, siblingCandidates: [String]) {
        guard let report = whitePaperReports[reportId] else {
            return (nil, nil, [])
        }
        let activeVideo = report.videoAssetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeThumb = report.videoThumbnailAssetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        var siblings: [String] = []
        if let effectiveAsset,
           let matched = report.resolvedVideoVariants.first(where: {
               $0.assetId == effectiveAsset || $0.thumbnailAssetId == effectiveAsset || $0.id == effectiveAsset
           }) {
            siblings = [matched.thumbnailAssetId, matched.assetId].compactMap { $0 }
        }
        return (activeVideo, activeThumb, siblings)
    }

    /// Pure read-only thumbnail cache lookup for SwiftUI views (checks variant key, sibling variant asset/thumb keys, and active `reportId` mirror).
    @inline(never)
    func cachedVideoThumbnailData(reportId: String, assetId: String? = nil) -> Data? {
        let cleanAsset = assetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveAsset = (cleanAsset?.isEmpty == false) ? cleanAsset : nil
        let key = Self.videoCacheKey(reportId: reportId, assetId: effectiveAsset)
        if let cached = videoThumbnailCache[key], !cached.isEmpty {
            return cached
        }
        let meta = resolveVideoThumbnailLookupMeta(reportId: reportId, effectiveAsset: effectiveAsset)
        let activeVideoAsset = meta.activeVideo
        let activeThumbAsset = meta.activeThumb

        if let effectiveAsset {
            for candidate in meta.siblingCandidates {
                let sibKey = Self.videoCacheKey(reportId: reportId, assetId: candidate)
                if let data = videoThumbnailCache[sibKey], !data.isEmpty {
                    return data
                }
            }
            let matchesActive = (activeThumbAsset == effectiveAsset)
                || (activeVideoAsset == effectiveAsset)
                || (activeVideoAsset == nil && activeThumbAsset == nil && effectiveAsset == "video-main")
            if matchesActive, let fallback = videoThumbnailCache[reportId], !fallback.isEmpty {
                return fallback
            }
        } else {
            if let activeThumbAsset, !activeThumbAsset.isEmpty {
                let activeKey = Self.videoCacheKey(reportId: reportId, assetId: activeThumbAsset)
                if let activeData = videoThumbnailCache[activeKey], !activeData.isEmpty {
                    return activeData
                }
            }
            if let activeVideoAsset, !activeVideoAsset.isEmpty {
                let activeKey = Self.videoCacheKey(reportId: reportId, assetId: activeVideoAsset)
                if let activeData = videoThumbnailCache[activeKey], !activeData.isEmpty {
                    return activeData
                }
            }
            if let fallback = videoThumbnailCache[reportId], !fallback.isEmpty {
                return fallback
            }
        }
        return nil
    }

    /// Checks disk for an existing non-empty cached `.mp4` file in `Library/Caches/MeekerVideos` and returns its local `URL`.
    func cachedVideoFileURL(reportId: String, assetId: String? = nil) -> URL? {
        let cleanAsset = assetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveAsset = (cleanAsset?.isEmpty == false) ? cleanAsset : nil
        let activeAsset = whitePaperReports[reportId]?.videoAssetId?.trimmingCharacters(in: .whitespacesAndNewlines)

        var candidates: [URL] = [videoMediaDiskURL(for: reportId, assetId: effectiveAsset)]
        if effectiveAsset == nil, let activeAsset, !activeAsset.isEmpty {
            candidates.append(videoMediaDiskURL(for: reportId, assetId: activeAsset))
        } else if let effectiveAsset, (effectiveAsset == activeAsset || (activeAsset == nil && effectiveAsset == "video-main")) {
            candidates.append(videoMediaDiskURL(for: reportId, assetId: nil))
        }

        let fm = FileManager.default
        for url in candidates {
            if fm.fileExists(atPath: url.path),
               let attrs = try? fm.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? Int,
               size > 512 {
                return url
            }
        }
        return nil
    }

    private func setVideoThumbnailCacheEntries(_ data: Data, forKeys keys: [String]) {
        guard !keys.isEmpty else { return }
        for key in keys {
            videoThumbnailCache[key] = data
            ByteBoundedLRUPolicy.touch(key, in: &videoThumbnailCacheOrder)
        }
        ByteBoundedLRUPolicy.enforceBudget(
            storage: &videoThumbnailCache,
            order: &videoThumbnailCacheOrder,
            protectedKeys: Set(keys),
            maxEntries: Self.maxVideoThumbnailMemoryEntries,
            maxBytes: Self.maxVideoThumbnailMemoryBytes,
            byteCount: \.count
        )
    }

    private func removeVideoThumbnailCacheEntry(forKey key: String) {
        videoThumbnailCache.removeValue(forKey: key)
        videoThumbnailCacheOrder.removeAll { $0 == key }
    }

    @inline(never)
    private func storeCachedVideoThumbnailData(_ data: Data, reportId: String, assetId: String?) {
        let cleanAsset = assetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveAsset = (cleanAsset?.isEmpty == false) ? cleanAsset : nil
        var keys = [Self.videoCacheKey(reportId: reportId, assetId: effectiveAsset)]

        let report = whitePaperReports[reportId]
        let activeVideoAsset = report?.videoAssetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeThumbAsset = report?.videoThumbnailAssetId?.trimmingCharacters(in: .whitespacesAndNewlines)

        if let effectiveAsset {
            if let matched = report?.resolvedVideoVariants.first(where: {
                $0.assetId == effectiveAsset || $0.thumbnailAssetId == effectiveAsset || $0.id == effectiveAsset
            }) {
                keys.append(Self.videoCacheKey(reportId: reportId, assetId: matched.assetId))
                if let thumbId = matched.thumbnailAssetId, !thumbId.isEmpty {
                    keys.append(Self.videoCacheKey(reportId: reportId, assetId: thumbId))
                }
            }
            let matchesActive = (activeThumbAsset == effectiveAsset)
                || (activeVideoAsset == effectiveAsset)
                || (activeVideoAsset == nil && activeThumbAsset == nil && effectiveAsset == "video-main")
            if matchesActive {
                keys.append(reportId)
            }
        } else {
            if let activeThumbAsset, !activeThumbAsset.isEmpty {
                keys.append(Self.videoCacheKey(reportId: reportId, assetId: activeThumbAsset))
            }
            if let activeVideoAsset, !activeVideoAsset.isEmpty {
                keys.append(Self.videoCacheKey(reportId: reportId, assetId: activeVideoAsset))
            }
        }
        setVideoThumbnailCacheEntries(data, forKeys: keys)
    }

    /// Removes ONLY the specified video variant's cached `.mp4` and poster `.jpg` files and thumbnail memory entries.
    private func invalidateCachedVideoVariant(
        reportId: String,
        assetId: String? = nil,
        thumbnailAssetId: String? = nil
    ) {
        let cleanAsset = assetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveAsset = (cleanAsset?.isEmpty == false) ? cleanAsset : nil
        let cleanThumb = thumbnailAssetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveThumb = (cleanThumb?.isEmpty == false) ? cleanThumb : nil
        let report = whitePaperReports[reportId]
        let activeAsset = report?.videoAssetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let activeThumb = report?.videoThumbnailAssetId?.trimmingCharacters(in: .whitespacesAndNewlines)

        var urlsToRemove: [URL] = []
        if let effectiveAsset {
            removeVideoThumbnailCacheEntry(forKey: Self.videoCacheKey(reportId: reportId, assetId: effectiveAsset))
            urlsToRemove.append(videoMediaDiskURL(for: reportId, assetId: effectiveAsset))
            urlsToRemove.append(videoThumbnailDiskURL(for: reportId, assetId: effectiveAsset))
        }
        if let effectiveThumb {
            removeVideoThumbnailCacheEntry(forKey: Self.videoCacheKey(reportId: reportId, assetId: effectiveThumb))
            urlsToRemove.append(videoThumbnailDiskURL(for: reportId, assetId: effectiveThumb))
        }
        let matchesActive = effectiveAsset == nil
            || effectiveAsset == activeAsset
            || (effectiveThumb != nil && effectiveThumb == activeThumb)
            || (activeAsset == nil && effectiveAsset == "video-main")
        if matchesActive {
            removeVideoThumbnailCacheEntry(forKey: reportId)
            urlsToRemove.append(videoMediaDiskURL(for: reportId, assetId: nil))
            urlsToRemove.append(videoThumbnailDiskURL(for: reportId, assetId: nil))
            if effectiveAsset == nil {
                if let activeAsset, !activeAsset.isEmpty {
                    removeVideoThumbnailCacheEntry(forKey: Self.videoCacheKey(reportId: reportId, assetId: activeAsset))
                    urlsToRemove.append(videoMediaDiskURL(for: reportId, assetId: activeAsset))
                    urlsToRemove.append(videoThumbnailDiskURL(for: reportId, assetId: activeAsset))
                }
                if let activeThumb, !activeThumb.isEmpty {
                    removeVideoThumbnailCacheEntry(forKey: Self.videoCacheKey(reportId: reportId, assetId: activeThumb))
                    urlsToRemove.append(videoThumbnailDiskURL(for: reportId, assetId: activeThumb))
                }
            }
        }
        let urls = urlsToRemove
        mediaDiskQueue.async {
            for url in urls {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    /// Purges every video variant `.mp4` and poster `.jpg` cache entry for a report (used when deleting an ActionItem).
    private func invalidateAllCachedVideos(for reportId: String) {
        let prefix = "\(reportId)::"
        let keysToRemove = videoThumbnailCache.keys.filter { $0 == reportId || $0.hasPrefix(prefix) }
        for key in keysToRemove {
            removeVideoThumbnailCacheEntry(forKey: key)
        }
        let safeReport = Self.sanitizeVideoFileToken(reportId, fallback: "video")
        let mediaDir = videoMediaDirectoryURL()
        let thumbDir = videoThumbnailDirectoryURL()
        mediaDiskQueue.async {
            let fm = FileManager.default
            if let mediaFiles = try? fm.contentsOfDirectory(at: mediaDir, includingPropertiesForKeys: nil) {
                for file in mediaFiles {
                    let name = file.lastPathComponent
                    if name == "video-\(safeReport).mp4" || name.hasPrefix("video-\(safeReport)-") {
                        try? fm.removeItem(at: file)
                    }
                }
            }
            if let thumbFiles = try? fm.contentsOfDirectory(at: thumbDir, includingPropertiesForKeys: nil) {
                for file in thumbFiles {
                    let name = file.lastPathComponent
                    if name == "thumb-\(safeReport).jpg" || name.hasPrefix("thumb-\(safeReport)-") {
                        try? fm.removeItem(at: file)
                    }
                }
            }
        }
    }

    /// Loads rendered Video Studio poster thumbnail bytes from memory cache, disk cache (`Caches/MeekerVideoThumbs`),
    /// or Cloud Run `/api/research/reports/:id/video/thumbnail`.
    func loadVideoThumbnailData(
        reportId: String,
        assetId: String? = nil,
        forceRefresh: Bool = false
    ) async throws -> Data {
        let cleanAsset = assetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveAsset = (cleanAsset?.isEmpty == false) ? cleanAsset : nil

        // Map variant MP4 assetIds to their server-accepted thumbnailAssetId when known so
        // callers can pass either `variant.thumbnailAssetId`, `variant.assetId`, or `nil`.
        let report = whitePaperReports[reportId]
        let apiThumbAssetId: String? = {
            guard let effectiveAsset else { return nil }
            if let matched = report?.resolvedVideoVariants.first(where: {
                $0.thumbnailAssetId == effectiveAsset || $0.assetId == effectiveAsset || $0.id == effectiveAsset
            }) {
                if let thumb = matched.thumbnailAssetId?.trimmingCharacters(in: .whitespacesAndNewlines), !thumb.isEmpty {
                    return thumb
                }
                return matched.assetId == effectiveAsset ? nil : effectiveAsset
            }
            if let activeVideo = report?.videoAssetId?.trimmingCharacters(in: .whitespacesAndNewlines),
               effectiveAsset == activeVideo,
               effectiveAsset != report?.videoThumbnailAssetId?.trimmingCharacters(in: .whitespacesAndNewlines) {
                let activeThumb = report?.videoThumbnailAssetId?.trimmingCharacters(in: .whitespacesAndNewlines)
                return (activeThumb?.isEmpty == false) ? activeThumb : nil
            }
            return effectiveAsset
        }()

        if !forceRefresh,
           let cached = cachedVideoThumbnailData(reportId: reportId, assetId: effectiveAsset ?? apiThumbAssetId),
           !cached.isEmpty {
            storeCachedVideoThumbnailData(cached, reportId: reportId, assetId: effectiveAsset)
            return cached
        }

        let sessionGen = accountSession.generation
        let diskGen = mediaDiskGeneration.current()
        let diskAsset = apiThumbAssetId ?? effectiveAsset
        let diskURL = videoThumbnailDiskURL(for: reportId, assetId: diskAsset)
        let activeThumbForDisk: (assetId: String, url: URL)? = {
            guard diskAsset == nil,
                  let activeThumb = report?.videoThumbnailAssetId?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !activeThumb.isEmpty else {
                return nil
            }
            return (activeThumb, videoThumbnailDiskURL(for: reportId, assetId: activeThumb))
        }()
        if !forceRefresh {
            let diskQueue = mediaDiskQueue
            let diskHit: (data: Data, matchedAsset: String?)? = await withCheckedContinuation { continuation in
                diskQueue.async {
                    if let diskData = try? Data(contentsOf: diskURL), diskData.count > 256 {
                        continuation.resume(returning: (diskData, effectiveAsset ?? diskAsset))
                        return
                    }
                    if let activeThumbForDisk,
                       let diskData = try? Data(contentsOf: activeThumbForDisk.url),
                       diskData.count > 256 {
                        continuation.resume(returning: (diskData, activeThumbForDisk.assetId))
                        return
                    }
                    continuation.resume(returning: nil)
                }
            }
            guard accountSession.generation == sessionGen else { throw CancellationError() }
            if let diskHit {
                storeCachedVideoThumbnailData(diskHit.data, reportId: reportId, assetId: diskHit.matchedAsset)
                return diskHit.data
            }
        }

        await ensureFirebaseAuthSession()
        guard accountSession.generation == sessionGen else { throw CancellationError() }
        let data = try await performAuthedCloudCall {
            try await self.api.fetchWhitePaperVideoThumbnail(reportId: reportId, assetId: apiThumbAssetId)
        }
        guard accountSession.generation == sessionGen else { throw CancellationError() }

        let activeURL = activeThumbForDisk?.url
        let pruneDir = videoThumbnailDirectoryURL()
        let genBox = mediaDiskGeneration
        mediaDiskQueue.async {
            guard genBox.current() == diskGen else { return }
            let dir = diskURL.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? data.write(to: diskURL, options: AppleDataProtection.cacheWriteOptions)
            AppleDataProtection.applyProtection(to: diskURL, excludeFromBackup: true)
            if let activeURL {
                try? data.write(to: activeURL, options: AppleDataProtection.cacheWriteOptions)
                AppleDataProtection.applyProtection(to: activeURL, excludeFromBackup: true)
            }
            Task { @MainActor in
                MeekerMediaCache.shared.scheduleDiskPrune(
                    directory: pruneDir,
                    maxBytes: MeekerMediaCache.maxVideoThumbDiskBytes
                )
            }
        }
        storeCachedVideoThumbnailData(data, reportId: reportId, assetId: effectiveAsset)
        if apiThumbAssetId != effectiveAsset {
            storeCachedVideoThumbnailData(data, reportId: reportId, assetId: apiThumbAssetId)
        }
        return data
    }

    /// Returns a cached local `.mp4` `URL` immediately when present and `!forceRefresh`, otherwise downloads via
    /// Cloud Run `/api/research/reports/:id/video/media` and writes atomically to `Library/Caches/MeekerVideos`.
    func loadVideoFileURL(
        reportId: String,
        assetId: String? = nil,
        forceRefresh: Bool = false
    ) async throws -> URL {
        let cleanAsset = assetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveAsset = (cleanAsset?.isEmpty == false) ? cleanAsset : nil
        let activeAsset = whitePaperReports[reportId]?.videoAssetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedAssetForDisk = effectiveAsset ?? ((activeAsset?.isEmpty == false) ? activeAsset : nil)

        if !forceRefresh, let cachedURL = cachedVideoFileURL(reportId: reportId, assetId: effectiveAsset) {
            return cachedURL
        }

        let accountGen = accountSession.generation
        let diskGen = mediaDiskGeneration.current()
        let targetURL = videoMediaDiskURL(for: reportId, assetId: resolvedAssetForDisk)
        let stagingURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("meeker-video-stage-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: stagingURL) }

        await ensureFirebaseAuthSession()
        guard accountSession.generation == accountGen, mediaDiskGeneration.current() == diskGen else {
            throw CancellationError()
        }
        _ = try await performAuthedCloudCall {
            try await self.api.downloadWhitePaperVideoToFile(
                reportId: reportId,
                assetId: effectiveAsset,
                destinationURL: stagingURL
            )
        }
        try Task.checkCancellation()
        guard accountSession.generation == accountGen, mediaDiskGeneration.current() == diskGen else {
            throw CancellationError()
        }

        let dir = targetURL.deletingLastPathComponent()
        let genBox = mediaDiskGeneration
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            mediaDiskQueue.async {
                guard genBox.current() == diskGen else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                do {
                    let fm = FileManager.default
                    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
                    if fm.fileExists(atPath: targetURL.path) {
                        _ = try fm.replaceItemAt(targetURL, withItemAt: stagingURL)
                    } else {
                        try fm.moveItem(at: stagingURL, to: targetURL)
                    }
                    AppleDataProtection.applyProtection(to: targetURL, excludeFromBackup: true)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        guard accountSession.generation == accountGen, mediaDiskGeneration.current() == diskGen else {
            throw CancellationError()
        }
        MeekerMediaCache.shared.scheduleDiskPrune(
            directory: videoMediaDirectoryURL(),
            maxBytes: MeekerMediaCache.maxVideoDiskBytes
        )
        return targetURL
    }

    /// Generates (or switches to a cached variant of) a narrated 16:9 or 9:16 Explainer or Veo Cinematic
    /// Video Overview from a White Paper, Research Brief, or pending deliverable item.
    @discardableResult
    func startVideo(
        for item: ActionItem,
        mode: VideoProductionMode? = nil,
        aspectRatio: VideoAspectRatio? = nil,
        narrationFormat: VideoNarrationFormat? = nil,
        burnCaptions: Bool? = nil,
        style: ReportStyle? = nil,
        visualTheme: String? = nil,
        createNewVariant: Bool? = nil,
        instructions: String? = nil,
        force: Bool = false
    ) async throws -> WhitePaperReport {
        try requireSourceScope(item)
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()

        let trimmedWPId = item.whitePaperId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasWPId = (trimmedWPId?.isEmpty == false)
        let hydratedWP = hasWPId ? whitePaperReport(for: item) : nil
        let isStandaloneBrief = !hasWPId || (hydratedWP != nil && hydratedWP?.status != .completed)
        let targetReportId = isStandaloneBrief ? Self.briefVideoReportId(for: item.id) : trimmedWPId!

        let chosenMode = mode ?? preferences.defaultVideoMode ?? .explainer
        let chosenAspect = aspectRatio ?? preferences.defaultVideoAspectRatio ?? .landscape
        let chosenBurnCaptions = burnCaptions ?? preferences.defaultVideoBurnCaptions ?? false
        let chosenStyle = style ?? hydratedWP?.style ?? preferences.reportStyle
        let trimmedTheme = visualTheme?.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosenTheme: String? = (trimmedTheme?.isEmpty == false)
            ? trimmedTheme
            : preferences.defaultVideoThemeId
        let trimmedInstructions = (instructions ?? item.deliverableInstructions)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveInstructions = (trimmedInstructions?.isEmpty == false) ? trimmedInstructions : nil

        let existingSeedMarkdown = (hydratedWP?.status == .completed ? hydratedWP?.markdown : nil)
            ?? whitePaperReports[targetReportId]?.markdown
            ?? item.detailedAnswer
            ?? ""
        let hasSubstantiveResearch = existingSeedMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).count >= 180

        let fallbackSeed: WhitePaperReport? = {
            if let existing = hydratedWP, existing.status == .completed,
               !existing.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return existing
            }
            guard let bodyMd = [
                whitePaperReports[targetReportId]?.markdown.trimmingCharacters(in: .whitespacesAndNewlines),
                item.detailedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines),
                item.condensedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines),
            ]
            .compactMap({ $0 })
            .first(where: { $0.count >= 40 }) else {
                return nil
            }
            let wc = max(1, bodyMd.split(whereSeparator: \.isWhitespace).count)
            return WhitePaperReport(
                id: targetReportId,
                userId: cloudSettings.userId,
                actionItemId: item.id,
                query: item.title,
                title: item.title,
                abstract: item.condensedAnswer ?? String(bodyMd.prefix(280)),
                markdown: bodyMd,
                sources: item.sources ?? [],
                style: chosenStyle,
                status: .completed,
                stageLabel: "Complete",
                progressPercent: 100,
                wordCount: wc,
                estimatedReadMinutes: max(1, Int((Double(wc) / 220.0).rounded(.up)))
            )
        }()

        // Immediate optimistic in-progress state on BOTH whitePaperReports and actionItems
        let rollbackRequest = accountSession.request(for: cloudSettings)
        let previousReport = whitePaperReports[targetReportId]
        let previousItem = actionItems.first(where: { $0.id == item.id })
        var optimisticReport = previousReport ?? fallbackSeed ?? WhitePaperReport(
            id: targetReportId,
            userId: cloudSettings.userId,
            actionItemId: item.id,
            query: item.title,
            title: item.title,
            abstract: item.condensedAnswer ?? "",
            markdown: item.detailedAnswer ?? "",
            sources: item.sources ?? [],
            style: chosenStyle,
            status: .completed,
            stageLabel: "Complete",
            progressPercent: 100
        )
        optimisticReport.videoStatus = .scripting
        optimisticReport.videoProgress = 10
        optimisticReport.videoMode = chosenMode
        optimisticReport.videoAspectRatio = chosenAspect
        optimisticReport.videoNarrationFormat = narrationFormat
            ?? previousReport?.videoNarrationFormat
            ?? (chosenMode == .cinematic ? .narrator : .twoHost)
        optimisticReport.videoBurnCaptions = chosenBurnCaptions
        optimisticReport.videoStyle = chosenStyle
        if let chosenTheme, !chosenTheme.isEmpty {
            optimisticReport.videoThemeId = chosenTheme
        }
        let themeShortName = chosenTheme.flatMap { VisualThemePreset.find($0)?.shortName }
        optimisticReport.videoStage = themeShortName.map {
            "Scripting \(chosenMode.shortName) \($0) video (\(chosenAspect.shortName))..."
        } ?? "Scripting \(chosenMode.shortName) video (\(chosenAspect.shortName))..."
        optimisticReport.videoError = nil
        whitePaperReports[targetReportId] = optimisticReport
        if var optItem = previousItem {
            optItem.videoStatus = .scripting
            optItem.videoProgress = 10
            optItem.videoMode = chosenMode
            optItem.error = nil
            if optItem.status == .failed { optItem.status = .pending }
            replaceItem(optItem)
        }

        if createNewVariant != true {
            let sameConfig = previousReport?.videoMode == chosenMode
                && previousReport?.videoAspectRatio == chosenAspect
                && previousReport?.videoThemeId == chosenTheme
                && previousReport?.videoBurnCaptions == chosenBurnCaptions
            if force && sameConfig {
                invalidateCachedVideoVariant(
                    reportId: targetReportId,
                    assetId: previousReport?.videoAssetId,
                    thumbnailAssetId: previousReport?.videoThumbnailAssetId
                )
            } else if force || !sameConfig {
                removeVideoThumbnailCacheEntry(forKey: targetReportId)
            }
        }

        do {
            let updated: WhitePaperReport
            if hasSubstantiveResearch || !isStandaloneBrief {
                updated = try await performAuthedCloudCall {
                    try await self.api.startWhitePaperVideo(
                        reportId: targetReportId,
                        mode: chosenMode,
                        aspectRatio: chosenAspect,
                        narrationFormat: narrationFormat,
                        burnCaptions: chosenBurnCaptions,
                        style: chosenStyle,
                        visualTheme: chosenTheme,
                        createNewVariant: createNewVariant,
                        instructions: effectiveInstructions,
                        force: force,
                        fallbackReport: fallbackSeed
                    )
                }
            } else {
                // Flush any queued offline `.create` mutation first so POST /api/research/video reuses `item.id` in place.
                if let pendingCreate = pendingMutations.first(where: { $0.itemId == item.id && $0.kind == .create }) {
                    if (try? await performAuthedCloudCall({ try await self.api.createAction(item) })) != nil {
                        pendingMutations.removeAll { $0.id == pendingCreate.id }
                    }
                }
                let res = try await performAuthedCloudCall {
                    try await self.api.startStandaloneVideo(
                        query: item.title,
                        mode: chosenMode,
                        aspectRatio: chosenAspect,
                        narrationFormat: narrationFormat,
                        burnCaptions: chosenBurnCaptions,
                        style: chosenStyle,
                        visualTheme: chosenTheme,
                        actionItemId: item.id,
                        instructions: effectiveInstructions
                    )
                }
                replaceItem(res.item)
                updated = res.report
            }

            if isStandaloneBrief {
                applyBriefVideoReport(updated, itemId: item.id)
            } else {
                applyFetchedWhitePaper(updated, itemId: item.id)
            }

            if updated.isGeneratingVideo {
                MeekerHaptics.lightTap()
                showToast(
                    createNewVariant == true
                        ? "Rendering new \(chosenMode.shortName) video variant..."
                        : "Rendering \(chosenMode.shortName) video (\(chosenAspect.shortName))..."
                )
                startPollingVideo(reportId: updated.id, itemId: item.id, isStandaloneBrief: isStandaloneBrief)
            } else if updated.hasCompletedVideo {
                _ = try? await loadVideoThumbnailData(
                    reportId: updated.id,
                    assetId: updated.videoThumbnailAssetId,
                    forceRefresh: force
                )
                MeekerHaptics.actionApproved()
                if preferences.enableCompletionNotifications {
                    MeekerNotificationManager.shared.notifyVideoReady(
                        title: updated.videoTitle ?? updated.title,
                        mode: updated.videoMode ?? chosenMode,
                        durationLabel: updated.formattedVideoDuration,
                        itemId: item.id,
                        reportId: updated.id
                    )
                }
                showToast("Video ready!")
            }
            return updated
        } catch {
            rollbackOptimisticStudioMutation(
                request: rollbackRequest,
                targetItemID: item.id,
                reportID: targetReportId,
                previousReport: previousReport,
                previousItem: previousItem,
                emitWarningHaptic: true
            )
            throw error
        }
    }

    /// Launches a standalone grounded research + Video Studio job from Today Quick Add, shortcuts, or in-place approval.
    @discardableResult
    func startStandaloneVideo(
        query: String,
        mode: VideoProductionMode? = nil,
        aspectRatio: VideoAspectRatio? = nil,
        narrationFormat: VideoNarrationFormat? = nil,
        burnCaptions: Bool? = nil,
        style: ReportStyle? = nil,
        visualTheme: String? = nil,
        actionItemId: String? = nil,
        instructions: String? = nil
    ) async throws -> (item: ActionItem, report: WhitePaperReport) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MeekerAPIError.httpError(400, "Enter a topic or question for the video overview.")
        }
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()

        let chosenMode = mode ?? preferences.defaultVideoMode ?? .explainer
        let chosenAspect = aspectRatio ?? preferences.defaultVideoAspectRatio ?? .landscape
        let chosenBurnCaptions = burnCaptions ?? preferences.defaultVideoBurnCaptions ?? false
        let chosenStyle = style ?? preferences.reportStyle
        let trimmedTheme = visualTheme?.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosenTheme: String? = (trimmedTheme?.isEmpty == false)
            ? trimmedTheme
            : preferences.defaultVideoThemeId
        let trimmedInstructions = instructions?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveInstructions = (trimmedInstructions?.isEmpty == false) ? trimmedInstructions : nil
        let trimmedActionId = actionItemId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanActionItemId = (trimmedActionId?.isEmpty == false) ? trimmedActionId : nil

        // Flush any queued offline `.create` mutation first so backend reuses this ActionItem in place.
        if let cleanActionItemId,
           let pendingItem = actionItems.first(where: { $0.id == cleanActionItemId }),
           let pendingCreate = pendingMutations.first(where: { $0.itemId == pendingItem.id && $0.kind == .create }) {
            let flushRequest = accountSession.request(for: cloudSettings)
            if (try? await performAuthedCloudCall({ try await self.api.createAction(pendingItem) })) != nil,
               accountSession.accepts(flushRequest, in: cloudSettings) {
                pendingMutations.removeAll { $0.id == pendingCreate.id }
            }
            guard accountSession.accepts(flushRequest, in: cloudSettings) else {
                throw CancellationError()
            }
        }

        let rollbackRequest = accountSession.request(for: cloudSettings)
        let existingItem = cleanActionItemId.flatMap { targetId in
            actionItems.first(where: { $0.id == targetId })
        }
        let optimisticReportId = cleanActionItemId.map { Self.briefVideoReportId(for: $0) }
        let previousReport = optimisticReportId.flatMap { whitePaperReports[$0] }
        let appliedOptimisticReportId = (existingItem != nil) ? optimisticReportId : nil

        if let existingItem, let optimisticReportId {
            var optItem = existingItem
            optItem.videoStatus = .scripting
            optItem.videoProgress = 10
            optItem.videoMode = chosenMode
            optItem.error = nil
            if optItem.status == .failed { optItem.status = .pending }
            replaceItem(optItem)

            var optReport = previousReport ?? WhitePaperReport(
                id: optimisticReportId,
                userId: cloudSettings.userId,
                actionItemId: existingItem.id,
                query: trimmed,
                title: trimmed,
                style: chosenStyle,
                status: .completed,
                stageLabel: "Complete",
                progressPercent: 100
            )
            optReport.videoStatus = .scripting
            optReport.videoProgress = 10
            optReport.videoMode = chosenMode
            optReport.videoAspectRatio = chosenAspect
            optReport.videoBurnCaptions = chosenBurnCaptions
            optReport.videoStyle = chosenStyle
            optReport.videoThemeId = chosenTheme
            optReport.videoStage = "Researching & scripting \(chosenMode.shortName) video..."
            optReport.videoError = nil
            whitePaperReports[optimisticReportId] = optReport
        }

        do {
            let res = try await performAuthedCloudCall {
                try await self.api.startStandaloneVideo(
                    query: trimmed,
                    mode: chosenMode,
                    aspectRatio: chosenAspect,
                    narrationFormat: narrationFormat,
                    burnCaptions: chosenBurnCaptions,
                    style: chosenStyle,
                    visualTheme: chosenTheme,
                    actionItemId: cleanActionItemId,
                    instructions: effectiveInstructions
                )
            }
            if let optimisticReportId, res.report.id != optimisticReportId {
                whitePaperReports.removeValue(forKey: optimisticReportId)
            }
            replaceItem(res.item)
            applyBriefVideoReport(res.report, itemId: res.item.id)
            let updatedItem = actionItems.first(where: { $0.id == res.item.id }) ?? res.item
            MeekerHaptics.actionApproved()
            if res.report.isGeneratingVideo {
                showToast("Researching & rendering \(chosenMode.shortName) video (\(chosenAspect.shortName))...")
                startPollingVideo(reportId: res.report.id, itemId: res.item.id, isStandaloneBrief: true)
            } else if res.report.hasCompletedVideo {
                _ = try? await loadVideoThumbnailData(
                    reportId: res.report.id,
                    assetId: res.report.videoThumbnailAssetId,
                    forceRefresh: true
                )
                if preferences.enableCompletionNotifications {
                    MeekerNotificationManager.shared.notifyVideoReady(
                        title: res.report.videoTitle ?? res.report.title,
                        mode: res.report.videoMode ?? chosenMode,
                        durationLabel: res.report.formattedVideoDuration,
                        itemId: res.item.id,
                        reportId: res.report.id
                    )
                }
                showToast("Video ready!")
            }
            return (item: updatedItem, report: res.report)
        } catch {
            rollbackOptimisticStudioMutation(
                request: rollbackRequest,
                targetItemID: cleanActionItemId,
                reportID: appliedOptimisticReportId,
                previousReport: previousReport,
                previousItem: existingItem,
                emitWarningHaptic: true
            )
            throw error
        }
    }

    /// Surgically refines an existing Video Overview in-place or into a new gallery variant from voice/text instructions.
    @discardableResult
    func refineVideo(
        for item: ActionItem,
        reportId: String,
        instructions: String,
        mode: VideoProductionMode? = nil,
        aspectRatio: VideoAspectRatio? = nil,
        narrationFormat: VideoNarrationFormat? = nil,
        burnCaptions: Bool? = nil,
        style: ReportStyle? = nil,
        visualTheme: String? = nil,
        sourceVariantId: String? = nil,
        createNewVariant: Bool? = nil
    ) async throws -> WhitePaperReport {
        try requireSourceScope(item, reportId: reportId)
        let trimmed = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else {
            throw MeekerAPIError.httpError(400, "Enter at least 3 characters of refinement instructions.")
        }
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()

        let trimmedTheme = visualTheme?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTheme: String? = (trimmedTheme?.isEmpty == false) ? trimmedTheme : nil
        let isStandaloneBrief = Self.isStandaloneArtifactReportId(reportId, itemId: item.id)

        let rollbackRequest = accountSession.request(for: cloudSettings)
        let previousReport = whitePaperReports[reportId]
        let previousItem = actionItems.first(where: { $0.id == item.id })
        let targetIds = applyOptimisticVideoRefining(
            reportId: reportId,
            item: item,
            mode: mode,
            aspectRatio: aspectRatio,
            narrationFormat: narrationFormat,
            burnCaptions: burnCaptions,
            style: style,
            cleanTheme: cleanTheme,
            sourceVariantId: sourceVariantId,
            createNewVariant: createNewVariant
        )
        if var optItem = previousItem {
            optItem.videoStatus = .scripting
            optItem.videoProgress = 10
            if let mode { optItem.videoMode = mode }
            optItem.error = nil
            if optItem.status == .failed { optItem.status = .pending }
            replaceItem(optItem)
        }

        do {
            let updated = try await performAuthedCloudCall {
                try await self.api.refineWhitePaperVideo(
                    reportId: reportId,
                    instructions: trimmed,
                    mode: mode,
                    aspectRatio: aspectRatio,
                    narrationFormat: narrationFormat,
                    burnCaptions: burnCaptions,
                    style: style,
                    visualTheme: cleanTheme,
                    sourceVariantId: sourceVariantId,
                    createNewVariant: createNewVariant
                )
            }
            if createNewVariant == false {
                invalidateCachedVideoVariant(
                    reportId: reportId,
                    assetId: targetIds.targetAssetId,
                    thumbnailAssetId: targetIds.targetThumbAssetId
                )
                if updated.id != reportId {
                    invalidateCachedVideoVariant(
                        reportId: updated.id,
                        assetId: updated.videoAssetId,
                        thumbnailAssetId: updated.videoThumbnailAssetId
                    )
                }
            }
            if isStandaloneBrief {
                applyBriefVideoReport(updated, itemId: item.id)
            } else {
                applyFetchedWhitePaper(updated, itemId: item.id)
            }

            if updated.hasCompletedVideo {
                _ = try? await loadVideoThumbnailData(
                    reportId: updated.id,
                    assetId: updated.videoThumbnailAssetId,
                    forceRefresh: true
                )
                MeekerHaptics.actionApproved()
                if preferences.enableCompletionNotifications {
                    MeekerNotificationManager.shared.notifyVideoReady(
                        title: updated.videoTitle ?? updated.title,
                        mode: updated.videoMode ?? mode ?? .explainer,
                        durationLabel: updated.formattedVideoDuration,
                        itemId: item.id,
                        reportId: updated.id
                    )
                }
                showToast("Video ready!")
            } else if updated.videoStatus == .failed {
                MeekerHaptics.warning()
                showToast("Video refinement failed: \(updated.videoError ?? "Unknown error")")
            } else {
                MeekerHaptics.lightTap()
                showToast(createNewVariant == true ? "Creating new video variant..." : "Refining video...")
                startPollingVideo(reportId: updated.id, itemId: item.id, isStandaloneBrief: isStandaloneBrief)
            }
            return updated
        } catch {
            rollbackOptimisticStudioMutation(
                request: rollbackRequest,
                targetItemID: item.id,
                reportID: reportId,
                previousReport: previousReport,
                previousItem: previousItem,
                emitWarningHaptic: true
            )
            throw error
        }
    }

    @inline(never)
    private func applyOptimisticVideoRefining(
        reportId: String,
        item: ActionItem,
        mode: VideoProductionMode?,
        aspectRatio: VideoAspectRatio?,
        narrationFormat: VideoNarrationFormat?,
        burnCaptions: Bool?,
        style: ReportStyle?,
        cleanTheme: String?,
        sourceVariantId: String?,
        createNewVariant: Bool?
    ) -> (targetAssetId: String?, targetThumbAssetId: String?) {
        var optimistic = whitePaperReports[reportId]
            ?? wpCache.loadReport(reportId: reportId)
            ?? WhitePaperReport(
                id: reportId,
                userId: cloudSettings.userId,
                actionItemId: item.id,
                query: item.title,
                title: item.title,
                abstract: item.condensedAnswer ?? "",
                markdown: item.detailedAnswer ?? "",
                sources: item.sources ?? [],
                style: style ?? preferences.reportStyle,
                status: .completed,
                stageLabel: "Complete",
                progressPercent: 100
            )
        var targetAssetId: String? = optimistic.videoAssetId
        var targetThumbAssetId: String? = optimistic.videoThumbnailAssetId
        if let sourceVariantId,
           let matched = optimistic.resolvedVideoVariants.first(where: {
               $0.id == sourceVariantId || $0.assetId == sourceVariantId
           }) {
            targetAssetId = matched.assetId
            targetThumbAssetId = matched.thumbnailAssetId
        }
        optimistic.videoStatus = .scripting
        optimistic.videoProgress = 10
        optimistic.videoStage = createNewVariant == true
            ? "Creating new video variant..."
            : "Refining video..."
        if let mode { optimistic.videoMode = mode }
        if let aspectRatio { optimistic.videoAspectRatio = aspectRatio }
        if let narrationFormat { optimistic.videoNarrationFormat = narrationFormat }
        if let burnCaptions { optimistic.videoBurnCaptions = burnCaptions }
        if let style { optimistic.videoStyle = style }
        if let cleanTheme { optimistic.videoThemeId = cleanTheme }
        optimistic.videoError = nil
        whitePaperReports[reportId] = optimistic
        return (targetAssetId, targetThumbAssetId)
    }

    private static func isStandaloneArtifactReportId(_ reportId: String, itemId: String) -> Bool {
        reportId == briefVideoReportId(for: itemId)
            || reportId == briefInfographicReportId(for: itemId)
            || reportId == briefSlidesReportId(for: itemId)
            || reportId == briefSheetReportId(for: itemId)
            || reportId == briefTutorialReportId(for: itemId)
            || reportId == briefStudyDeckReportId(for: itemId)
            || reportId == briefExplainerReportId(for: itemId)
            || reportId.hasPrefix("wp_vid_")
            || reportId.hasPrefix("wp_info_")
            || reportId.hasPrefix("wp_tut_")
            || reportId.hasPrefix("wp_deck_")
            || reportId.hasPrefix("wp_exp_")
            || reportId.hasPrefix("info_")
            || reportId.hasPrefix("slides_")
            || reportId.hasPrefix("sheet_")
    }

    // MARK: - Bring Your Own Sources (BYOS)

    /// Ingests an external source (URL, YouTube video, PDF, photo, pasted text, or Markdown) into a
    /// new grounded Research `ActionItem` and `WhitePaperReport`.
    @discardableResult
    func ingestUserSource(
        kind: UserSourceKind? = nil,
        url: String? = nil,
        fileName: String? = nil,
        mimeType: String? = nil,
        dataBase64: String? = nil,
        text: String? = nil,
        title: String? = nil,
        instructions: String? = nil
    ) async throws -> (item: ActionItem, report: WhitePaperReport, source: UserSourceAttachment) {
        await ensureFirebaseAuthSession()
        do {
            let res = try await performAuthedCloudCall {
                try await self.api.ingestSource(
                    kind: kind,
                    url: url,
                    fileName: fileName,
                    mimeType: mimeType,
                    dataBase64: dataBase64,
                    text: text,
                    title: title,
                    instructions: instructions
                )
            }
            whitePaperReports[res.report.id] = res.report
            wpCache.saveReport(res.report)

            var syncedItem = res.item
            if syncedItem.whitePaperId == nil {
                syncedItem.whitePaperId = res.report.id
            }
            let srcCount = res.report.userSources?.count ?? 0
            if srcCount > 0 {
                syncedItem.userSourceCount = srcCount
            }
            replaceItem(syncedItem)
            lastActionsETag = nil
            syncLocalBriefingWithCurrentActions()
            persistAndReloadWidgets()
            MeekerHaptics.actionApproved()
            showToast("Imported \(res.source.kind.shortLabel): \(res.source.title)")
            return (item: syncedItem, report: res.report, source: res.source)
        } catch {
            MeekerHaptics.warning()
            throw error
        }
    }

    /// Attaches an external source (URL, YouTube, PDF, photo, text, or Markdown) to an existing report
    /// and synchronizes the linked `ActionItem`'s `userSourceCount`, `detailedAnswer`, and `sources`.
    @discardableResult
    func attachUserSource(
        to item: ActionItem,
        reportId: String,
        kind: UserSourceKind? = nil,
        url: String? = nil,
        fileName: String? = nil,
        mimeType: String? = nil,
        dataBase64: String? = nil,
        text: String? = nil,
        title: String? = nil
    ) async throws -> (report: WhitePaperReport, source: UserSourceAttachment) {
        await ensureFirebaseAuthSession()
        do {
            let res = try await performAuthedCloudCall {
                try await self.api.attachSourceToReport(
                    reportId: reportId,
                    kind: kind,
                    url: url,
                    fileName: fileName,
                    mimeType: mimeType,
                    dataBase64: dataBase64,
                    text: text,
                    title: title
                )
            }
            whitePaperReports[res.report.id] = res.report
            wpCache.saveReport(res.report)

            if var linked = actionItems.first(where: { $0.id == item.id }),
               linked.status != .dismissed, linked.status != .undone {
                let isStandaloneBrief = Self.isStandaloneArtifactReportId(res.report.id, itemId: item.id)
                if !isStandaloneBrief, linked.whitePaperId == nil {
                    linked.whitePaperId = res.report.id
                }
                linked.applyArtifactMetadata(from: res.report, isStandaloneBrief: isStandaloneBrief)
                linked.userSourceCount = res.report.userSources?.isEmpty == false ? res.report.userSources?.count : nil
                if !res.report.abstract.isEmpty, (linked.condensedAnswer?.isEmpty ?? true) {
                    linked.condensedAnswer = res.report.abstract
                }
                if !res.report.markdown.isEmpty {
                    linked.detailedAnswer = res.report.markdown
                }
                if !res.report.sources.isEmpty {
                    linked.sources = res.report.sources
                }
                if res.report.wordCount > 0 {
                    linked.whitePaperWordCount = res.report.wordCount
                }
                linked.updatedAt = res.report.updatedAt
                replaceItem(linked)
            }
            lastActionsETag = nil
            persistAndReloadWidgets()
            MeekerHaptics.actionApproved()
            showToast("Attached \(res.source.kind.shortLabel) to report")
            return (report: res.report, source: res.source)
        } catch {
            MeekerHaptics.warning()
            throw error
        }
    }

    /// Removes an attached user source from a report and updates the linked `ActionItem`.
    func deleteUserSource(for item: ActionItem, reportId: String, sourceId: String) async {
        await ensureFirebaseAuthSession()
        do {
            let updated = try await performAuthedCloudCall {
                try await self.api.deleteSourceFromReport(reportId: reportId, sourceId: sourceId)
            }
            whitePaperReports[updated.id] = updated
            wpCache.saveReport(updated)

            if var linked = actionItems.first(where: { $0.id == item.id }),
               linked.status != .dismissed, linked.status != .undone {
                let isStandaloneBrief = Self.isStandaloneArtifactReportId(updated.id, itemId: item.id)
                linked.applyArtifactMetadata(from: updated, isStandaloneBrief: isStandaloneBrief)
                linked.userSourceCount = updated.userSources?.isEmpty == false ? updated.userSources?.count : nil
                if !updated.markdown.isEmpty {
                    linked.detailedAnswer = updated.markdown
                }
                if updated.wordCount > 0 {
                    linked.whitePaperWordCount = updated.wordCount
                }
                linked.updatedAt = updated.updatedAt
                replaceItem(linked)
            }
            lastActionsETag = nil
            persistAndReloadWidgets()
            MeekerHaptics.lightTap()
            showToast("Removed source")
        } catch {
            MeekerHaptics.warning()
            showToast("Could not remove source: \(error.localizedDescription)")
        }
    }

    /// Deletes a specific video gallery variant from Cloud Run, purges ONLY that variant's cached `.mp4` and `.jpg` files,
    /// updates `whitePaperReports` and the linked `ActionItem`, and persists via `SharedStore`.
    func deleteVideoVariant(for item: ActionItem, reportId: String, variantId: String) async {
        let existingReport = whitePaperReports[reportId] ?? wpCache.loadReport(reportId: reportId)
        let matchedVariant = existingReport?.resolvedVideoVariants
            .first(where: { $0.id == variantId || $0.assetId == variantId })
        let deletedAssetId = matchedVariant?.assetId ?? variantId
        let deletedThumbAssetId = matchedVariant?.thumbnailAssetId

        await ensureFirebaseAuthSession()
        do {
            let updated = try await performAuthedCloudCall {
                try await self.api.deleteVideoVariant(reportId: reportId, variantId: variantId)
            }
            invalidateCachedVideoVariant(
                reportId: reportId,
                assetId: deletedAssetId,
                thumbnailAssetId: deletedThumbAssetId
            )

            whitePaperReports[reportId] = updated
            wpCache.saveReport(updated)

            let remainingVariants = updated.resolvedVideoVariants
            let nextThumbKey = (updated.videoThumbnailAssetId ?? updated.videoAssetId)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let nextThumbKey, !nextThumbKey.isEmpty {
                let cacheKey = Self.videoCacheKey(reportId: reportId, assetId: nextThumbKey)
                if let existingBytes = videoThumbnailCache[cacheKey], !existingBytes.isEmpty {
                    setVideoThumbnailCacheEntries(existingBytes, forKeys: [cacheKey, reportId])
                } else {
                    removeVideoThumbnailCacheEntry(forKey: reportId)
                }
            } else if remainingVariants.isEmpty {
                removeVideoThumbnailCacheEntry(forKey: reportId)
                try? FileManager.default.removeItem(at: videoMediaDiskURL(for: reportId, assetId: nil))
                try? FileManager.default.removeItem(at: videoThumbnailDiskURL(for: reportId, assetId: nil))
            }

            if var linked = actionItems.first(where: { $0.id == item.id }),
               linked.status != .dismissed, linked.status != .undone {
                let isStandaloneBrief = reportId == Self.briefVideoReportId(for: item.id)
                    || reportId.hasPrefix("wp_vid_")
                linked.applyArtifactMetadata(from: updated, isStandaloneBrief: isStandaloneBrief)
                linked.videoVariantCount = remainingVariants.isEmpty ? nil : remainingVariants.count
                linked.videoStatus = updated.videoStatus
                linked.videoProgress = updated.videoProgress
                linked.videoMode = updated.videoMode
                linked.videoDurationSeconds = updated.videoDurationSeconds
                linked.videoDriveUrl = updated.videoDriveUrl
                linked.updatedAt = updated.updatedAt
                replaceItem(linked)
            }

            persistAndReloadWidgets()
            MeekerHaptics.lightTap()
            showToast("Removed video variant")
        } catch {
            MeekerHaptics.warning()
            showToast("Could not remove video variant: \(error.localizedDescription)")
        }
    }

    func deleteArtifact(
        for item: ActionItem,
        reportId: String,
        kind: PeerArtifactKind,
        variantId: String
    ) async {
        switch kind {
        case .video:
            await deleteVideoVariant(for: item, reportId: reportId, variantId: variantId)
            return
        case .infographic:
            await deleteInfographicVariant(for: item, reportId: reportId, variantId: variantId)
            return
        default:
            break
        }

        await ensureFirebaseAuthSession()
        do {
            let updated = try await performAuthedCloudCall {
                try await self.api.deleteArtifact(reportId: reportId, kind: kind, variantId: variantId)
            }

            if kind == .audio {
                let audioPlayerId = "full-audio-\(reportId)"
                if AudioBriefPlayer.shared.activeItemId == audioPlayerId {
                    AudioBriefPlayer.shared.stop()
                }
            }

            whitePaperReports[reportId] = updated
            wpCache.saveReport(updated)

            if var linked = actionItems.first(where: { $0.id == item.id }),
               linked.status != .dismissed, linked.status != .undone {
                let isStandaloneBrief = reportId.hasPrefix("wp_tut_")
                    || reportId.hasPrefix("wp_deck_")
                    || reportId.hasPrefix("wp_ps_")
                    || reportId.hasPrefix("wp_vid_")
                    || reportId.hasPrefix("wp_info_")
                    || reportId.hasPrefix("wp_slides_")
                    || reportId.hasPrefix("wp_sheet_")
                linked.applyArtifactMetadata(from: updated, isStandaloneBrief: isStandaloneBrief)
                switch kind {
                case .tutorial:
                    let count = updated.tutorialVariants?.count ?? 0
                    linked.tutorialCount = count == 0 ? nil : count
                    linked.tutorialStatus = updated.tutorialStatus
                    linked.tutorialProgress = updated.tutorialProgress
                    linked.tutorialProblemCount = updated.tutorialProblemCount
                    linked.tutorialDriveUrl = updated.tutorialDriveUrl
                case .studyDeck:
                    let count = updated.studyDeckVariants?.count ?? 0
                    linked.studyDeckCount = count == 0 ? nil : count
                    linked.studyDeckStatus = updated.studyDeckStatus
                    linked.studyDeckProgress = updated.studyDeckProgress
                    linked.studyDeckCardCount = updated.studyDeckCardCount
                    linked.studyDeckDueCount = updated.studyDeckDueCount
                case .interactiveExplainer:
                    let count = updated.explainerVariants?.count ?? 0
                    linked.explainerCount = count == 0 ? nil : count
                    linked.explainerStatus = updated.explainerStatus
                    linked.explainerProgress = updated.explainerProgress
                    linked.explainerControlCount = updated.explainerControlCount
                    linked.explainerVisualCount = updated.explainerVisualCount
                case .knowledgeMap:
                    let count = updated.knowledgeMapVariants?.count ?? 0
                    linked.knowledgeMapCount = count == 0 ? nil : count
                    linked.knowledgeMapStatus = updated.knowledgeMapStatus
                    linked.knowledgeMapProgress = updated.knowledgeMapProgress
                    linked.knowledgeMapNodeCount = updated.knowledgeMapNodeCount
                case .practiceExam:
                    let count = updated.practiceExamVariants?.count ?? 0
                    linked.practiceExamCount = count == 0 ? nil : count
                    linked.practiceExamStatus = updated.practiceExamStatus
                    linked.practiceExamProgress = updated.practiceExamProgress
                    linked.practiceExamQuestionCount = updated.practiceExamQuestionCount
                case .decisionMatrix:
                    let count = updated.decisionMatrixVariants?.count ?? 0
                    linked.decisionMatrixCount = count == 0 ? nil : count
                    linked.decisionMatrixStatus = updated.decisionMatrixStatus
                    linked.decisionMatrixProgress = updated.decisionMatrixProgress
                    linked.decisionMatrixOptionCount = updated.decisionMatrixOptionCount
                case .parallaxStory:
                    let count = updated.parallaxStoryVariants?.count ?? 0
                    linked.parallaxStoryCount = count == 0 ? nil : count
                    linked.parallaxStoryStatus = updated.parallaxStoryStatus
                case .slides:
                    let count = updated.slidesVariants?.count ?? 0
                    linked.slidesVariantCount = count == 0 ? nil : count
                    linked.googleSlidesUrl = updated.googleSlidesUrl
                    linked.googleSlidesStatus = updated.googleSlidesStatus
                    linked.googleSlidesProgress = updated.googleSlidesProgress
                    linked.googleSlidesCount = updated.googleSlidesCount
                case .googleDoc:
                    let count = updated.googleDocVariants?.count ?? 0
                    linked.googleDocVariantCount = count == 0 ? nil : count
                    linked.googleDocUrl = updated.googleDocUrl
                case .googleSheet:
                    linked.googleSheetUrl = updated.googleSheetUrl
                    linked.googleSheetStatus = updated.googleSheetStatus
                    linked.googleSheetProgress = updated.googleSheetProgress
                    linked.googleSheetTabCount = updated.googleSheetTabCount
                case .audio:
                    linked.fullAudioStatus = updated.fullAudioStatus
                    linked.fullAudioProgress = updated.fullAudioProgress
                    linked.fullAudioDurationSeconds = updated.fullAudioDurationSeconds
                    linked.fullAudioFormat = updated.fullAudioFormat
                case .whitePaper:
                    linked.whitePaperWordCount = updated.wordCount
                case .video, .infographic:
                    break
                }
                linked.updatedAt = updated.updatedAt
                replaceItem(linked)
            }

            persistAndReloadWidgets()
            MeekerHaptics.lightTap()
            showToast("Deleted \(kind.displayName)")
        } catch {
            MeekerHaptics.warning()
            showToast("Could not delete \(kind.displayName): \(error.localizedDescription)")
        }
    }

    private func startPollingVideo(reportId: String, itemId: String, isStandaloneBrief: Bool) {
        registerPollTask(channel: .video, targetId: reportId) { [weak self] token, bgKey in
            guard let self else { return }
            // Poll for up to 15 minutes (adaptive: 15s when SSE live, 3s fallback) to accommodate Veo 3.1 Cinematic renders.
            let deadline = Date().addingTimeInterval(900)
            var lastETag: String?
            while Date() < deadline {
                if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                try? await Task.sleep(for: self.adaptivePollInterval(fast: .seconds(3)))
                if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                do {
                    guard let remote = try await self.pollWhitePaperReportIfModified(reportId: reportId, lastETag: &lastETag) else {
                        continue
                    }
                    if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                    if isStandaloneBrief {
                        self.applyBriefVideoReport(remote, itemId: itemId)
                    } else {
                        self.applyFetchedWhitePaper(remote, itemId: itemId)
                    }
                    if remote.hasCompletedVideo {
                        _ = try? await self.loadVideoThumbnailData(
                            reportId: remote.id,
                            assetId: remote.videoThumbnailAssetId,
                            forceRefresh: true
                        )
                        MeekerHaptics.actionApproved()
                        if self.preferences.enableCompletionNotifications {
                            MeekerNotificationManager.shared.notifyVideoReady(
                                title: remote.videoTitle ?? remote.title,
                                mode: remote.videoMode ?? .explainer,
                                durationLabel: remote.formattedVideoDuration,
                                itemId: itemId,
                                reportId: remote.id
                            )
                        }
                        self.showToast("Video ready!")
                        return
                    }
                    if remote.videoStatus == .failed {
                        MeekerHaptics.warning()
                        MeekerNotificationManager.shared.notifyJobFailed(
                            title: "Video Failed",
                            detail: "\(remote.title): \(remote.videoError ?? "Could not generate video.")",
                            itemId: itemId,
                            enabled: self.preferences.enableCompletionNotifications
                        )
                        self.showToast("Video failed: \(remote.videoError ?? "Unknown error")")
                        return
                    }
                } catch {
                    // Keep polling through transient network hiccups
                }
            }
        }
    }

    // MARK: - 2.5D Parallax Story Studio (v2.7.0)

    @inline(never)
    private func reportHasParallaxStoryActivity(id: String) -> Bool {
        guard let candidate = memoryReportLookup(id: id) else { return false }
        return candidate.hasParallaxStory
            || candidate.isParallaxStoryRunning
            || candidate.parallaxStoryStatus == WhitePaperParallaxStoryStatus.failed.rawValue
    }

    @inline(never)
    private func reportIsParallaxStoryRunning(id: String) -> Bool {
        guard let candidate = memoryReportLookup(id: id) else { return false }
        return candidate.isParallaxStoryRunning
    }

    @inline(never)
    private func hasRunningReportJob(id: String) -> Bool {
        guard let report = whitePaperReports[id] else { return false }
        return report.status.isInProgress
            || report.isWhitePaperVariantRunning
            || report.isEnrichingResearch
            || report.isGeneratingGoogleSlides
            || report.isGeneratingGoogleSheet
            || report.isGeneratingInfographic
            || report.isGeneratingVideo
            || report.isParallaxStoryRunning
            || report.isTutorialRunning
            || report.isStudyDeckRunning
            || report.isInteractiveExplainerRunning
            || report.isKnowledgeMapRunning
            || report.isPracticeExamRunning
            || report.isDecisionMatrixRunning
            || report.isGeneratingFullAudio
    }

    /// True if any background research, white paper, or Studio job (including 2.5D Parallax Story,
    /// White Paper variant authoring, or Web Research enrichment) is active.
    /// Uses single-report `@inline(never)` leaf helpers to avoid arm64 stack bloat.
    var hasAnyActiveResearchJob: Bool {
        if actionItems.contains(where: { $0.status != .dismissed && $0.status != .undone && $0.isAnyBackgroundJobActive }) {
            return true
        }
        for reportId in whitePaperReports.keys {
            if hasRunningReportJob(id: reportId) {
                return true
            }
        }
        return !pollTasks.isEmpty
    }

    @inline(never)
    private func resolveParallaxStoryReportId(for item: ActionItem) -> String? {
        let sanitizedItemId = item.id.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        let primaryId = item.whitePaperId ?? "wp_\(sanitizedItemId)"
        let briefVidId = Self.briefVideoReportId(for: item.id)
        let briefInfoId = Self.briefInfographicReportId(for: item.id)
        let briefSlidesId = Self.briefSlidesReportId(for: item.id)

        if reportHasParallaxStoryActivity(id: primaryId) { return primaryId }
        if reportHasParallaxStoryActivity(id: briefVidId) { return briefVidId }
        if reportHasParallaxStoryActivity(id: briefInfoId) { return briefInfoId }
        if reportHasParallaxStoryActivity(id: briefSlidesId) { return briefSlidesId }
        if reportIsCompleted(id: primaryId) { return primaryId }
        if reportExistsInMemory(id: primaryId) { return primaryId }
        if reportExistsInMemory(id: briefVidId) { return briefVidId }
        if reportExistsInMemory(id: briefInfoId) { return briefInfoId }
        if reportExistsInMemory(id: briefSlidesId) { return briefSlidesId }
        return nil
    }

    /// Pure read-only lookup for SwiftUI views (never mutates `@Observable` state or hits disk in `View.body`).
    /// Resolves the target report ID via single-report `@inline(never)` Bool leaf helpers so at most
    /// one `WhitePaperReport?` ever lives on the stack frame.
    @inline(never)
    func parallaxStoryReport(for item: ActionItem) -> WhitePaperReport? {
        guard let reportId = resolveParallaxStoryReportId(for: item) else { return nil }
        return memoryReportLookup(id: reportId)
    }

    @inline(never)
    private func resolveActionItemId(for report: WhitePaperReport) -> String? {
        if !report.actionItemId.isEmpty,
           actionItems.contains(where: { $0.id == report.actionItemId }) {
            return report.actionItemId
        }
        return actionItems.first { item in
            item.whitePaperId == report.id
                || Self.briefVideoReportId(for: item.id) == report.id
                || Self.briefInfographicReportId(for: item.id) == report.id
                || Self.briefSlidesReportId(for: item.id) == report.id
                || Self.briefSheetReportId(for: item.id) == report.id
        }?.id
    }

    @inline(never)
    private func applyParallaxStoryReport(_ report: WhitePaperReport, itemId: String?, isStandaloneBrief: Bool) {
        whitePaperReports[report.id] = report
        wpCache.saveReport(report)
        let targetItemId = itemId ?? resolveActionItemId(for: report)
        guard let targetItemId,
              var linked = actionItems.first(where: { $0.id == targetItemId }),
              linked.status != .dismissed, linked.status != .undone else {
            return
        }
        linked.applyArtifactMetadata(from: report, isStandaloneBrief: isStandaloneBrief)
        linked.updatedAt = report.updatedAt
        replaceItem(linked)
        persistAndReloadWidgets()
    }

    private struct ParallaxStoryOptimisticBackup {
        let status: String?
        let progress: Int?
        let stage: String?
        let themeId: String?
        let error: String?
    }

    @inline(never)
    private func applyOptimisticParallaxStoryState(
        reportId: String,
        visualThemeId: String?
    ) -> (backup: ParallaxStoryOptimisticBackup?, matchedItemId: String?) {
        let matchedItemId: String?
        if let existing = whitePaperReports[reportId] {
            matchedItemId = resolveActionItemId(for: existing)
            let backup = ParallaxStoryOptimisticBackup(
                status: existing.parallaxStoryStatus,
                progress: existing.parallaxStoryProgress,
                stage: existing.parallaxStoryStage,
                themeId: existing.parallaxStoryThemeId,
                error: existing.parallaxStoryError
            )
            var optimistic = existing
            optimistic.parallaxStoryStatus = WhitePaperParallaxStoryStatus.queued.rawValue
            optimistic.parallaxStoryProgress = 5
            let themeName = visualThemeId.flatMap { VisualThemePreset.find($0)?.shortName }
            optimistic.parallaxStoryStage = themeName.map {
                "Queueing \($0) 2.5D parallax story..."
            } ?? "Queueing 2.5D parallax story..."
            if let themeId = visualThemeId?.trimmingCharacters(in: .whitespacesAndNewlines), !themeId.isEmpty {
                optimistic.parallaxStoryThemeId = themeId
            }
            optimistic.parallaxStoryError = nil
            whitePaperReports[reportId] = optimistic
            return (backup, matchedItemId)
        }
        let fallbackItemId = actionItems.first(where: {
            $0.whitePaperId == reportId
                || Self.briefVideoReportId(for: $0.id) == reportId
                || Self.briefInfographicReportId(for: $0.id) == reportId
                || Self.briefSlidesReportId(for: $0.id) == reportId
        })?.id
        return (nil, fallbackItemId)
    }

    @inline(never)
    private func restoreOptimisticParallaxStoryState(
        reportId: String,
        backup: ParallaxStoryOptimisticBackup
    ) {
        guard var current = whitePaperReports[reportId] else { return }
        current.parallaxStoryStatus = backup.status
        current.parallaxStoryProgress = backup.progress
        current.parallaxStoryStage = backup.stage
        current.parallaxStoryThemeId = backup.themeId
        current.parallaxStoryError = backup.error
        whitePaperReports[reportId] = current
    }

    @inline(never)
    private func finalizeParallaxStoryGenerateResponse(
        _ response: ParallaxStoryGenerateResponse,
        matchedItemId: String?,
        isStandaloneBrief: Bool
    ) {
        let resolvedItemId = matchedItemId ?? resolveActionItemId(for: response.report)
        let resolvedStandalone = resolvedItemId.map {
            Self.isStandaloneArtifactReportId(response.report.id, itemId: $0)
        } ?? isStandaloneBrief

        applyParallaxStoryReport(response.report, itemId: resolvedItemId, isStandaloneBrief: resolvedStandalone)

        let parsedResponseStatus = WhitePaperParallaxStoryStatus(rawValue: response.status)
        if response.report.isParallaxStoryRunning || parsedResponseStatus?.isActive == true {
            MeekerHaptics.lightTap()
            showToast("Building 2.5D Parallax Story — rendering depth planes...")
            startPollingParallaxStory(
                reportId: response.report.id,
                itemId: resolvedItemId,
                isStandaloneBrief: resolvedStandalone
            )
        } else if response.cached == true || response.report.hasParallaxStory {
            MeekerHaptics.actionApproved()
            showToast("2.5D Parallax Story ready!")
        } else if response.report.parallaxStoryStatus == WhitePaperParallaxStoryStatus.failed.rawValue {
            MeekerHaptics.warning()
            showToast("2.5D Story failed: \(response.report.parallaxStoryError ?? "Unknown error")")
        }
    }

    /// Queues (or switches to a cached variant of) a 2.5D Parallax Story for the given report,
    /// mirrors updated metadata onto the linked `ActionItem`, and activates background polling.
    func generateParallaxStory(
        for reportId: String,
        style: String? = nil,
        visualThemeId: String? = nil,
        forceRegenerate: Bool = false
    ) async {
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()

        let rollbackRequest = accountSession.request(for: cloudSettings)
        let optimisticSetup = applyOptimisticParallaxStoryState(reportId: reportId, visualThemeId: visualThemeId)
        let matchedItemId = optimisticSetup.matchedItemId
        let isStandaloneBrief = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false
        let previousItemID: String?
        let previousItemStatus: String?
        if let matchedItemId, let idx = actionItems.firstIndex(where: { $0.id == matchedItemId }) {
            previousItemID = matchedItemId
            previousItemStatus = actionItems[idx].parallaxStoryStatus
            if optimisticSetup.backup != nil {
                var optItem = actionItems[idx]
                optItem.parallaxStoryStatus = WhitePaperParallaxStoryStatus.queued.rawValue
                replaceItem(optItem)
            }
        } else {
            previousItemID = nil
            previousItemStatus = nil
        }

        do {
            let response = try await performAuthedCloudCall {
                try await self.api.generateParallaxStory(
                    reportId: reportId,
                    style: style,
                    visualThemeId: visualThemeId,
                    forceRegenerate: forceRegenerate
                )
            }
            finalizeParallaxStoryGenerateResponse(
                response,
                matchedItemId: matchedItemId,
                isStandaloneBrief: isStandaloneBrief
            )
        } catch {
            rollbackOptimisticStudioMutation(
                request: rollbackRequest,
                previousItemID: previousItemID,
                targetItemID: matchedItemId,
                emitWarningHaptic: true,
                toastMessage: "Could not start 2.5D Story: \(error.localizedDescription)"
            ) {
                if let backup = optimisticSetup.backup {
                    self.restoreOptimisticParallaxStoryState(reportId: reportId, backup: backup)
                    if let matchedItemId, var reverted = self.actionItems.first(where: { $0.id == matchedItemId }) {
                        reverted.parallaxStoryStatus = previousItemStatus
                        self.replaceItem(reverted)
                    }
                }
            }
        }
    }

    private func startPollingParallaxStory(reportId: String, itemId: String?, isStandaloneBrief: Bool) {
        registerPollTask(channel: .parallaxStory, targetId: reportId) { [weak self] token, bgKey in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(1800)
            var lastETag: String?
            while Date() < deadline {
                if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                try? await Task.sleep(for: self.adaptivePollInterval(fast: .seconds(3)))
                if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                do {
                    guard let remote = try await self.pollWhitePaperReportIfModified(reportId: reportId, lastETag: &lastETag) else {
                        continue
                    }
                    if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                    if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                    self.applyParallaxStoryReport(remote, itemId: itemId, isStandaloneBrief: isStandaloneBrief)

                    if remote.parallaxStoryStatus == WhitePaperParallaxStoryStatus.completed.rawValue
                        && !remote.isParallaxStoryRunning {
                        MeekerHaptics.actionApproved()
                        self.showToast("2.5D Parallax Story ready!")
                        return
                    }
                    if remote.parallaxStoryStatus == WhitePaperParallaxStoryStatus.failed.rawValue {
                        MeekerHaptics.warning()
                        if let itemId {
                            MeekerNotificationManager.shared.notifyJobFailed(
                                title: "2.5D Story Failed",
                                detail: "\(remote.title): \(remote.parallaxStoryError ?? "Could not generate 2.5D parallax story.")",
                                itemId: itemId,
                                enabled: self.preferences.enableCompletionNotifications
                            )
                        }
                        self.showToast("2.5D Story failed: \(remote.parallaxStoryError ?? "Unknown error")")
                        return
                    }
                    if !remote.isParallaxStoryRunning && remote.hasParallaxStory {
                        return
                    }
                } catch {
                    // Keep polling through transient network hiccups
                }
            }
        }
    }

    /// Loads and caches a 2.5D Parallax Story layer thumbnail as a downsampled `UIImage` via `DecodedImageCache`.
    func loadParallaxStoryThumbnail(reportId: String, assetId: String) async -> UIImage? {
        let trimmedAssetId = assetId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAssetId.isEmpty else { return nil }
        let sessionGen = accountSession.generation
        let cacheKey = "\(reportId)::\(trimmedAssetId)"
        let maxPx = ThumbnailDecodePolicy.parallaxCardMaxPixelDimension
        if let cached = parallaxStoryThumbnailCache.data(forKey: cacheKey), !cached.isEmpty {
            return await DecodedImageCache.shared.image(
                namespace: "parallax-thumb",
                id: cacheKey,
                data: cached,
                maxPixelDimension: maxPx
            )
        }
        await ensureFirebaseAuthSession()
        do {
            let data = try await performAuthedCloudCall {
                try await self.api.downloadParallaxStoryLayer(reportId: reportId, assetId: trimmedAssetId)
            }
            guard !data.isEmpty, accountSession.generation == sessionGen else { return nil }
            guard let image = await DecodedImageCache.shared.image(
                namespace: "parallax-thumb",
                id: cacheKey,
                data: data,
                maxPixelDimension: maxPx
            ) else {
                return nil
            }
            guard accountSession.generation == sessionGen else { return nil }
            parallaxStoryThumbnailCache.setData(data, forKey: cacheKey)
            return image
        } catch {
            return nil
        }
    }

    /// Prepares (or reuses from `ParallaxStoryCache.shared`) an offline-capable local bundle
    /// (`index.html` + `layers/*`) for 120 Hz `WKWebView.loadFileURL` playback.
    func prepareLocalParallaxStoryBundle(
        reportId: String,
        variant: ParallaxStoryVariant
    ) async throws -> (indexURL: URL, bundleDir: URL) {
        struct LayerDescriptor: Sendable {
            let assetId: String
            let fileName: String
        }
        struct DownloadedLayer: Sendable {
            let fileName: String
            let data: Data
        }

        var layerSpecs: [LayerDescriptor] = []
        var seenFileNames = Set<String>()
        for scene in variant.scenes {
            let sceneId = scene.sceneAssetId.trimmingCharacters(in: .whitespacesAndNewlines)
            if !sceneId.isEmpty {
                let fileName = "\(sceneId).jpg"
                if seenFileNames.insert(fileName).inserted {
                    layerSpecs.append(LayerDescriptor(assetId: sceneId, fileName: fileName))
                }
            }
            if let mid = scene.midAssetId?.trimmingCharacters(in: .whitespacesAndNewlines), !mid.isEmpty {
                let fileName = "\(mid).png"
                if seenFileNames.insert(fileName).inserted {
                    layerSpecs.append(LayerDescriptor(assetId: mid, fileName: fileName))
                }
            }
            if let near = scene.nearAssetId?.trimmingCharacters(in: .whitespacesAndNewlines), !near.isEmpty {
                let fileName = "\(near).png"
                if seenFileNames.insert(fileName).inserted {
                    layerSpecs.append(LayerDescriptor(assetId: near, fileName: fileName))
                }
            }
        }

        let expectedFileNames = layerSpecs.map(\.fileName)
        let bundleDir = ParallaxStoryCache.shared.parallaxStoryDirectory(reportId: reportId, variantId: variant.id)
        if let cachedIndexURL = ParallaxStoryCache.shared.cachedParallaxStoryIndexURL(
            reportId: reportId,
            variantId: variant.id,
            expectedLayerFiles: expectedFileNames
        ) {
            return (indexURL: cachedIndexURL, bundleDir: bundleDir)
        }

        await ensureFirebaseAuthSession()
        let htmlData = try await performAuthedCloudCall {
            try await self.api.downloadParallaxStoryHTML(
                reportId: reportId,
                variantId: variant.id,
                localAssets: true
            )
        }

        let downloadedLayers: [DownloadedLayer] = try await performAuthedCloudCall {
            let apiClient = self.api
            let maxConcurrent = 4
            return try await withThrowingTaskGroup(of: DownloadedLayer.self) { group in
                var nextIdx = 0
                let initialBatch = min(maxConcurrent, layerSpecs.count)
                while nextIdx < initialBatch {
                    let spec = layerSpecs[nextIdx]
                    nextIdx += 1
                    group.addTask {
                        let data = try await apiClient.downloadParallaxStoryLayer(
                            reportId: reportId,
                            assetId: spec.assetId
                        )
                        return DownloadedLayer(fileName: spec.fileName, data: data)
                    }
                }
                var collected: [DownloadedLayer] = []
                collected.reserveCapacity(layerSpecs.count)
                for try await entry in group {
                    collected.append(entry)
                    if nextIdx < layerSpecs.count {
                        let spec = layerSpecs[nextIdx]
                        nextIdx += 1
                        group.addTask {
                            let data = try await apiClient.downloadParallaxStoryLayer(
                                reportId: reportId,
                                assetId: spec.assetId
                            )
                            return DownloadedLayer(fileName: spec.fileName, data: data)
                        }
                    }
                }
                return collected
            }
        }

        let variantId = variant.id
        let indexURL = try await Task.detached(priority: .userInitiated) {
            try ParallaxStoryCache.shared.writeParallaxStoryBundle(
                reportId: reportId,
                variantId: variantId,
                htmlData: htmlData,
                layers: downloadedLayers.map { (fileName: $0.fileName, data: $0.data) }
            )
        }.value

        return (indexURL: indexURL, bundleDir: bundleDir)
    }

    // MARK: - Tutorial Studio (AlexTutor-Grade Multimodal Step-by-Step Guides)

    nonisolated static func briefTutorialReportId(for actionItemId: String) -> String {
        let safe = actionItemId.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "", options: .regularExpression)
        return String("wp_tut_\(safe.isEmpty ? "item" : safe)".prefix(64))
    }

    @inline(never)
    private func reportIsTutorialRunning(id: String) -> Bool {
        guard let report = whitePaperReports[id] else { return false }
        return report.isTutorialRunning
    }

    @inline(never)
    private func applyTutorialReport(_ report: WhitePaperReport, itemId: String?, isStandaloneBrief: Bool) {
        whitePaperReports[report.id] = report
        wpCache.saveReport(report)
        let targetItemId = itemId ?? actionItem(forReportId: report.id, fallbackActionItemId: report.actionItemId)?.id
        guard let targetItemId,
              let idx = actionItems.firstIndex(where: { $0.id == targetItemId }) else {
            return
        }
        var updated = actionItems[idx]
        updated.applyArtifactMetadata(from: report, isStandaloneBrief: isStandaloneBrief)
        replaceItem(updated)
    }

    func generateTutorial(
        for reportId: String,
        style: String? = nil,
        visualThemeId: String? = nil,
        learnerName: String? = nil,
        subject: TutorialSubject? = nil,
        coachingMode: TutorialCoachingMode? = nil,
        instructions: String? = nil,
        forceRegenerate: Bool = false
    ) async {
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()

        let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
        let isStandaloneBrief = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false

        if var existing = whitePaperReports[reportId] {
            existing.tutorialStatus = WhitePaperTutorialStatus.queued.rawValue
            existing.tutorialProgress = 5
            existing.tutorialStage = (learnerName?.isEmpty == false)
                ? "Preparing step-by-step tutorial for \(learnerName!)..."
                : "Preparing step-by-step tutorial..."
            existing.tutorialError = nil
            whitePaperReports[reportId] = existing
        }
        if let matchedItemId, let idx = actionItems.firstIndex(where: { $0.id == matchedItemId }) {
            var optItem = actionItems[idx]
            optItem.tutorialStatus = WhitePaperTutorialStatus.queued.rawValue
            optItem.tutorialProgress = 5
            replaceItem(optItem)
        }

        do {
            let response = try await performAuthedCloudCall {
                try await self.api.generateTutorial(
                    reportId: reportId,
                    style: style,
                    visualThemeId: visualThemeId,
                    learnerName: learnerName,
                    subject: subject,
                    coachingMode: coachingMode,
                    instructions: instructions,
                    forceRegenerate: forceRegenerate
                )
            }
            applyTutorialReport(response.report, itemId: matchedItemId, isStandaloneBrief: isStandaloneBrief)
            if response.report.isTutorialRunning {
                startPollingTutorial(reportId: response.report.id, itemId: matchedItemId, isStandaloneBrief: isStandaloneBrief)
                showToast("Building step-by-step Tutorial Guide...")
            } else if response.report.hasTutorial {
                MeekerHaptics.actionApproved()
                showToast("Tutorial Guide ready!")
            } else if response.report.tutorialStatus == WhitePaperTutorialStatus.failed.rawValue {
                MeekerHaptics.warning()
                showToast("Tutorial failed: \(response.report.tutorialError ?? "Unknown error")")
            }
        } catch {
            MeekerHaptics.warning()
            showToast("Could not start Tutorial: \(error.localizedDescription)")
        }
    }

    private func startPollingTutorial(reportId: String, itemId: String?, isStandaloneBrief: Bool) {
        registerPollTask(channel: .tutorial, targetId: reportId) { [weak self] token, bgKey in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(1800)
            var lastETag: String?
            while Date() < deadline {
                if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                try? await Task.sleep(for: self.adaptivePollInterval(fast: .seconds(3)))
                if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                do {
                    guard let remote = try await self.pollWhitePaperReportIfModified(reportId: reportId, lastETag: &lastETag) else {
                        continue
                    }
                    if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                    if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                    self.applyTutorialReport(remote, itemId: itemId, isStandaloneBrief: isStandaloneBrief)

                    if remote.tutorialStatus == WhitePaperTutorialStatus.completed.rawValue && !remote.isTutorialRunning {
                        MeekerHaptics.actionApproved()
                        self.showToast("Tutorial Guide ready!")
                        return
                    }
                    if remote.tutorialStatus == WhitePaperTutorialStatus.failed.rawValue {
                        MeekerHaptics.warning()
                        if let itemId {
                            MeekerNotificationManager.shared.notifyJobFailed(
                                title: "Tutorial Failed",
                                detail: "\(remote.title): \(remote.tutorialError ?? "Could not generate tutorial.")",
                                itemId: itemId,
                                enabled: self.preferences.enableCompletionNotifications
                            )
                        }
                        self.showToast("Tutorial failed: \(remote.tutorialError ?? "Unknown error")")
                        return
                    }
                    if !remote.isTutorialRunning && remote.hasTutorial {
                        return
                    }
                } catch {
                    // Keep polling through transient network hiccups
                }
            }
        }
    }

    func loadTutorialThumbnail(reportId: String, assetId: String) async -> UIImage? {
        let trimmed = assetId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let sessionGen = accountSession.generation
        let cacheKey = "\(reportId)::\(trimmed)"
        let maxPx = ThumbnailDecodePolicy.shelfCardMaxPixelDimension
        if let cached = tutorialThumbnailCache.data(forKey: cacheKey), !cached.isEmpty {
            return await DecodedImageCache.shared.image(
                namespace: "tutorial-thumb",
                id: cacheKey,
                data: cached,
                maxPixelDimension: maxPx
            )
        }
        await ensureFirebaseAuthSession()
        do {
            let data = try await performAuthedCloudCall {
                try await self.api.downloadTutorialThumbnail(reportId: reportId, assetId: trimmed)
            }
            guard !data.isEmpty, accountSession.generation == sessionGen else { return nil }
            guard let image = await DecodedImageCache.shared.image(
                namespace: "tutorial-thumb",
                id: cacheKey,
                data: data,
                maxPixelDimension: maxPx
            ) else {
                return nil
            }
            guard accountSession.generation == sessionGen else { return nil }
            tutorialThumbnailCache.setData(data, forKey: cacheKey)
            return image
        } catch {
            return nil
        }
    }

    func prepareLocalTutorialHTML(
        reportId: String,
        variant: TutorialVariant,
        forceRefresh: Bool = false
    ) async throws -> URL {
        let cacheKey = variant.htmlAssetId.isEmpty ? variant.id : variant.htmlAssetId
        if !forceRefresh,
           let cached = ParallaxStoryCache.shared.cachedTutorialFileURL(reportId: reportId, variantId: cacheKey, ext: "html") {
            return cached
        }
        await ensureFirebaseAuthSession()
        let data = try await performAuthedCloudCall {
            try await self.api.downloadTutorialHTML(reportId: reportId, variantId: variant.id, embedded: true)
        }
        return try await Task.detached(priority: .userInitiated) {
            try ParallaxStoryCache.shared.writeTutorialFile(reportId: reportId, variantId: cacheKey, ext: "html", data: data)
        }.value
    }

    func prepareLocalTutorialPDF(
        reportId: String,
        variant: TutorialVariant,
        forceRefresh: Bool = false
    ) async throws -> URL {
        let cacheKey = (variant.pdfAssetId?.isEmpty == false ? variant.pdfAssetId! : variant.id)
        if !forceRefresh,
           let cached = ParallaxStoryCache.shared.cachedTutorialFileURL(reportId: reportId, variantId: cacheKey, ext: "pdf") {
            return cached
        }
        await ensureFirebaseAuthSession()
        let data = try await performAuthedCloudCall {
            try await self.api.downloadTutorialPDF(reportId: reportId, variantId: variant.id)
        }
        return try await Task.detached(priority: .userInitiated) {
            try ParallaxStoryCache.shared.writeTutorialFile(reportId: reportId, variantId: cacheKey, ext: "pdf", data: data)
        }.value
    }

    func prepareLocalTutorialWorksheetPDF(
        reportId: String,
        variant: TutorialVariant,
        forceRefresh: Bool = false
    ) async throws -> URL {
        let cacheKey = (variant.worksheetPdfAssetId?.isEmpty == false ? variant.worksheetPdfAssetId! : "\(variant.id)-ws")
        if !forceRefresh,
           let cached = ParallaxStoryCache.shared.cachedTutorialFileURL(reportId: reportId, variantId: cacheKey, ext: "pdf") {
            return cached
        }
        await ensureFirebaseAuthSession()
        let data = try await performAuthedCloudCall {
            try await self.api.downloadTutorialWorksheetPDF(
                reportId: reportId,
                variantId: variant.id,
                refresh: forceRefresh
            )
        }
        return try await Task.detached(priority: .userInitiated) {
            try ParallaxStoryCache.shared.writeTutorialFile(reportId: reportId, variantId: cacheKey, ext: "pdf", data: data)
        }.value
    }

    func fetchTutorialGuideOutline(
        reportId: String,
        variantId: String? = nil
    ) async throws -> TutorialGuideOutline {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.fetchTutorialGuideOutline(reportId: reportId, variantId: variantId)
        }
    }

    @discardableResult
    func updateTutorialProblemProgress(
        reportId: String,
        variantId: String? = nil,
        problemId: String,
        status: TutorialProblemMasteryStatus,
        note: String? = nil
    ) async throws -> TutorialVariant {
        await ensureFirebaseAuthSession()
        let response = try await performAuthedCloudCall {
            try await self.api.updateTutorialProblemProgress(
                reportId: reportId,
                variantId: variantId,
                problemId: problemId,
                status: status,
                note: note
            )
        }
        let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: response.report.actionItemId)?.id
        applyTutorialReport(response.report, itemId: matchedItemId, isStandaloneBrief: false)
        return response.variant
    }

    func generateTutorialPracticeSet(
        reportId: String,
        variantId: String? = nil,
        problemIds: [String]? = nil,
        difficulty: TutorialPracticeDifficulty = .same,
        learnerName: String? = nil,
        coachingMode: TutorialCoachingMode? = nil
    ) async throws -> TutorialGenerateResponse {
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()
        let response = try await performAuthedCloudCall {
            try await self.api.generateTutorialPracticeSet(
                reportId: reportId,
                variantId: variantId,
                problemIds: problemIds,
                difficulty: difficulty,
                learnerName: learnerName,
                coachingMode: coachingMode
            )
        }
        let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: response.report.actionItemId)?.id
        applyTutorialReport(response.report, itemId: matchedItemId, isStandaloneBrief: false)
        startPollingTutorial(reportId: response.report.id, itemId: matchedItemId, isStandaloneBrief: false)
        let label = (problemIds?.isEmpty == false)
            ? "Building \(problemIds!.count) targeted practice problems..."
            : "Building Practice Exam Twin..."
        showToast(label)
        return response
    }

    func generateTutorialWeakSpotsDrill(
        reportId: String,
        variantId: String? = nil,
        scope: TutorialWeakSpotDrillScope = .project,
        maxProblems: Int = 6,
        difficulty: TutorialPracticeDifficulty = .same,
        learnerName: String? = nil,
        coachingMode: TutorialCoachingMode? = nil
    ) async throws -> TutorialWeakSpotDrillResponse {
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()
        let response = try await performAuthedCloudCall {
            try await self.api.generateTutorialWeakSpotsDrill(
                reportId: reportId,
                variantId: variantId,
                scope: scope,
                maxProblems: maxProblems,
                difficulty: difficulty,
                learnerName: learnerName,
                coachingMode: coachingMode
            )
        }
        let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: response.report.actionItemId)?.id
        applyTutorialReport(response.report, itemId: matchedItemId, isStandaloneBrief: false)
        startPollingTutorial(reportId: response.report.id, itemId: matchedItemId, isStandaloneBrief: false)
        let countText = response.selectedCount.map { "\($0) weak spots" } ?? "weak spots"
        showToast("Building Weak-Spot Drill (\(countText))…")
        return response
    }

    func regenerateTutorialDiagram(
        reportId: String,
        variantId: String? = nil,
        diagramId: String,
        direction: String? = nil
    ) async throws -> TutorialDiagramRegenerateResponse {
        await ensureFirebaseAuthSession()
        let response = try await performAuthedCloudCall {
            try await self.api.regenerateTutorialDiagram(
                reportId: reportId,
                variantId: variantId,
                diagramId: diagramId,
                direction: direction
            )
        }
        let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: response.report.actionItemId)?.id
        applyTutorialReport(response.report, itemId: matchedItemId, isStandaloneBrief: false)
        showToast("Diagram polished (QA \(response.diagram.qa.score)/100)")
        return response
    }

    var courseCollections: [CourseCollectionSummary] {
        CourseCollectionSummary.summarize(projects: actionItems, reportsById: whitePaperReports)
    }

    var studyReviewNudges: [StudyReviewNudge] {
        StudyReviewNudge.compute(projects: actionItems, reportsById: whitePaperReports)
    }

    /// Updates a project's Course/Collection grouping and optional exam/milestone target date across local state and cloud.
    func updateProjectCollection(
        itemId: String,
        collectionName: String?,
        targetDate: String?,
        targetDateLabel: String?
    ) {
        guard let idx = actionItems.firstIndex(where: { $0.id == itemId }) else { return }
        let cleanCollection = collectionName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanDate = targetDate?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanLabel = targetDateLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        actionItems[idx].collectionName = (cleanCollection?.isEmpty == false) ? cleanCollection : nil
        actionItems[idx].targetDate = (cleanDate?.isEmpty == false) ? cleanDate : nil
        actionItems[idx].targetDateLabel = (cleanDate?.isEmpty == false && cleanLabel?.isEmpty == false) ? cleanLabel : nil
        actionItems[idx].updatedAt = DateFormatting.isoString()
        persistAndReloadWidgets(markLocalMutation: true)

        let patch = ActionItemPatch(
            collectionName: cleanCollection ?? "",
            targetDate: cleanDate ?? "",
            targetDateLabel: (cleanDate?.isEmpty == false) ? (cleanLabel ?? "") : ""
        )
        Task {
            await ensureFirebaseAuthSession()
            _ = try? await performAuthedCloudCall {
                try await self.api.patchAction(id: itemId, patch: patch)
            }
        }
    }

    /// Convenience Open-In handler for a single external file URL (PDF, PPTX, DOCX, Audio, Image, Markdown/Text).
    func handleIncomingFileURL(_ url: URL, into targetItem: ActionItem? = nil) async {
        await importExternalFileURLs([url], into: targetItem)
    }

    /// Imports external files (PDFs, PowerPoint, Word, Lecture Audio, images, Markdown/text) or web URLs
    /// Normalizes HEIC/HEIF images to JPEG off the main actor before uploading.
    nonisolated static func normalizeCaptureAttachmentsForUpload(
        _ attachments: [CaptureStagedAttachment]
    ) async -> [CaptureStagedAttachment] {
        await Task.detached(priority: .userInitiated) {
            attachments.map { item in
                guard item.kind == .image, item.mimeType == "image/heic",
                      let img = UIImage(data: item.data),
                      let jpg = img.jpegData(compressionQuality: 0.85) else {
                    return item
                }
                return CaptureStagedAttachment(
                    id: item.id,
                    kind: .image,
                    fileName: item.fileName,
                    mimeType: "image/jpeg",
                    data: jpg,
                    utf8Text: nil
                )
            }
        }.value
    }

    /// Attaches multiple prepared sources to an existing project with bounded concurrency so
    /// Cloud Run runs source extractions concurrently while serializing report mutations safely.
    func attachPreparedSourcesWithBoundedConcurrency(
        _ files: [CaptureStagedAttachment],
        to targetItem: ActionItem,
        reportId: String,
        maxConcurrent: Int = 2,
        onProgress: (@MainActor (_ completed: Int, _ total: Int, _ nextFileName: String?) -> Void)? = nil
    ) async -> (latestReport: WhitePaperReport?, attachedNames: [String], failedNames: [String]) {
        struct BatchUploadOutcome: Sendable {
            let index: Int
            let report: WhitePaperReport?
        }

        guard !files.isEmpty else { return (nil, [], []) }
        let limit = max(1, min(maxConcurrent, files.count))
        var nextIndex = 0
        var completed = 0
        var latestReport: WhitePaperReport?
        var attachedByIndex: [Int: String] = [:]
        var failedByIndex: [Int: String] = [:]

        await withTaskGroup(of: BatchUploadOutcome.self) { group in
            for _ in 0..<limit {
                let idx = nextIndex
                nextIndex += 1
                let file = files[idx]
                let payload = file.apiPayload
                let kind = payload.kind
                let fileName = payload.fileName
                let mimeType = payload.mimeType
                let dataBase64 = payload.dataBase64
                let text = payload.text
                let rawTitle = URL(fileURLWithPath: file.fileName).deletingPathExtension().lastPathComponent
                let cleanTitle = rawTitle.isEmpty ? nil : rawTitle
                group.addTask { [weak self] in
                    guard let self else { return BatchUploadOutcome(index: idx, report: nil) }
                    let report = try? await self.attachUserSource(
                        to: targetItem,
                        reportId: reportId,
                        kind: kind,
                        fileName: fileName,
                        mimeType: mimeType,
                        dataBase64: dataBase64,
                        text: text,
                        title: cleanTitle
                    ).report
                    return BatchUploadOutcome(index: idx, report: report)
                }
            }

            for await outcome in group {
                completed += 1
                if let report = outcome.report {
                    attachedByIndex[outcome.index] = files[outcome.index].fileName
                    latestReport = report
                } else {
                    failedByIndex[outcome.index] = files[outcome.index].fileName
                }
                let upcoming = nextIndex < files.count ? files[nextIndex].fileName : nil
                onProgress?(completed, files.count, upcoming)
                if nextIndex < files.count {
                    let nextIdx = nextIndex
                    nextIndex += 1
                    let file = files[nextIdx]
                    let payload = file.apiPayload
                    let kind = payload.kind
                    let fileName = payload.fileName
                    let mimeType = payload.mimeType
                    let dataBase64 = payload.dataBase64
                    let text = payload.text
                    let rawTitle = URL(fileURLWithPath: file.fileName).deletingPathExtension().lastPathComponent
                    let cleanTitle = rawTitle.isEmpty ? nil : rawTitle
                    group.addTask { [weak self] in
                        guard let self else { return BatchUploadOutcome(index: nextIdx, report: nil) }
                        let report = try? await self.attachUserSource(
                            to: targetItem,
                            reportId: reportId,
                            kind: kind,
                            fileName: fileName,
                            mimeType: mimeType,
                            dataBase64: dataBase64,
                            text: text,
                            title: cleanTitle
                        ).report
                        return BatchUploadOutcome(index: nextIdx, report: report)
                    }
                }
            }
        }

        let attachedNames = attachedByIndex.keys.sorted().compactMap { attachedByIndex[$0] }
        let failedNames = failedByIndex.keys.sorted().compactMap { failedByIndex[$0] }
        return (latestReport, attachedNames, failedNames)
    }

    /// Imports one or more external URLs, files, or folders from macOS/iPadOS Drag-and-Drop
    /// or system-wide "Open In Meeker" off the main actor into a new or existing Project.
    func importExternalFileURLs(_ urls: [URL], into targetItem: ActionItem? = nil) async {
        guard !urls.isEmpty else { return }
        let maxFiles = CaptureStagedAttachment.maxAttachments
        let cappedURLs = Array(urls.prefix(maxFiles))
        let webURLs = cappedURLs.filter { url in
            let scheme = url.scheme?.lowercased()
            return scheme == "http" || scheme == "https"
        }
        let fileURLs = cappedURLs.filter(\.isFileURL)

        var importedProjectItem: ActionItem? = targetItem
        var activeReportId: String? = targetItem?.whitePaperId

        // 1. Ingest/attach web URLs cleanly.
        for webURL in webURLs {
            do {
                if let target = importedProjectItem, let rid = activeReportId {
                    _ = try await attachUserSource(to: target, reportId: rid, kind: .url, url: webURL.absoluteString)
                } else {
                    let res = try await ingestUserSource(kind: .url, url: webURL.absoluteString)
                    importedProjectItem = res.item
                    activeReportId = res.report.id
                }
            } catch {
                showToast("Import failed: \(error.localizedDescription)")
            }
        }

        // 2. Read local files and expand dropped folders off the main actor, cleaning temp drop copies.
        if !fileURLs.isEmpty {
            let loadedBatch: (attachments: [CaptureStagedAttachment], errors: [String]) = await Task.detached(priority: .userInitiated) {
                var collected: [CaptureStagedAttachment] = []
                var errors: [String] = []
                let tempDir = FileManager.default.temporaryDirectory.standardizedFileURL
                for url in fileURLs {
                    let remaining = maxFiles - collected.count
                    let isTempDropCopy = url.lastPathComponent.hasPrefix("meeker-drop-")
                        && url.deletingLastPathComponent().standardizedFileURL == tempDir
                    let accessed = url.startAccessingSecurityScopedResource()
                    defer {
                        if accessed { url.stopAccessingSecurityScopedResource() }
                        if isTempDropCopy { try? FileManager.default.removeItem(at: url) }
                    }
                    guard remaining > 0 else { continue }
                    do {
                        let items = try CaptureStagedAttachmentLoader.loadMany(
                            from: url,
                            preferredFileName: nil,
                            fallbackExtension: nil,
                            maxCount: remaining
                        )
                        collected.append(contentsOf: items)
                    } catch {
                        errors.append(error.localizedDescription)
                    }
                }
                return (collected, errors)
            }.value

            if let firstError = loadedBatch.errors.first, loadedBatch.attachments.isEmpty {
                showToast(firstError)
            }

            if !loadedBatch.attachments.isEmpty {
                let prepared = await Self.normalizeCaptureAttachmentsForUpload(loadedBatch.attachments)
                var toAttach = prepared

                // Create a single unified project from the first file when dropping onto Today/Projects.
                if importedProjectItem == nil || activeReportId == nil, let first = toAttach.first {
                    let payload = first.apiPayload
                    let title = URL(fileURLWithPath: first.fileName).deletingPathExtension().lastPathComponent
                    do {
                        let res = try await ingestUserSource(
                            kind: payload.kind,
                            fileName: payload.fileName,
                            mimeType: payload.mimeType,
                            dataBase64: payload.dataBase64,
                            text: payload.text,
                            title: title.isEmpty ? nil : title
                        )
                        importedProjectItem = res.item
                        activeReportId = res.report.id
                        toAttach.removeFirst()
                    } catch {
                        showToast("Import failed: \(error.localizedDescription)")
                        toAttach = []
                    }
                }

                if !toAttach.isEmpty, let target = importedProjectItem, let rid = activeReportId {
                    let batch = await attachPreparedSourcesWithBoundedConcurrency(
                        toAttach,
                        to: target,
                        reportId: rid,
                        maxConcurrent: 2
                    )
                    if !batch.failedNames.isEmpty {
                        showToast("Couldn’t attach: \(batch.failedNames.joined(separator: ", "))")
                    }
                }
            }
        }

        if targetItem == nil, let opened = importedProjectItem {
            openProject(opened)
        }
    }

    func generateTutorialExamCramSheet(
        reportId: String,
        scope: String = "project",
        extraReportIds: [String]? = nil,
        collectionName: String? = nil,
        learnerName: String? = nil,
        visualThemeId: String? = nil
    ) async throws -> TutorialGenerateResponse {
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()
        let response = try await performAuthedCloudCall {
            try await self.api.generateTutorialExamCramSheet(
                reportId: reportId,
                scope: scope,
                extraReportIds: extraReportIds,
                collectionName: collectionName,
                learnerName: learnerName,
                visualThemeId: visualThemeId
            )
        }
        let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: response.report.actionItemId)?.id
        applyTutorialReport(response.report, itemId: matchedItemId, isStandaloneBrief: false)
        startPollingTutorial(reportId: response.report.id, itemId: matchedItemId, isStandaloneBrief: false)
        showToast(collectionName != nil ? "Building Course Exam Cram Sheet PDF…" : "Building 2-column Exam Cram Sheet PDF…")
        return response
    }

    func prepareLocalTutorialAudioWalkthrough(
        reportId: String,
        variant: TutorialVariant,
        focusWeakSpots: Bool = true,
        forceRegenerate: Bool = false
    ) async throws -> URL {
        let extHint = "m4a"
        if !forceRegenerate,
           let existingAsset = variant.audioWalkthroughAssetId, !existingAsset.isEmpty,
           let cached = ParallaxStoryCache.shared.cachedTutorialFileURL(reportId: reportId, variantId: existingAsset, ext: extHint) {
            return cached
        }
        await ensureFirebaseAuthSession()
        let meta = try await performAuthedCloudCall {
            try await self.api.generateTutorialAudioWalkthrough(
                reportId: reportId,
                variantId: variant.id,
                focusWeakSpots: focusWeakSpots,
                voiceName: self.preferences.voiceName,
                forceRegenerate: forceRegenerate
            )
        }
        let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: meta.report.actionItemId)?.id
        applyTutorialReport(meta.report, itemId: matchedItemId, isStandaloneBrief: false)

        let audioBytes = try await performAuthedCloudCall {
            try await self.api.downloadTutorialAudioWalkthrough(reportId: reportId, variantId: meta.variant.id)
        }
        let ext = meta.mimeType.lowercased().contains("wav") ? "wav" : "m4a"
        return try await Task.detached(priority: .userInitiated) {
            try ParallaxStoryCache.shared.writeTutorialFile(
                reportId: reportId,
                variantId: meta.assetId,
                ext: ext,
                data: audioBytes
            )
        }.value
    }

    func ensureStudentStudyPortalURL(reportId: String, allowStudentSync: Bool = true) async throws -> URL {
        await ensureFirebaseAuthSession()
        let report: WhitePaperReport
        if let existing = whitePaperReports[reportId] {
            report = existing
        } else {
            report = try await performAuthedCloudCall {
                try await self.api.fetchWhitePaperReport(reportId: reportId)
            }
            whitePaperReports[reportId] = report
        }

        let baseShareUrl: String
        let existingValid = report.shareUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            && !(report.shareExpiresAt.flatMap(DateFormatting.parseISO).map { $0 <= Date() } ?? false)
        let syncMatches = !allowStudentSync || report.shareAllowStudentSync == true
        if existingValid && syncMatches, let existingUrl = report.shareUrl?.trimmingCharacters(in: .whitespacesAndNewlines) {
            baseShareUrl = existingUrl
        } else {
            let created = try await createShareLink(for: report, allowStudentSync: allowStudentSync)
            guard let createdUrl = created.shareUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !createdUrl.isEmpty else {
                throw URLError(.badURL)
            }
            baseShareUrl = createdUrl
        }
        let trimmedBase = baseShareUrl.hasSuffix("/") ? String(baseShareUrl.dropLast()) : baseShareUrl
        guard let url = URL(string: "\(trimmedBase)/tutorial?mode=student") else {
            throw URLError(.badURL)
        }
        return url
    }

    func coachTutorialProblem(
        reportId: String,
        variantId: String? = nil,
        problemId: String,
        stepNumber: Int? = nil,
        mode: TutorialCoachMode = .deeper,
        question: String? = nil,
        imageData: Data? = nil,
        imageMimeType: String? = nil
    ) async throws -> TutorialCoachResult {
        await ensureFirebaseAuthSession()
        let b64 = imageData?.base64EncodedString()
        return try await performAuthedCloudCall {
            try await self.api.coachTutorialProblem(
                reportId: reportId,
                variantId: variantId,
                problemId: problemId,
                stepNumber: stepNumber,
                mode: mode,
                question: question,
                imageBase64: b64,
                imageMimeType: imageMimeType
            )
        }
    }

    func exportTutorialToGoogleDrive(
        reportId: String,
        variantId: String? = nil,
        documentKind: TutorialDocumentKind = .tutor,
        annotatedPdfData: Data? = nil
    ) async throws -> String {
        await ensureFirebaseAuthSession()
        let b64 = annotatedPdfData?.base64EncodedString()
        let response = try await performAuthedCloudCall {
            try await self.api.exportTutorialToGoogleDrive(
                reportId: reportId,
                variantId: variantId,
                documentKind: documentKind,
                annotatedPdfBase64: b64
            )
        }
        let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: response.report.actionItemId)?.id
        applyTutorialReport(response.report, itemId: matchedItemId, isStandaloneBrief: false)
        let kindLabel = annotatedPdfData != nil
            ? (documentKind == .worksheet ? "Annotated Worksheet PDF" : "Annotated Tutorial PDF")
            : (documentKind == .worksheet ? "Student Worksheet PDF" : "Tutorial PDF")
        showToast("Saved \(kindLabel) to Google Drive!")
        return response.driveUrl
    }

    @discardableResult
    func quickScanAssignmentToTutorial(
        kind: UserSourceKind,
        fileName: String,
        mimeType: String,
        data: Data,
        title: String? = nil,
        instructions: String? = nil,
        learnerName: String? = nil,
        subject: TutorialSubject = .auto,
        coachingMode: TutorialCoachingMode = .tutor
    ) async throws -> ActionItem {
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()
        let cleanLearner = learnerName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveLearner = (cleanLearner?.isEmpty == false) ? cleanLearner : nil
        if effectiveLearner != preferences.defaultTutorialLearnerName
            || coachingMode != preferences.defaultTutorialCoachingMode {
            updatePreferences { prefs in
                prefs.defaultTutorialLearnerName = effectiveLearner
                prefs.defaultTutorialCoachingMode = coachingMode
            }
        }
        let response = try await performAuthedCloudCall {
            try await self.api.ingestSource(
                kind: kind,
                fileName: fileName,
                mimeType: mimeType,
                dataBase64: data.base64EncodedString(),
                title: title,
                instructions: instructions,
                autoLaunchArtifact: "tutorial",
                tutorialLearnerName: effectiveLearner,
                tutorialSubject: subject,
                tutorialCoachingMode: coachingMode
            )
        }
        whitePaperReports[response.report.id] = response.report
        wpCache.saveReport(response.report)
        var syncedItem = response.item
        if syncedItem.whitePaperId == nil {
            syncedItem.whitePaperId = response.report.id
        }
        let srcCount = response.report.userSources?.count ?? 0
        if srcCount > 0 { syncedItem.userSourceCount = srcCount }
        syncedItem.tutorialStatus = WhitePaperTutorialStatus.queued.rawValue
        syncedItem.tutorialProgress = max(5, syncedItem.tutorialProgress ?? 5)
        replaceItem(syncedItem)
        lastActionsETag = nil
        syncLocalBriefingWithCurrentActions()
        persistAndReloadWidgets()
        startPollingTutorial(reportId: response.report.id, itemId: syncedItem.id, isStandaloneBrief: false)
        MeekerHaptics.actionApproved()
        showToast("Assignment scanned — building Tutorial & Worksheet!")
        return syncedItem
    }

    func retypesetTutorial(
        reportId: String,
        variantId: String,
        learnerName: String? = nil,
        coachingMode: TutorialCoachingMode? = nil,
        style: String? = nil,
        visualThemeId: String? = nil
    ) async throws -> TutorialVariant {
        await ensureFirebaseAuthSession()
        let response = try await performAuthedCloudCall {
            try await self.api.retypesetTutorial(
                reportId: reportId,
                variantId: variantId,
                learnerName: learnerName,
                coachingMode: coachingMode,
                style: style,
                visualThemeId: visualThemeId
            )
        }
        let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: response.report.actionItemId)?.id
        applyTutorialReport(response.report, itemId: matchedItemId, isStandaloneBrief: false)
        if let ms = response.retypesetMs, ms > 0 {
            let seconds = String(format: "%.1fs", Double(ms) / 1000.0)
            showToast("Re-typeset PDF ready in \(seconds)!")
        } else {
            showToast("Re-typeset PDF ready!")
        }
        return response.variant
    }

    // MARK: - Study Deck Studio & Course Syllabus Import (v2.9.2)

    nonisolated static func briefStudyDeckReportId(for actionItemId: String) -> String {
        let safe = actionItemId.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "", options: .regularExpression)
        let seg = safe.isEmpty ? "item" : String(safe.prefix(48))
        return String("wp_deck_\(seg)".prefix(64))
    }

    nonisolated static func briefExplainerReportId(for actionItemId: String) -> String {
        let safe = actionItemId.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "", options: .regularExpression)
        let seg = safe.isEmpty ? "item" : String(safe.prefix(48))
        return String("wp_exp_\(seg)".prefix(64))
    }

    @inline(never)
    private func applyExplainerReport(_ report: WhitePaperReport, itemId: String?, isStandaloneBrief: Bool) {
        whitePaperReports[report.id] = report
        wpCache.saveReport(report)
        let targetItemId = itemId ?? actionItem(forReportId: report.id, fallbackActionItemId: report.actionItemId)?.id
        guard let targetItemId,
              let idx = actionItems.firstIndex(where: { $0.id == targetItemId }) else {
            return
        }
        var updated = actionItems[idx]
        updated.applyArtifactMetadata(from: report, isStandaloneBrief: isStandaloneBrief)
        replaceItem(updated)
    }

    @discardableResult
    func generateInteractiveExplainer(
        for reportId: String,
        domain: ExplainerDomainKind = .auto,
        visualThemeId: String? = nil,
        style: String? = nil,
        instructions: String? = nil,
        sourceVariantId: String? = nil,
        force: Bool = false
    ) async -> WhitePaperReport? {
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()

        let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
        let isStandaloneBrief = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false

        if var existing = whitePaperReports[reportId] {
            existing.explainerStatus = WhitePaperExplainerStatus.queued.rawValue
            existing.explainerProgress = 5
            existing.explainerStage = "Designing interactive levers & live visuals..."
            existing.explainerError = nil
            whitePaperReports[reportId] = existing
        }
        if let matchedItemId, let idx = actionItems.firstIndex(where: { $0.id == matchedItemId }) {
            var optItem = actionItems[idx]
            optItem.explainerStatus = WhitePaperExplainerStatus.queued.rawValue
            optItem.explainerProgress = 5
            replaceItem(optItem)
        }

        do {
            let report = try await performAuthedCloudCall {
                try await self.api.generateInteractiveExplainer(
                    reportId: reportId,
                    domain: domain,
                    visualThemeId: visualThemeId,
                    style: style,
                    instructions: instructions,
                    sourceVariantId: sourceVariantId,
                    force: force
                )
            }
            applyExplainerReport(report, itemId: matchedItemId, isStandaloneBrief: isStandaloneBrief)
            if report.isInteractiveExplainerRunning {
                startPollingExplainer(reportId: report.id, itemId: matchedItemId, isStandaloneBrief: isStandaloneBrief)
                showToast("Building Interactive Explainer...")
            } else if report.hasInteractiveExplainer {
                MeekerHaptics.actionApproved()
                showToast("Interactive Explainer ready!")
            } else if report.explainerStatus == WhitePaperExplainerStatus.failed.rawValue {
                MeekerHaptics.warning()
                showToast("Interactive Explainer failed: \(report.explainerError ?? "Unknown error")")
            }
            return report
        } catch {
            MeekerHaptics.warning()
            showToast("Could not start Interactive Explainer: \(error.localizedDescription)")
            return nil
        }
    }

    private func startPollingExplainer(reportId: String, itemId: String?, isStandaloneBrief: Bool) {
        registerPollTask(channel: .explainer, targetId: reportId) { [weak self] token, bgKey in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(900)
            var lastETag: String?
            while Date() < deadline {
                if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                try? await Task.sleep(for: self.adaptivePollInterval(fast: .seconds(2.5)))
                if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                do {
                    guard let remote = try await self.pollWhitePaperReportIfModified(reportId: reportId, lastETag: &lastETag) else {
                        continue
                    }
                    if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                    if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                    self.applyExplainerReport(remote, itemId: itemId, isStandaloneBrief: isStandaloneBrief)

                    if remote.explainerStatus == WhitePaperExplainerStatus.completed.rawValue && !remote.isInteractiveExplainerRunning {
                        MeekerHaptics.actionApproved()
                        self.showToast("Interactive Explainer ready!")
                        return
                    }
                    if remote.explainerStatus == WhitePaperExplainerStatus.failed.rawValue {
                        MeekerHaptics.warning()
                        self.showToast("Interactive Explainer failed: \(remote.explainerError ?? "Unknown error")")
                        return
                    }
                    if !remote.isInteractiveExplainerRunning && remote.hasInteractiveExplainer {
                        return
                    }
                } catch {
                    // Retry through transient hiccups
                }
            }
        }
    }

    func downloadInteractiveExplainerHTML(
        reportId: String,
        variantId: String? = nil
    ) async throws -> Data {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.downloadInteractiveExplainerHTML(reportId: reportId, variantId: variantId)
        }
    }

    // MARK: - Interactive Knowledge Map & Prerequisite Graph Studio

    private func applyKnowledgeMapReport(_ report: WhitePaperReport, itemId: String?, isStandaloneBrief: Bool) {
        whitePaperReports[report.id] = report
        guard let itemId, let idx = actionItems.firstIndex(where: { $0.id == itemId }) else { return }
        var updated = actionItems[idx]
        updated.applyArtifactMetadata(from: report, isStandaloneBrief: isStandaloneBrief)
        replaceItem(updated)
    }

    @discardableResult
    func generateKnowledgeMap(
        for reportId: String,
        mode: KnowledgeMapMode? = nil,
        visualThemeId: String? = nil,
        style: String? = nil,
        instructions: String? = nil,
        force: Bool = false
    ) async -> WhitePaperReport? {
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()

        let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
        let isStandaloneBrief = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false

        if var existing = whitePaperReports[reportId] {
            existing.knowledgeMapStatus = WhitePaperKnowledgeMapStatus.queued.rawValue
            existing.knowledgeMapProgress = 6
            existing.knowledgeMapStage = "Mapping concepts, prerequisites & citations..."
            existing.knowledgeMapError = nil
            whitePaperReports[reportId] = existing
        }
        if let matchedItemId, let idx = actionItems.firstIndex(where: { $0.id == matchedItemId }) {
            var optItem = actionItems[idx]
            optItem.knowledgeMapStatus = WhitePaperKnowledgeMapStatus.queued.rawValue
            optItem.knowledgeMapProgress = 6
            replaceItem(optItem)
        }

        do {
            let report = try await performAuthedCloudCall {
                try await self.api.generateKnowledgeMap(
                    reportId: reportId,
                    mode: mode,
                    visualThemeId: visualThemeId,
                    style: style,
                    instructions: instructions,
                    force: force
                )
            }
            applyKnowledgeMapReport(report, itemId: matchedItemId, isStandaloneBrief: isStandaloneBrief)
            if report.isKnowledgeMapRunning {
                startPollingKnowledgeMap(reportId: report.id, itemId: matchedItemId, isStandaloneBrief: isStandaloneBrief)
                showToast("Building Knowledge Map...")
            } else if report.hasKnowledgeMap {
                MeekerHaptics.actionApproved()
                showToast("Knowledge Map ready!")
            } else if report.knowledgeMapStatus == WhitePaperKnowledgeMapStatus.failed.rawValue {
                MeekerHaptics.warning()
                showToast("Knowledge Map failed: \(report.knowledgeMapError ?? "Unknown error")")
            }
            return report
        } catch {
            MeekerHaptics.warning()
            showToast("Could not start Knowledge Map: \(error.localizedDescription)")
            return nil
        }
    }

    private func startPollingKnowledgeMap(reportId: String, itemId: String?, isStandaloneBrief: Bool) {
        registerPollTask(channel: .knowledgeMap, targetId: reportId) { [weak self] token, bgKey in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(900)
            var lastETag: String?
            while Date() < deadline {
                if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                try? await Task.sleep(for: self.adaptivePollInterval(fast: .seconds(2.5)))
                if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                do {
                    guard let remote = try await self.pollWhitePaperReportIfModified(reportId: reportId, lastETag: &lastETag) else {
                        continue
                    }
                    if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                    if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                    self.applyKnowledgeMapReport(remote, itemId: itemId, isStandaloneBrief: isStandaloneBrief)

                    if remote.knowledgeMapStatus == WhitePaperKnowledgeMapStatus.completed.rawValue && !remote.isKnowledgeMapRunning {
                        MeekerHaptics.actionApproved()
                        self.showToast("Knowledge Map ready!")
                        return
                    }
                    if remote.knowledgeMapStatus == WhitePaperKnowledgeMapStatus.failed.rawValue {
                        MeekerHaptics.warning()
                        self.showToast("Knowledge Map failed: \(remote.knowledgeMapError ?? "Unknown error")")
                        return
                    }
                    if !remote.isKnowledgeMapRunning && remote.hasKnowledgeMap {
                        return
                    }
                } catch {
                    // Retry through transient hiccups
                }
            }
        }
    }

    func downloadKnowledgeMapHTML(
        reportId: String,
        variantId: String? = nil
    ) async throws -> Data {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.downloadKnowledgeMapHTML(reportId: reportId, variantId: variantId)
        }
    }

    func downloadKnowledgeMapSVG(
        reportId: String,
        variantId: String? = nil,
        includeMastery: Bool = false
    ) async throws -> Data {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.downloadKnowledgeMapSVG(
                reportId: reportId,
                variantId: variantId,
                includeMastery: includeMastery
            )
        }
    }

    func loadKnowledgeMapThumbnail(
        reportId: String,
        variantId: String? = nil,
        assetId: String? = nil
    ) async -> UIImage? {
        let resolvedVariantId: String? = {
            if let vid = variantId?.trimmingCharacters(in: .whitespacesAndNewlines), !vid.isEmpty {
                return vid
            }
            if let aid = assetId?.trimmingCharacters(in: .whitespacesAndNewlines), !aid.isEmpty,
               let report = whitePaperReports[reportId],
               let matched = report.knowledgeMapVariants?.first(where: { $0.thumbnailAssetId == aid || $0.id == aid }) {
                return matched.id
            }
            return whitePaperReports[reportId]?.knowledgeMapActiveVariantId
                ?? whitePaperReports[reportId]?.knowledgeMapVariants?.last?.id
        }()
        let cacheKey = "kmap::\(reportId)::\(resolvedVariantId ?? assetId ?? "active")"
        let maxPx = ThumbnailDecodePolicy.shelfCardMaxPixelDimension
        if let cached = studyDeckThumbnailCache.data(forKey: cacheKey), !cached.isEmpty {
            return await DecodedImageCache.shared.image(
                namespace: "kmap-thumb",
                id: cacheKey,
                data: cached,
                maxPixelDimension: maxPx
            )
        }
        await ensureFirebaseAuthSession()
        guard let data = try? await performAuthedCloudCall({
            try await self.api.downloadKnowledgeMapThumbnail(reportId: reportId, variantId: resolvedVariantId)
        }), !data.isEmpty else {
            return nil
        }
        studyDeckThumbnailCache.setData(data, forKey: cacheKey)
        return await DecodedImageCache.shared.image(
            namespace: "kmap-thumb",
            id: cacheKey,
            data: data,
            maxPixelDimension: maxPx
        )
    }

    // MARK: - Timed Practice Exam & Auto-Graded Diagnostics Studio

    private func applyPracticeExamReport(_ report: WhitePaperReport, itemId: String?, isStandaloneBrief: Bool) {
        whitePaperReports[report.id] = report
        guard let itemId, let idx = actionItems.firstIndex(where: { $0.id == itemId }) else { return }
        var updated = actionItems[idx]
        updated.applyArtifactMetadata(from: report, isStandaloneBrief: isStandaloneBrief)
        replaceItem(updated)
    }

    @discardableResult
    func generatePracticeExam(
        for reportId: String,
        mode: PracticeExamMode = .midterm,
        subject: TutorialSubject = .auto,
        questionCount: Int? = nil,
        timeLimitMinutes: Int? = nil,
        visualThemeId: String? = nil,
        style: String? = nil,
        instructions: String? = nil,
        force: Bool = false
    ) async -> WhitePaperReport? {
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()

        let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
        let isStandaloneBrief = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false

        if var existing = whitePaperReports[reportId] {
            existing.practiceExamStatus = WhitePaperPracticeExamStatus.queued.rawValue
            existing.practiceExamProgress = 6
            existing.practiceExamStage = "Authoring \(mode.displayName) questions & grading rubrics..."
            existing.practiceExamError = nil
            whitePaperReports[reportId] = existing
        }
        if let matchedItemId, let idx = actionItems.firstIndex(where: { $0.id == matchedItemId }) {
            var optItem = actionItems[idx]
            optItem.practiceExamStatus = WhitePaperPracticeExamStatus.queued.rawValue
            optItem.practiceExamProgress = 6
            replaceItem(optItem)
        }

        do {
            let report = try await performAuthedCloudCall {
                try await self.api.generatePracticeExam(
                    reportId: reportId,
                    mode: mode,
                    subject: subject,
                    questionCount: questionCount,
                    timeLimitMinutes: timeLimitMinutes,
                    visualThemeId: visualThemeId,
                    style: style,
                    instructions: instructions,
                    force: force
                )
            }
            applyPracticeExamReport(report, itemId: matchedItemId, isStandaloneBrief: isStandaloneBrief)
            if report.isPracticeExamRunning {
                startPollingPracticeExam(reportId: report.id, itemId: matchedItemId, isStandaloneBrief: isStandaloneBrief)
                showToast("Building \(mode.displayName)...")
            } else if report.hasPracticeExam {
                MeekerHaptics.actionApproved()
                showToast("Practice Exam ready!")
            } else if report.practiceExamStatus == WhitePaperPracticeExamStatus.failed.rawValue {
                MeekerHaptics.warning()
                showToast("Practice Exam failed: \(report.practiceExamError ?? "Unknown error")")
            }
            return report
        } catch {
            MeekerHaptics.warning()
            showToast("Could not start Practice Exam: \(error.localizedDescription)")
            return nil
        }
    }

    private func startPollingPracticeExam(reportId: String, itemId: String?, isStandaloneBrief: Bool) {
        registerPollTask(channel: .practiceExam, targetId: reportId) { [weak self] token, bgKey in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(900)
            var lastETag: String?
            while Date() < deadline {
                if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                try? await Task.sleep(for: self.adaptivePollInterval(fast: .seconds(2.5)))
                if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                do {
                    guard let remote = try await self.pollWhitePaperReportIfModified(reportId: reportId, lastETag: &lastETag) else {
                        continue
                    }
                    if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                    if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                    self.applyPracticeExamReport(remote, itemId: itemId, isStandaloneBrief: isStandaloneBrief)

                    if remote.practiceExamStatus == WhitePaperPracticeExamStatus.completed.rawValue && !remote.isPracticeExamRunning {
                        MeekerHaptics.actionApproved()
                        self.showToast("Practice Exam ready!")
                        return
                    }
                    if remote.practiceExamStatus == WhitePaperPracticeExamStatus.failed.rawValue {
                        MeekerHaptics.warning()
                        self.showToast("Practice Exam failed: \(remote.practiceExamError ?? "Unknown error")")
                        return
                    }
                    if !remote.isPracticeExamRunning && remote.hasPracticeExam {
                        return
                    }
                } catch {}
            }
        }
    }

    func fetchPracticeExamPayload(
        reportId: String,
        variantId: String? = nil
    ) async throws -> PracticeExamPayloadResponse {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.fetchPracticeExamPayload(reportId: reportId, variantId: variantId)
        }
    }

    func submitPracticeExamAttempt(
        reportId: String,
        variantId: String,
        answers: [PracticeExamAttemptAnswer],
        elapsedSeconds: Int
    ) async throws -> PracticeExamSubmitResponse {
        await ensureFirebaseAuthSession()
        let res = try await performAuthedCloudCall {
            try await self.api.submitPracticeExamAttempt(
                reportId: reportId,
                variantId: variantId,
                answers: answers,
                elapsedSeconds: elapsedSeconds
            )
        }
        if let updated = res.report {
            let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
            applyPracticeExamReport(updated, itemId: matchedItemId, isStandaloneBrief: false)
        }
        return res
    }

    func remediatePracticeExam(
        reportId: String,
        variantId: String,
        target: String
    ) async throws -> PracticeExamRemediateResponse {
        await ensureFirebaseAuthSession()
        let res = try await performAuthedCloudCall {
            try await self.api.remediatePracticeExam(reportId: reportId, variantId: variantId, target: target)
        }
        let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
        let isStandaloneBrief = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false
        if target == "tutorial" {
            if var existing = whitePaperReports[reportId] {
                existing.tutorialStatus = WhitePaperTutorialStatus.queued.rawValue
                existing.tutorialProgress = 6
                existing.tutorialStage = "Building weak-spot tutorial from missed exam questions..."
                existing.tutorialError = nil
                whitePaperReports[reportId] = existing
            }
            if let matchedItemId, let idx = actionItems.firstIndex(where: { $0.id == matchedItemId }) {
                var optItem = actionItems[idx]
                optItem.tutorialStatus = WhitePaperTutorialStatus.queued.rawValue
                optItem.tutorialProgress = 6
                replaceItem(optItem)
            }
            startPollingTutorial(reportId: reportId, itemId: matchedItemId, isStandaloneBrief: isStandaloneBrief)
        } else {
            if var existing = whitePaperReports[reportId] {
                existing.studyDeckStatus = WhitePaperStudyDeckStatus.queued.rawValue
                existing.studyDeckProgress = 6
                existing.studyDeckStage = "Building weak-spot flashcards from missed exam questions..."
                existing.studyDeckError = nil
                whitePaperReports[reportId] = existing
            }
            if let matchedItemId, let idx = actionItems.firstIndex(where: { $0.id == matchedItemId }) {
                var optItem = actionItems[idx]
                optItem.studyDeckStatus = WhitePaperStudyDeckStatus.queued.rawValue
                optItem.studyDeckProgress = 6
                replaceItem(optItem)
            }
            startPollingStudyDeck(reportId: reportId, itemId: matchedItemId, isStandaloneBrief: isStandaloneBrief)
        }
        return res
    }

    func downloadPracticeExamPacketHTML(
        reportId: String,
        variantId: String? = nil
    ) async throws -> Data {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.downloadPracticeExamPacketHTML(reportId: reportId, variantId: variantId)
        }
    }

    func downloadPracticeExamAnswerKeyHTML(
        reportId: String,
        variantId: String? = nil
    ) async throws -> Data {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.downloadPracticeExamAnswerKeyHTML(reportId: reportId, variantId: variantId)
        }
    }

    func loadPracticeExamThumbnail(
        reportId: String,
        variantId: String? = nil,
        assetId: String? = nil
    ) async -> UIImage? {
        let resolvedVariantId: String? = {
            if let vid = variantId?.trimmingCharacters(in: .whitespacesAndNewlines), !vid.isEmpty {
                return vid
            }
            if let aid = assetId?.trimmingCharacters(in: .whitespacesAndNewlines), !aid.isEmpty,
               let report = whitePaperReports[reportId],
               let matched = report.practiceExamVariants?.first(where: { $0.thumbnailAssetId == aid || $0.id == aid }) {
                return matched.id
            }
            return whitePaperReports[reportId]?.practiceExamActiveVariantId
                ?? whitePaperReports[reportId]?.practiceExamVariants?.last?.id
        }()
        let cacheKey = "exam::\(reportId)::\(resolvedVariantId ?? assetId ?? "active")"
        let maxPx = ThumbnailDecodePolicy.shelfCardMaxPixelDimension
        if let cached = studyDeckThumbnailCache.data(forKey: cacheKey), !cached.isEmpty {
            return await DecodedImageCache.shared.image(
                namespace: "exam-thumb",
                id: cacheKey,
                data: cached,
                maxPixelDimension: maxPx
            )
        }
        await ensureFirebaseAuthSession()
        guard let data = try? await performAuthedCloudCall({
            try await self.api.downloadPracticeExamThumbnail(reportId: reportId, variantId: resolvedVariantId)
        }), !data.isEmpty else {
            return nil
        }
        studyDeckThumbnailCache.setData(data, forKey: cacheKey)
        return await DecodedImageCache.shared.image(
            namespace: "exam-thumb",
            id: cacheKey,
            data: data,
            maxPixelDimension: maxPx
        )
    }

    // MARK: - Weighted Decision Matrix & Trade-Off Workbench Studio

    private func applyDecisionMatrixReport(_ report: WhitePaperReport, itemId: String?, isStandaloneBrief: Bool) {
        whitePaperReports[report.id] = report
        guard let itemId, let idx = actionItems.firstIndex(where: { $0.id == itemId }) else { return }
        var updated = actionItems[idx]
        updated.applyArtifactMetadata(from: report, isStandaloneBrief: isStandaloneBrief)
        replaceItem(updated)
    }

    @discardableResult
    func generateDecisionMatrix(
        for reportId: String,
        visualThemeId: String? = nil,
        style: String? = nil,
        instructions: String? = nil,
        force: Bool = false
    ) async -> WhitePaperReport? {
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()

        let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
        let isStandaloneBrief = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false

        if var existing = whitePaperReports[reportId] {
            existing.decisionMatrixStatus = WhitePaperDecisionMatrixStatus.queued.rawValue
            existing.decisionMatrixProgress = 8
            existing.decisionMatrixStage = "Structuring decision options, weighted criteria & cited trade-offs..."
            existing.decisionMatrixError = nil
            whitePaperReports[reportId] = existing
        }
        if let matchedItemId, let idx = actionItems.firstIndex(where: { $0.id == matchedItemId }) {
            var optItem = actionItems[idx]
            optItem.decisionMatrixStatus = WhitePaperDecisionMatrixStatus.queued.rawValue
            optItem.decisionMatrixProgress = 8
            replaceItem(optItem)
        }

        do {
            let report = try await performAuthedCloudCall {
                try await self.api.generateDecisionMatrix(
                    reportId: reportId,
                    visualThemeId: visualThemeId,
                    style: style,
                    instructions: instructions,
                    force: force
                )
            }
            applyDecisionMatrixReport(report, itemId: matchedItemId, isStandaloneBrief: isStandaloneBrief)
            if report.isDecisionMatrixRunning {
                startPollingDecisionMatrix(reportId: report.id, itemId: matchedItemId, isStandaloneBrief: isStandaloneBrief)
                showToast("Building Decision Matrix...")
            } else if report.hasDecisionMatrix {
                MeekerHaptics.actionApproved()
                showToast("Decision Matrix ready!")
            } else if report.decisionMatrixStatus == WhitePaperDecisionMatrixStatus.failed.rawValue {
                MeekerHaptics.warning()
                showToast("Decision Matrix failed: \(report.decisionMatrixError ?? "Unknown error")")
            }
            return report
        } catch {
            MeekerHaptics.warning()
            showToast("Could not start Decision Matrix: \(error.localizedDescription)")
            return nil
        }
    }

    private func startPollingDecisionMatrix(reportId: String, itemId: String?, isStandaloneBrief: Bool) {
        registerPollTask(channel: .decisionMatrix, targetId: reportId) { [weak self] token, bgKey in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(900)
            var lastETag: String?
            while Date() < deadline {
                if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                try? await Task.sleep(for: self.adaptivePollInterval(fast: .seconds(2.5)))
                if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                do {
                    guard let remote = try await self.pollWhitePaperReportIfModified(reportId: reportId, lastETag: &lastETag) else {
                        continue
                    }
                    if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                    if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                    self.applyDecisionMatrixReport(remote, itemId: itemId, isStandaloneBrief: isStandaloneBrief)

                    if remote.decisionMatrixStatus == WhitePaperDecisionMatrixStatus.completed.rawValue && !remote.isDecisionMatrixRunning {
                        MeekerHaptics.actionApproved()
                        self.showToast("Decision Matrix ready!")
                        return
                    }
                    if remote.decisionMatrixStatus == WhitePaperDecisionMatrixStatus.failed.rawValue {
                        MeekerHaptics.warning()
                        self.showToast("Decision Matrix failed: \(remote.decisionMatrixError ?? "Unknown error")")
                        return
                    }
                    if !remote.isDecisionMatrixRunning && remote.hasDecisionMatrix {
                        return
                    }
                } catch {}
            }
        }
    }

    func fetchDecisionMatrixPayload(
        reportId: String,
        variantId: String? = nil
    ) async throws -> DecisionMatrixPayloadResponse {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.fetchDecisionMatrixPayload(reportId: reportId, variantId: variantId)
        }
    }

    func downloadDecisionMatrixMemoHTML(
        reportId: String,
        variantId: String? = nil
    ) async throws -> Data {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.downloadDecisionMatrixMemoHTML(reportId: reportId, variantId: variantId)
        }
    }

    func commitDecisionMatrixActions(
        reportId: String,
        variantId: String,
        selectedActions: [String]? = nil
    ) async throws -> DecisionMatrixCommitResponse {
        await ensureFirebaseAuthSession()
        let res = try await performAuthedCloudCall {
            try await self.api.commitDecisionMatrixActions(
                reportId: reportId,
                variantId: variantId,
                selectedActions: selectedActions
            )
        }
        for item in res.items {
            replaceItem(item)
        }
        return res
    }

    func loadDecisionMatrixThumbnail(
        reportId: String,
        variantId: String? = nil,
        assetId: String? = nil
    ) async -> UIImage? {
        let resolvedVariantId: String? = {
            if let vid = variantId?.trimmingCharacters(in: .whitespacesAndNewlines), !vid.isEmpty {
                return vid
            }
            if let aid = assetId?.trimmingCharacters(in: .whitespacesAndNewlines), !aid.isEmpty,
               let report = whitePaperReports[reportId],
               let matched = report.decisionMatrixVariants?.first(where: { $0.thumbnailAssetId == aid || $0.id == aid }) {
                return matched.id
            }
            return whitePaperReports[reportId]?.decisionMatrixActiveVariantId
                ?? whitePaperReports[reportId]?.decisionMatrixVariants?.last?.id
        }()
        let cacheKey = "dec::\(reportId)::\(resolvedVariantId ?? assetId ?? "active")"
        let maxPx = ThumbnailDecodePolicy.shelfCardMaxPixelDimension
        if let cached = studyDeckThumbnailCache.data(forKey: cacheKey), !cached.isEmpty {
            return await DecodedImageCache.shared.image(
                namespace: "dec-thumb",
                id: cacheKey,
                data: cached,
                maxPixelDimension: maxPx
            )
        }
        await ensureFirebaseAuthSession()
        guard let data = try? await performAuthedCloudCall({
            try await self.api.downloadDecisionMatrixThumbnail(reportId: reportId, variantId: resolvedVariantId)
        }), !data.isEmpty else {
            return nil
        }
        studyDeckThumbnailCache.setData(data, forKey: cacheKey)
        return await DecodedImageCache.shared.image(
            namespace: "dec-thumb",
            id: cacheKey,
            data: data,
            maxPixelDimension: maxPx
        )
    }

    func loadInteractiveExplainerThumbnail(
        reportId: String,
        variantId: String? = nil,
        assetId: String? = nil
    ) async -> UIImage? {
        let resolvedVariantId: String? = {
            if let vid = variantId?.trimmingCharacters(in: .whitespacesAndNewlines), !vid.isEmpty {
                return vid
            }
            if let aid = assetId?.trimmingCharacters(in: .whitespacesAndNewlines), !aid.isEmpty,
               let report = whitePaperReports[reportId],
               let matched = report.explainerVariants?.first(where: { $0.thumbnailAssetId == aid || $0.id == aid }) {
                return matched.id
            }
            return whitePaperReports[reportId]?.explainerActiveVariantId
                ?? whitePaperReports[reportId]?.explainerVariants?.last?.id
        }()
        let cacheKey = "exp::\(reportId)::\(resolvedVariantId ?? assetId ?? "active")"
        let maxPx = ThumbnailDecodePolicy.shelfCardMaxPixelDimension
        if let cached = studyDeckThumbnailCache.data(forKey: cacheKey), !cached.isEmpty {
            return await DecodedImageCache.shared.image(
                namespace: "explainer-thumb",
                id: cacheKey,
                data: cached,
                maxPixelDimension: maxPx
            )
        }
        await ensureFirebaseAuthSession()
        guard let data = try? await performAuthedCloudCall({
            try await self.api.downloadInteractiveExplainerThumbnail(reportId: reportId, variantId: resolvedVariantId)
        }), !data.isEmpty else {
            return nil
        }
        studyDeckThumbnailCache.setData(data, forKey: cacheKey)
        return await DecodedImageCache.shared.image(
            namespace: "explainer-thumb",
            id: cacheKey,
            data: data,
            maxPixelDimension: maxPx
        )
    }

    @inline(never)
    private func reportIsStudyDeckRunning(id: String) -> Bool {
        guard let report = whitePaperReports[id] else { return false }
        return report.isStudyDeckRunning
    }

    @inline(never)
    private func applyStudyDeckReport(_ report: WhitePaperReport, itemId: String?, isStandaloneBrief: Bool) {
        whitePaperReports[report.id] = report
        wpCache.saveReport(report)
        let targetItemId = itemId ?? actionItem(forReportId: report.id, fallbackActionItemId: report.actionItemId)?.id
        guard let targetItemId,
              let idx = actionItems.firstIndex(where: { $0.id == targetItemId }) else {
            return
        }
        var updated = actionItems[idx]
        updated.applyArtifactMetadata(from: report, isStandaloneBrief: isStandaloneBrief)
        replaceItem(updated)
    }

    @discardableResult
    func generateStudyDeck(
        for reportId: String,
        subject: TutorialSubject = .auto,
        cardCount: Int = 18,
        visualThemeId: String? = nil,
        instructions: String? = nil,
        protocolStandard: String? = nil,
        force: Bool = false
    ) async -> WhitePaperReport? {
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()

        let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
        let isStandaloneBrief = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false

        if var existing = whitePaperReports[reportId] {
            existing.studyDeckStatus = WhitePaperStudyDeckStatus.queued.rawValue
            existing.studyDeckProgress = 5
            existing.studyDeckStage = "Authoring spaced-repetition Study Deck..."
            existing.studyDeckError = nil
            whitePaperReports[reportId] = existing
        }
        if let matchedItemId, let idx = actionItems.firstIndex(where: { $0.id == matchedItemId }) {
            var optItem = actionItems[idx]
            optItem.studyDeckStatus = WhitePaperStudyDeckStatus.queued.rawValue
            optItem.studyDeckProgress = 5
            replaceItem(optItem)
        }

        do {
            let report = try await performAuthedCloudCall {
                try await self.api.generateStudyDeck(
                    reportId: reportId,
                    subject: subject,
                    cardCount: cardCount,
                    visualThemeId: visualThemeId,
                    instructions: instructions,
                    protocolStandard: protocolStandard,
                    force: force
                )
            }
            applyStudyDeckReport(report, itemId: matchedItemId, isStandaloneBrief: isStandaloneBrief)
            if report.isStudyDeckRunning {
                startPollingStudyDeck(reportId: report.id, itemId: matchedItemId, isStandaloneBrief: isStandaloneBrief)
                showToast("Building spaced-repetition Study Deck...")
            } else if report.hasStudyDeck {
                MeekerHaptics.actionApproved()
                showToast("Study Deck ready!")
                Task { [weak self] in
                    await self?.refreshDueStudyDecksSummary()
                }
            } else if report.studyDeckStatus == WhitePaperStudyDeckStatus.failed.rawValue {
                MeekerHaptics.warning()
                showToast("Study Deck failed: \(report.studyDeckError ?? "Unknown error")")
            }
            return report
        } catch {
            MeekerHaptics.warning()
            showToast("Could not start Study Deck: \(error.localizedDescription)")
            return nil
        }
    }

    private func startPollingStudyDeck(reportId: String, itemId: String?, isStandaloneBrief: Bool) {
        registerPollTask(channel: .studyDeck, targetId: reportId) { [weak self] token, bgKey in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(900)
            var lastETag: String?
            while Date() < deadline {
                if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                try? await Task.sleep(for: self.adaptivePollInterval(fast: .seconds(2.5)))
                if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                do {
                    guard let remote = try await self.pollWhitePaperReportIfModified(reportId: reportId, lastETag: &lastETag) else {
                        continue
                    }
                    if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                    if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                    self.applyStudyDeckReport(remote, itemId: itemId, isStandaloneBrief: isStandaloneBrief)

                    if remote.studyDeckStatus == WhitePaperStudyDeckStatus.completed.rawValue && !remote.isStudyDeckRunning {
                        MeekerHaptics.actionApproved()
                        self.showToast("Study Deck ready!")
                        Task { [weak self] in
                            await self?.refreshDueStudyDecksSummary()
                        }
                        return
                    }
                    if remote.studyDeckStatus == WhitePaperStudyDeckStatus.failed.rawValue {
                        MeekerHaptics.warning()
                        if let itemId {
                            MeekerNotificationManager.shared.notifyJobFailed(
                                title: "Study Deck Failed",
                                detail: "\(remote.title): \(remote.studyDeckError ?? "Could not generate study deck.")",
                                itemId: itemId,
                                enabled: self.preferences.enableCompletionNotifications
                            )
                        }
                        self.showToast("Study Deck failed: \(remote.studyDeckError ?? "Unknown error")")
                        return
                    }
                    if !remote.isStudyDeckRunning && remote.hasStudyDeck {
                        return
                    }
                } catch {
                    // Keep polling through transient network hiccups
                }
            }
        }
    }

    func fetchStudyDeckCards(
        reportId: String,
        variantId: String? = nil
    ) async throws -> StudyDeckCardsResponse {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.fetchStudyDeckCards(reportId: reportId, variantId: variantId)
        }
    }

    func fetchCourseStudyQueue(
        collectionName: String,
        limit: Int = 60
    ) async throws -> CourseStudyQueueResponse {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.fetchCourseStudyQueue(collectionName: collectionName, limit: limit)
        }
    }

    func downloadStudyDeckExport(
        reportId: String,
        variantId: String? = nil,
        format: String = "csv"
    ) async throws -> Data {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.downloadStudyDeckExport(reportId: reportId, variantId: variantId, format: format)
        }
    }

    @discardableResult
    func submitStudyCardReview(
        reportId: String,
        variantId: String? = nil,
        cardId: String,
        rating: StudyCardRating
    ) async throws -> StudyCardReviewResponse {
        await ensureFirebaseAuthSession()
        let response = try await performAuthedCloudCall {
            try await self.api.recordStudyCardReview(
                reportId: reportId,
                variantId: variantId,
                cardId: cardId,
                rating: rating
            )
        }
        if var report = whitePaperReports[reportId] {
            var variants = report.studyDeckVariants ?? []
            if let idx = variants.firstIndex(where: { $0.id == response.variant.id }) {
                variants[idx] = response.variant
            } else {
                variants.append(response.variant)
            }
            report.studyDeckVariants = variants
            report.studyDeckActiveVariantId = response.variant.id
            report.studyDeckCardCount = response.variant.cardCount
            report.studyDeckDueCount = variants.reduce(0) { $0 + $1.dueCount }
            let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: report.actionItemId)?.id
            let isStandalone = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false
            applyStudyDeckReport(report, itemId: matchedItemId, isStandaloneBrief: isStandalone)
        }
        // Optimistically sync Today's due summary immediately, then confirm from cloud.
        if let deckIdx = dueStudyDecksSummary.topDecks.firstIndex(where: {
            $0.reportId == reportId && $0.variantId == response.variant.id
        }) {
            let previousDue = dueStudyDecksSummary.topDecks[deckIdx].dueCount
            let nextDue = response.variant.dueCount
            dueStudyDecksSummary.totalDueCards = max(0, dueStudyDecksSummary.totalDueCards + (nextDue - previousDue))
            if nextDue > 0 {
                dueStudyDecksSummary.topDecks[deckIdx].dueCount = nextDue
                dueStudyDecksSummary.topDecks[deckIdx].cardCount = response.variant.cardCount
            } else {
                dueStudyDecksSummary.topDecks.remove(at: deckIdx)
                dueStudyDecksSummary.totalDecks = max(0, dueStudyDecksSummary.totalDecks - 1)
            }
        }
        Task { [weak self] in
            await self?.refreshDueStudyDecksSummary()
        }
        return response
    }

    func refreshDueStudyDecksSummary() async {
        guard !isUITest, hasCloudURL() else { return }
        let sessionGen = accountSession.generation
        await ensureFirebaseAuthSession()
        guard accountSession.generation == sessionGen else { return }
        do {
            let summary = try await performAuthedCloudCall {
                try await self.api.fetchDueStudyDecksSummary()
            }
            guard accountSession.generation == sessionGen else { return }
            dueStudyDecksSummary = summary
        } catch {
            // Non-fatal background refresh; keep existing summary.
        }
    }

    func loadStudyDeckThumbnail(
        reportId: String,
        variantId: String? = nil,
        assetId: String? = nil
    ) async -> UIImage? {
        let sessionGen = accountSession.generation
        let resolvedVariantId: String? = {
            if let vid = variantId?.trimmingCharacters(in: .whitespacesAndNewlines), !vid.isEmpty {
                return vid
            }
            if let aid = assetId?.trimmingCharacters(in: .whitespacesAndNewlines), !aid.isEmpty,
               let report = whitePaperReports[reportId] {
                if let matched = report.studyDeckVariants?.first(where: { $0.thumbnailAssetId == aid || $0.id == aid }) {
                    return matched.id
                }
            }
            return whitePaperReports[reportId]?.studyDeckActiveVariantId
                ?? whitePaperReports[reportId]?.studyDeckVariants?.last?.id
        }()
        let cacheKey = "\(reportId)::\(resolvedVariantId ?? assetId ?? "active")"
        let maxPx = ThumbnailDecodePolicy.shelfCardMaxPixelDimension
        if let cached = studyDeckThumbnailCache.data(forKey: cacheKey), !cached.isEmpty {
            return await DecodedImageCache.shared.image(
                namespace: "studydeck-thumb",
                id: cacheKey,
                data: cached,
                maxPixelDimension: maxPx
            )
        }
        await ensureFirebaseAuthSession()
        do {
            let data = try await performAuthedCloudCall {
                try await self.api.downloadStudyDeckThumbnail(reportId: reportId, variantId: resolvedVariantId)
            }
            guard !data.isEmpty, accountSession.generation == sessionGen else { return nil }
            guard let image = await DecodedImageCache.shared.image(
                namespace: "studydeck-thumb",
                id: cacheKey,
                data: data,
                maxPixelDimension: maxPx
            ) else {
                return nil
            }
            guard accountSession.generation == sessionGen else { return nil }
            studyDeckThumbnailCache.setData(data, forKey: cacheKey)
            return image
        } catch {
            return nil
        }
    }

    @discardableResult
    func importCourseSyllabus(
        kind: UserSourceKind,
        url: String? = nil,
        fileName: String? = nil,
        mimeType: String? = nil,
        dataBase64: String? = nil,
        text: String? = nil,
        title: String? = nil,
        courseNameOverride: String? = nil,
        createStudyDeck: Bool = false,
        previewOnly: Bool = false
    ) async throws -> SyllabusImportResult {
        await ensureFirebaseAuthSession()
        let result = try await performAuthedCloudCall {
            try await self.api.importCourseSyllabus(
                kind: kind,
                url: url,
                fileName: fileName,
                mimeType: mimeType,
                dataBase64: dataBase64,
                text: text,
                title: title,
                courseNameOverride: courseNameOverride,
                timeZone: TimeZone.current.identifier,
                createStudyDeck: createStudyDeck,
                previewOnly: previewOnly
            )
        }
        if !previewOnly {
            lastActionsETag = nil
            await checkCloudHealthAndSync(forceIfInFlight: true)
            await refreshDueStudyDecksSummary()
            MeekerHaptics.actionApproved()
            let examCount = result.examMilestones.count
            let suffix = examCount > 0 ? " (\(examCount) \(examCount == 1 ? "milestone" : "milestones"))" : ""
            showToast("Imported \(result.courseName)\(suffix)")
        }
        return result
    }

    // MARK: - Unified Project Knowledge, White Paper Variants & Peer-Artifact Hub (v2.8.0)

    private struct ReportUpdateSnapshotMeta {
        let wasCompletedInfographic: Bool
        let infographicAssetId: String?
        let infographicVariantCount: Int
        let wasCompletedVideo: Bool
        let videoAssetId: String?
        let videoVariantCount: Int
        let wasCompletedParallax: Bool
        let parallaxActiveVariantId: String?
        let parallaxVariantCount: Int
        let wasCompletedTutorial: Bool
        let tutorialActiveVariantId: String?
        let tutorialVariantCount: Int
        let wasCompletedStudyDeck: Bool
        let studyDeckActiveVariantId: String?
        let studyDeckVariantCount: Int
        let wasCompletedExplainer: Bool
        let explainerActiveVariantId: String?
        let explainerVariantCount: Int
        let wasCompletedKnowledgeMap: Bool
        let knowledgeMapActiveVariantId: String?
        let knowledgeMapVariantCount: Int
        let wasCompletedPracticeExam: Bool
        let practiceExamActiveVariantId: String?
        let practiceExamVariantCount: Int
        let wasCompletedDecisionMatrix: Bool
        let decisionMatrixActiveVariantId: String?
        let decisionMatrixVariantCount: Int
        let wasWhitePaperVariantRunning: Bool
        let wpActiveVariantId: String?
        let wpVariantCount: Int
        let wasEnrichingResearch: Bool
    }

    @inline(never)
    private func reportUpdateSnapshotMeta(for reportId: String) -> ReportUpdateSnapshotMeta {
        guard let existing = whitePaperReports[reportId] else {
            return ReportUpdateSnapshotMeta(
                wasCompletedInfographic: false,
                infographicAssetId: nil,
                infographicVariantCount: 0,
                wasCompletedVideo: false,
                videoAssetId: nil,
                videoVariantCount: 0,
                wasCompletedParallax: false,
                parallaxActiveVariantId: nil,
                parallaxVariantCount: 0,
                wasCompletedTutorial: false,
                tutorialActiveVariantId: nil,
                tutorialVariantCount: 0,
                wasCompletedStudyDeck: false,
                studyDeckActiveVariantId: nil,
                studyDeckVariantCount: 0,
                wasCompletedExplainer: false,
                explainerActiveVariantId: nil,
                explainerVariantCount: 0,
                wasCompletedKnowledgeMap: false,
                knowledgeMapActiveVariantId: nil,
                knowledgeMapVariantCount: 0,
                wasCompletedPracticeExam: false,
                practiceExamActiveVariantId: nil,
                practiceExamVariantCount: 0,
                wasCompletedDecisionMatrix: false,
                decisionMatrixActiveVariantId: nil,
                decisionMatrixVariantCount: 0,
                wasWhitePaperVariantRunning: false,
                wpActiveVariantId: nil,
                wpVariantCount: 0,
                wasEnrichingResearch: false
            )
        }
        return ReportUpdateSnapshotMeta(
            wasCompletedInfographic: existing.hasCompletedInfographic,
            infographicAssetId: existing.infographicAssetId,
            infographicVariantCount: existing.resolvedInfographicVariants.count,
            wasCompletedVideo: existing.hasCompletedVideo,
            videoAssetId: existing.videoAssetId,
            videoVariantCount: existing.resolvedVideoVariants.count,
            wasCompletedParallax: existing.hasParallaxStory,
            parallaxActiveVariantId: existing.parallaxStoryActiveVariantId,
            parallaxVariantCount: existing.parallaxStoryVariants?.count ?? 0,
            wasCompletedTutorial: existing.hasTutorial,
            tutorialActiveVariantId: existing.tutorialActiveVariantId,
            tutorialVariantCount: existing.tutorialVariants?.count ?? 0,
            wasCompletedStudyDeck: existing.hasStudyDeck,
            studyDeckActiveVariantId: existing.studyDeckActiveVariantId,
            studyDeckVariantCount: existing.studyDeckVariants?.count ?? 0,
            wasCompletedExplainer: existing.hasInteractiveExplainer,
            explainerActiveVariantId: existing.explainerActiveVariantId,
            explainerVariantCount: existing.explainerVariants?.count ?? 0,
            wasCompletedKnowledgeMap: existing.hasKnowledgeMap,
            knowledgeMapActiveVariantId: existing.knowledgeMapActiveVariantId,
            knowledgeMapVariantCount: existing.knowledgeMapVariants?.count ?? 0,
            wasCompletedPracticeExam: existing.hasPracticeExam,
            practiceExamActiveVariantId: existing.practiceExamActiveVariantId,
            practiceExamVariantCount: existing.practiceExamVariants?.count ?? 0,
            wasCompletedDecisionMatrix: existing.hasDecisionMatrix,
            decisionMatrixActiveVariantId: existing.decisionMatrixActiveVariantId,
            decisionMatrixVariantCount: existing.decisionMatrixVariants?.count ?? 0,
            wasWhitePaperVariantRunning: existing.isWhitePaperVariantRunning,
            wpActiveVariantId: existing.whitePaperActiveVariantId,
            wpVariantCount: existing.whitePaperVariants?.count ?? 0,
            wasEnrichingResearch: existing.isEnrichingResearch
        )
    }

    @inline(never)
    private func reportIsWhitePaperVariantRunning(id: String) -> Bool {
        guard let report = whitePaperReports[id] else { return false }
        return report.isWhitePaperVariantRunning
    }

    @inline(never)
    private func reportIsEnrichingResearch(id: String) -> Bool {
        guard let report = whitePaperReports[id] else { return false }
        return report.isEnrichingResearch
    }

    @inline(never)
    private func applyUnifiedReportUpdate(_ report: WhitePaperReport, itemId: String?, isStandaloneBrief: Bool) {
        whitePaperReports[report.id] = report
        wpCache.saveReport(report)
        let targetItemId = itemId ?? resolveActionItemId(for: report)
        guard let targetItemId,
              var linked = actionItems.first(where: { $0.id == targetItemId }),
              linked.status != .dismissed, linked.status != .undone else {
            return
        }
        linked.applyArtifactMetadata(from: report, isStandaloneBrief: isStandaloneBrief)
        if !isStandaloneBrief {
            linked.whitePaperId = report.id
            linked.whitePaperStatus = report.status
            linked.whitePaperStage = report.stageLabel
            linked.whitePaperProgress = report.progressPercent
            linked.whitePaperFigureCount = report.figureAssets.count
            linked.whitePaperWordCount = report.wordCount
            if let userSources = report.userSources {
                linked.userSourceCount = userSources.isEmpty ? nil : userSources.count
            }
            if !report.abstract.isEmpty {
                linked.condensedAnswer = report.abstract
            }
            if !report.markdown.isEmpty {
                linked.detailedAnswer = report.markdown
            }
            if !report.sources.isEmpty {
                linked.sources = report.sources
            }
            if report.status == .completed {
                linked.status = .completed
                linked.error = nil
            }
        }
        linked.updatedAt = report.updatedAt
        replaceItem(linked)
        persistAndReloadWidgets()
    }

    private struct WhitePaperVariantOptimisticBackup {
        let status: String?
        let progress: Int?
        let stage: String?
        let error: String?
    }

    @inline(never)
    private func applyOptimisticWhitePaperVariantState(
        reportId: String,
        visualThemeId: String?,
        lengthPreset: String?
    ) -> (backup: WhitePaperVariantOptimisticBackup?, matchedItemId: String?) {
        if var optimistic = whitePaperReports[reportId] {
            let matchedItemId = resolveActionItemId(for: optimistic)
            let backup = WhitePaperVariantOptimisticBackup(
                status: optimistic.whitePaperVariantStatus,
                progress: optimistic.whitePaperVariantProgress,
                stage: optimistic.whitePaperVariantStage,
                error: optimistic.whitePaperVariantError
            )
            optimistic.whitePaperVariantStatus = "queued"
            optimistic.whitePaperVariantProgress = 5
            let themeName = visualThemeId.flatMap { VisualThemePreset.find($0)?.shortName }
            let lengthLabel = lengthPreset.flatMap { WhitePaperLengthPreset(rawValue: $0)?.displayName }
            if let themeName, let lengthLabel {
                optimistic.whitePaperVariantStage = "Queueing \(themeName) \(lengthLabel)..."
            } else if let themeName {
                optimistic.whitePaperVariantStage = "Queueing \(themeName) White Paper..."
            } else {
                optimistic.whitePaperVariantStage = "Queueing White Paper..."
            }
            optimistic.whitePaperVariantError = nil
            whitePaperReports[reportId] = optimistic
            return (backup, matchedItemId)
        }
        let fallbackItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
        return (nil, fallbackItemId)
    }

    @inline(never)
    private func restoreOptimisticWhitePaperVariantState(
        reportId: String,
        backup: WhitePaperVariantOptimisticBackup
    ) {
        guard var current = whitePaperReports[reportId] else { return }
        current.whitePaperVariantStatus = backup.status
        current.whitePaperVariantProgress = backup.progress
        current.whitePaperVariantStage = backup.stage
        current.whitePaperVariantError = backup.error
        whitePaperReports[reportId] = current
    }

    @inline(never)
    private func preloadWhitePaperAssetsById(reportId: String) async {
        guard let report = whitePaperReports[reportId] else { return }
        await preloadWhitePaperAssets(for: report)
    }

    @inline(never)
    private func finalizeWhitePaperVariantResponse(
        _ response: WhitePaperVariantGenerateResponse,
        matchedItemId: String?,
        isStandaloneBrief: Bool
    ) {
        let resolvedItemId = matchedItemId ?? resolveActionItemId(for: response.report)
        let resolvedStandalone = resolvedItemId.map {
            Self.isStandaloneArtifactReportId(response.report.id, itemId: $0)
        } ?? isStandaloneBrief

        applyUnifiedReportUpdate(response.report, itemId: resolvedItemId, isStandaloneBrief: resolvedStandalone)

        let statusLower = response.status.lowercased()
        if response.report.isWhitePaperVariantRunning || statusLower == "queued" || statusLower == "writing" {
            MeekerHaptics.lightTap()
            showToast("Authoring White Paper — crafting narrative & visuals...")
            startPollingWhitePaperVariant(
                reportId: response.report.id,
                itemId: resolvedItemId,
                isStandaloneBrief: resolvedStandalone
            )
        } else if response.cached == true || response.report.whitePaperVariantStatus == "completed" || statusLower == "completed" {
            let reportId = response.report.id
            Task { [weak self] in
                await self?.preloadWhitePaperAssetsById(reportId: reportId)
            }
            MeekerHaptics.actionApproved()
            showToast("White Paper ready!")
        } else if response.report.whitePaperVariantStatus == "failed" {
            MeekerHaptics.warning()
            showToast("White Paper failed: \(response.report.whitePaperVariantError ?? "Unknown error")")
        }
    }

    /// Authors (or switches to a cached) White Paper variant from a project's unified knowledge base
    /// and starts adaptive polling while the cloud render runs.
    func generateWhitePaperVariant(
        for reportId: String,
        style: String = ReportStyle.editorial.rawValue,
        editorialVoice: String? = nil,
        visualThemeId: String? = nil,
        lengthPreset: String? = nil,
        instructions: String? = nil,
        forceRegenerate: Bool = false
    ) async {
        do { try requireSourceScope(reportId: reportId) }
        catch { showToast(error.localizedDescription); return }
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()

        let optimisticSetup = applyOptimisticWhitePaperVariantState(
            reportId: reportId,
            visualThemeId: visualThemeId,
            lengthPreset: lengthPreset
        )
        let matchedItemId = optimisticSetup.matchedItemId
        let isStandaloneBrief = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false

        do {
            let response = try await performAuthedCloudCall {
                try await self.api.generateWhitePaperVariant(
                    reportId: reportId,
                    style: style,
                    editorialVoice: editorialVoice,
                    visualThemeId: visualThemeId,
                    lengthPreset: lengthPreset,
                    instructions: instructions,
                    forceRegenerate: forceRegenerate
                )
            }
            finalizeWhitePaperVariantResponse(
                response,
                matchedItemId: matchedItemId,
                isStandaloneBrief: isStandaloneBrief
            )
        } catch {
            if let backup = optimisticSetup.backup {
                restoreOptimisticWhitePaperVariantState(reportId: reportId, backup: backup)
            }
            MeekerHaptics.warning()
            showToast("Could not start White Paper: \(error.localizedDescription)")
        }
    }

    private func startPollingWhitePaperVariant(reportId: String, itemId: String?, isStandaloneBrief: Bool) {
        registerPollTask(channel: .whitePaperVariant, targetId: reportId) { [weak self] token, bgKey in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(1800)
            var lastETag: String?
            while Date() < deadline {
                if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                try? await Task.sleep(for: self.adaptivePollInterval(fast: .seconds(3)))
                if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                do {
                    guard let remote = try await self.pollWhitePaperReportIfModified(reportId: reportId, lastETag: &lastETag) else {
                        continue
                    }
                    if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                    if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                    self.applyUnifiedReportUpdate(remote, itemId: itemId, isStandaloneBrief: isStandaloneBrief)

                    if remote.whitePaperVariantStatus == "completed" && !remote.isWhitePaperVariantRunning {
                        let completedId = remote.id
                        Task { [weak self] in
                            await self?.preloadWhitePaperAssetsById(reportId: completedId)
                        }
                        MeekerHaptics.actionApproved()
                        self.showToast("White Paper ready!")
                        return
                    }
                    if remote.whitePaperVariantStatus == "failed" {
                        MeekerHaptics.warning()
                        if let itemId {
                            MeekerNotificationManager.shared.notifyJobFailed(
                                title: "White Paper Failed",
                                detail: "\(remote.title): \(remote.whitePaperVariantError ?? "Could not author White Paper.")",
                                itemId: itemId,
                                enabled: self.preferences.enableCompletionNotifications
                            )
                        }
                        self.showToast("White Paper failed: \(remote.whitePaperVariantError ?? "Unknown error")")
                        return
                    }
                    if !remote.isWhitePaperVariantRunning {
                        return
                    }
                } catch {
                    // Keep polling through transient network hiccups
                }
            }
        }
    }

    /// Fetches the full Markdown (and optional HTML) body for a specific White Paper variant.
    func fetchWhitePaperVariantMarkdown(
        reportId: String,
        variantId: String
    ) async throws -> WhitePaperVariantContentResponse {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.fetchWhitePaperVariantContent(reportId: reportId, variantId: variantId)
        }
    }

    private struct EnrichResearchOptimisticBackup {
        let status: String?
        let stage: String?
        let error: String?
    }

    @inline(never)
    private func applyOptimisticEnrichState(
        reportId: String
    ) -> (backup: EnrichResearchOptimisticBackup?, matchedItemId: String?) {
        if var optimistic = whitePaperReports[reportId] {
            let matchedItemId = resolveActionItemId(for: optimistic)
            let backup = EnrichResearchOptimisticBackup(
                status: optimistic.enrichStatus,
                stage: optimistic.enrichStage,
                error: optimistic.enrichError
            )
            optimistic.enrichStatus = "queued"
            optimistic.enrichStage = "Enriching project with grounded web research..."
            optimistic.enrichError = nil
            whitePaperReports[reportId] = optimistic
            return (backup, matchedItemId)
        }
        let fallbackItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
        return (nil, fallbackItemId)
    }

    @inline(never)
    private func restoreOptimisticEnrichState(
        reportId: String,
        backup: EnrichResearchOptimisticBackup
    ) {
        guard var current = whitePaperReports[reportId] else { return }
        current.enrichStatus = backup.status
        current.enrichStage = backup.stage
        current.enrichError = backup.error
        whitePaperReports[reportId] = current
    }

    @inline(never)
    private func finalizeEnrichProjectResponse(
        _ response: EnrichProjectResponse,
        matchedItemId: String?,
        isStandaloneBrief: Bool
    ) {
        let resolvedItemId = matchedItemId ?? resolveActionItemId(for: response.report)
        let resolvedStandalone = resolvedItemId.map {
            Self.isStandaloneArtifactReportId(response.report.id, itemId: $0)
        } ?? isStandaloneBrief

        applyUnifiedReportUpdate(response.report, itemId: resolvedItemId, isStandaloneBrief: resolvedStandalone)

        let statusLower = response.status.lowercased()
        if response.report.isEnrichingResearch || statusLower == "queued" || statusLower == "running" {
            MeekerHaptics.lightTap()
            showToast("Enriching project with grounded web research...")
            startPollingEnrichResearch(
                reportId: response.report.id,
                itemId: resolvedItemId,
                isStandaloneBrief: resolvedStandalone
            )
        } else if response.report.enrichStatus == "completed" || statusLower == "completed" {
            MeekerHaptics.actionApproved()
            showToast("Web research added to project!")
        } else if response.report.enrichStatus == "failed" {
            MeekerHaptics.warning()
            showToast("Web enrichment failed: \(response.report.enrichError ?? "Unknown error")")
        }
    }

    /// Enriches an existing project (such as a User-Sources-Only project) with grounded Google Search research.
    func enrichProjectWithWebResearch(for reportId: String, instructions: String? = nil) async {
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()

        let optimisticSetup = applyOptimisticEnrichState(reportId: reportId)
        let matchedItemId = optimisticSetup.matchedItemId
        let isStandaloneBrief = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false

        do {
            let response = try await performAuthedCloudCall {
                try await self.api.enrichProjectWithWebResearch(
                    reportId: reportId,
                    instructions: instructions
                )
            }
            finalizeEnrichProjectResponse(
                response,
                matchedItemId: matchedItemId,
                isStandaloneBrief: isStandaloneBrief
            )
        } catch {
            if let backup = optimisticSetup.backup {
                restoreOptimisticEnrichState(reportId: reportId, backup: backup)
            }
            MeekerHaptics.warning()
            showToast("Could not enrich project: \(error.localizedDescription)")
        }
    }

    private func startPollingEnrichResearch(reportId: String, itemId: String?, isStandaloneBrief: Bool) {
        registerPollTask(channel: .enrichResearch, targetId: reportId) { [weak self] token, bgKey in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(300)
            var lastETag: String?
            while Date() < deadline {
                if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                try? await Task.sleep(for: self.adaptivePollInterval(fast: .seconds(3)))
                if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                do {
                    guard let remote = try await self.pollWhitePaperReportIfModified(reportId: reportId, lastETag: &lastETag) else {
                        continue
                    }
                    if Task.isCancelled || self.pollTokens[bgKey] != token { return }
                    if let itemId, self.isDismissedOrUndoneLocally(id: itemId) { return }
                    self.applyUnifiedReportUpdate(remote, itemId: itemId, isStandaloneBrief: isStandaloneBrief)

                    if remote.enrichStatus == "completed" && !remote.isEnrichingResearch {
                        MeekerHaptics.actionApproved()
                        self.showToast("Web research added to project!")
                        return
                    }
                    if remote.enrichStatus == "failed" {
                        MeekerHaptics.warning()
                        if let itemId {
                            MeekerNotificationManager.shared.notifyJobFailed(
                                title: "Web Enrichment Failed",
                                detail: "\(remote.title): \(remote.enrichError ?? "Could not enrich project with web research.")",
                                itemId: itemId,
                                enabled: self.preferences.enableCompletionNotifications
                            )
                        }
                        self.showToast("Web enrichment failed: \(remote.enrichError ?? "Unknown error")")
                        return
                    }
                    if !remote.isEnrichingResearch {
                        return
                    }
                } catch {
                    // Keep polling through transient network hiccups
                }
            }
        }
    }

    /// Moves `artifact.id` to the front of `recentOpenedArtifactIds` (deduped, max 16) and persists to `UserDefaults`.
    func recordArtifactOpened(_ artifact: UnifiedArtifactDescriptor) {
        let artifactId = artifact.id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !artifactId.isEmpty else { return }
        touchWhitePaperReport(artifact.reportId)
        var updated = recentOpenedArtifactIds.filter { $0 != artifactId }
        updated.insert(artifactId, at: 0)
        if updated.count > Self.maxRecentOpenedArtifacts {
            updated = Array(updated.prefix(Self.maxRecentOpenedArtifacts))
        }
        recentOpenedArtifactIds = updated
        UserDefaults.standard.set(updated, forKey: Self.recentOpenedArtifactIdsKey)
    }

    private func pruneRecentOpenedArtifactIds(forReportIds reportIds: [String]) {
        guard !recentOpenedArtifactIds.isEmpty, !reportIds.isEmpty else { return }
        let prefixes = reportIds.map { "\($0)::" }
        let filtered = recentOpenedArtifactIds.filter { id in
            !prefixes.contains { id.hasPrefix($0) }
        }
        if filtered.count != recentOpenedArtifactIds.count {
            recentOpenedArtifactIds = filtered
            UserDefaults.standard.set(filtered, forKey: Self.recentOpenedArtifactIdsKey)
        }
    }

    @inline(never)
    private func singleReportUnifiedArtifacts(reportId: String) -> [UnifiedArtifactDescriptor] {
        guard let report = whitePaperReports[reportId] else { return [] }
        return report.unifiedArtifacts()
    }

    private func candidateReportIds(for item: ActionItem) -> [String] {
        let safeId = item.id.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        var rawIds: [String] = []
        if let wpId = item.whitePaperId?.trimmingCharacters(in: .whitespacesAndNewlines), !wpId.isEmpty {
            rawIds.append(wpId)
        }
        rawIds.append("wp_\(safeId)")
        rawIds.append(Self.briefVideoReportId(for: item.id))
        rawIds.append(Self.briefInfographicReportId(for: item.id))
        rawIds.append(Self.briefSlidesReportId(for: item.id))
        rawIds.append(Self.briefSheetReportId(for: item.id))
        rawIds.append(Self.briefTutorialReportId(for: item.id))
        rawIds.append(Self.briefStudyDeckReportId(for: item.id))

        var seen = Set<String>()
        var unique: [String] = []
        unique.reserveCapacity(rawIds.count)
        for id in rawIds where seen.insert(id).inserted {
            unique.append(id)
        }
        return unique
    }

    /// Aggregates all rendered peer artifacts for a research project across its primary and standalone brief reports
    /// using single-report `@inline(never)` leaf reads (zero multi-report stack frames).
    @inline(never)
    func unifiedArtifacts(for item: ActionItem) -> [UnifiedArtifactDescriptor] {
        guard item.kind == .searchQuery, item.status != .dismissed, item.status != .undone else {
            return []
        }
        let reportIds = candidateReportIds(for: item)
        var seenIds = Set<String>()
        var presentKinds = Set<PeerArtifactKind>()
        var collected: [UnifiedArtifactDescriptor] = []

        for reportId in reportIds {
            let descriptors = singleReportUnifiedArtifacts(reportId: reportId)
            for descriptor in descriptors {
                if seenIds.insert(descriptor.id).inserted {
                    presentKinds.insert(descriptor.kind)
                    collected.append(descriptor)
                }
            }
        }

        // Cold-boot fallback from ActionItem metadata only for artifact kinds whose backing report
        // is not yet hydrated in whitePaperReports. Uses `item.createdAt` so cold-boot placeholders
        // never outrank freshly completed variants from hydrated reports.
        let primaryId = reportIds.first ?? "wp_\(item.id)"
        let primaryReportHydrated = whitePaperReports.index(forKey: primaryId) != nil
        if !presentKinds.contains(.whitePaper)
            && !primaryReportHydrated
            && item.hasCompletedWhitePaper
            && (item.userSourceCount ?? 0) == 0 {
            let wordCount = item.whitePaperWordCount ?? 0
            let readMins = max(1, wordCount / 220)
            let badge = wordCount > 0 ? "\(readMins) min" : PeerArtifactKind.whitePaper.shortLabel
            let descriptor = UnifiedArtifactDescriptor(
                id: UnifiedArtifactDescriptor.makeId(reportId: primaryId, kind: .whitePaper, variantId: "wpv_primary"),
                reportId: primaryId,
                actionItemId: item.id,
                projectTitle: item.title,
                kind: .whitePaper,
                variantId: "wpv_primary",
                title: item.title,
                subtitle: PeerArtifactKind.whitePaper.displayName,
                badge: badge,
                createdAt: item.createdAt
            )
            if seenIds.insert(descriptor.id).inserted {
                collected.append(descriptor)
            }
        }
        if !presentKinds.contains(.video) && item.hasCompletedVideo {
            let vidReportId = item.whitePaperId ?? Self.briefVideoReportId(for: item.id)
            if whitePaperReports.index(forKey: vidReportId) == nil {
                let badge = item.formattedVideoDuration ?? item.videoMode?.shortName ?? PeerArtifactKind.video.shortLabel
                let descriptor = UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: vidReportId, kind: .video, variantId: "video-main"),
                    reportId: vidReportId,
                    actionItemId: item.id,
                    projectTitle: item.title,
                    kind: .video,
                    variantId: "video-main",
                    title: item.title,
                    subtitle: item.videoMode?.displayName ?? PeerArtifactKind.video.displayName,
                    badge: badge,
                    externalURL: item.videoDriveUrl,
                    createdAt: item.createdAt
                )
                if seenIds.insert(descriptor.id).inserted {
                    collected.append(descriptor)
                }
            }
        }
        if !presentKinds.contains(.parallaxStory) && item.hasCompletedParallaxStory {
            let storyReportId = item.whitePaperId ?? Self.briefVideoReportId(for: item.id)
            if whitePaperReports.index(forKey: storyReportId) == nil {
                let descriptor = UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: storyReportId, kind: .parallaxStory, variantId: "story-main"),
                    reportId: storyReportId,
                    actionItemId: item.id,
                    projectTitle: item.title,
                    kind: .parallaxStory,
                    variantId: "story-main",
                    title: item.title,
                    subtitle: PeerArtifactKind.parallaxStory.displayName,
                    badge: "2.5D",
                    createdAt: item.createdAt
                )
                if seenIds.insert(descriptor.id).inserted {
                    collected.append(descriptor)
                }
            }
        }
        if !presentKinds.contains(.tutorial) && item.hasCompletedTutorial {
            let tutReportId = item.whitePaperId ?? Self.briefTutorialReportId(for: item.id)
            if whitePaperReports.index(forKey: tutReportId) == nil {
                let badge = item.tutorialProblemCount.map { "\($0) prob" } ?? PeerArtifactKind.tutorial.shortLabel
                let descriptor = UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: tutReportId, kind: .tutorial, variantId: "tutorial-main"),
                    reportId: tutReportId,
                    actionItemId: item.id,
                    projectTitle: item.title,
                    kind: .tutorial,
                    variantId: "tutorial-main",
                    title: item.title,
                    subtitle: PeerArtifactKind.tutorial.displayName,
                    badge: badge,
                    externalURL: item.tutorialDriveUrl,
                    createdAt: item.createdAt
                )
                if seenIds.insert(descriptor.id).inserted {
                    collected.append(descriptor)
                }
            }
        }
        if !presentKinds.contains(.studyDeck) && item.hasCompletedStudyDeck {
            let deckReportId = item.whitePaperId ?? Self.briefStudyDeckReportId(for: item.id)
            if whitePaperReports.index(forKey: deckReportId) == nil {
                let badge: String
                if let due = item.studyDeckDueCount, due > 0 {
                    badge = "\(due) due"
                } else if let cards = item.studyDeckCardCount, cards > 0 {
                    badge = "\(cards) cards"
                } else {
                    badge = PeerArtifactKind.studyDeck.shortLabel
                }
                let descriptor = UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: deckReportId, kind: .studyDeck, variantId: "deck-main"),
                    reportId: deckReportId,
                    actionItemId: item.id,
                    projectTitle: item.title,
                    kind: .studyDeck,
                    variantId: "deck-main",
                    title: "\(item.title) Flashcards",
                    subtitle: PeerArtifactKind.studyDeck.displayName,
                    badge: badge,
                    createdAt: item.createdAt
                )
                if seenIds.insert(descriptor.id).inserted {
                    collected.append(descriptor)
                }
            }
        }
        if !presentKinds.contains(.audio) && !primaryReportHydrated && item.hasCompletedFullAudio {
            let format = item.fullAudioFormat ?? .audiobook
            let badge = item.formattedFullAudioDuration ?? format.shortName
            let descriptor = UnifiedArtifactDescriptor(
                id: UnifiedArtifactDescriptor.makeId(reportId: primaryId, kind: .audio, variantId: "audio-main"),
                reportId: primaryId,
                actionItemId: item.id,
                projectTitle: item.title,
                kind: .audio,
                variantId: "audio-main",
                title: item.title,
                subtitle: format.displayName,
                badge: badge,
                createdAt: item.createdAt
            )
            if seenIds.insert(descriptor.id).inserted {
                collected.append(descriptor)
            }
        }
        if !presentKinds.contains(.infographic) && item.hasCompletedInfographic {
            let infoReportId = item.whitePaperId ?? Self.briefInfographicReportId(for: item.id)
            if whitePaperReports.index(forKey: infoReportId) == nil {
                let orient = item.infographicOrientation ?? item.requestedInfographicOrientation ?? .portrait
                let descriptor = UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: infoReportId, kind: .infographic, variantId: "info-main"),
                    reportId: infoReportId,
                    actionItemId: item.id,
                    projectTitle: item.title,
                    kind: .infographic,
                    variantId: "info-main",
                    title: item.title,
                    subtitle: orient.displayName,
                    badge: orient.shortName,
                    externalURL: item.infographicDriveUrl,
                    createdAt: item.createdAt
                )
                if seenIds.insert(descriptor.id).inserted {
                    collected.append(descriptor)
                }
            }
        }
        if !presentKinds.contains(.slides) && item.hasCompletedGoogleSlides,
           let slidesUrl = item.googleSlidesUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !slidesUrl.isEmpty {
            let slidesReportId = item.whitePaperId ?? Self.briefSlidesReportId(for: item.id)
            if whitePaperReports.index(forKey: slidesReportId) == nil {
                let badge = item.googleSlidesCount.map { "\($0) sl" } ?? PeerArtifactKind.slides.shortLabel
                let descriptor = UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: slidesReportId, kind: .slides, variantId: "slides-main"),
                    reportId: slidesReportId,
                    actionItemId: item.id,
                    projectTitle: item.title,
                    kind: .slides,
                    variantId: "slides-main",
                    title: item.title,
                    subtitle: "Google Slides",
                    badge: badge,
                    externalURL: slidesUrl,
                    createdAt: item.createdAt
                )
                if seenIds.insert(descriptor.id).inserted {
                    collected.append(descriptor)
                }
            }
        }
        if !presentKinds.contains(.googleDoc) && !primaryReportHydrated,
           let docUrl = item.googleDocUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !docUrl.isEmpty {
            let descriptor = UnifiedArtifactDescriptor(
                id: UnifiedArtifactDescriptor.makeId(reportId: primaryId, kind: .googleDoc, variantId: "doc-main"),
                reportId: primaryId,
                actionItemId: item.id,
                projectTitle: item.title,
                kind: .googleDoc,
                variantId: "doc-main",
                title: item.title,
                subtitle: "Google Docs",
                badge: PeerArtifactKind.googleDoc.shortLabel,
                externalURL: docUrl,
                createdAt: item.createdAt
            )
            if seenIds.insert(descriptor.id).inserted {
                collected.append(descriptor)
            }
        }
        if !presentKinds.contains(.googleSheet) && item.hasCompletedGoogleSheet,
           let sheetUrl = item.googleSheetUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
           !sheetUrl.isEmpty {
            let sheetReportId = item.whitePaperId ?? Self.briefSheetReportId(for: item.id)
            if whitePaperReports.index(forKey: sheetReportId) == nil {
                let badge = item.googleSheetTabCount.map { $0 == 1 ? "1 tab" : "\($0) tabs" } ?? PeerArtifactKind.googleSheet.shortLabel
                let descriptor = UnifiedArtifactDescriptor(
                    id: UnifiedArtifactDescriptor.makeId(reportId: sheetReportId, kind: .googleSheet, variantId: "sheet-main"),
                    reportId: sheetReportId,
                    actionItemId: item.id,
                    projectTitle: item.title,
                    kind: .googleSheet,
                    variantId: "sheet-main",
                    title: item.title,
                    subtitle: "Google Sheets",
                    badge: badge,
                    externalURL: sheetUrl,
                    createdAt: item.createdAt
                )
                if seenIds.insert(descriptor.id).inserted {
                    collected.append(descriptor)
                }
            }
        }

        let keyed = collected.map { descriptor in
            (
                descriptor: descriptor,
                parsedDate: DateFormatting.parseISO(descriptor.createdAt)
            )
        }
        let sorted = keyed.sorted { lhs, rhs in
            switch (lhs.parsedDate, rhs.parsedDate) {
            case let (lDate?, rDate?) where lDate != rDate:
                return lDate > rDate
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            default:
                if lhs.descriptor.createdAt != rhs.descriptor.createdAt {
                    return lhs.descriptor.createdAt > rhs.descriptor.createdAt
                }
                return lhs.descriptor.id < rhs.descriptor.id
            }
        }
        return sorted.map(\.descriptor)
    }

    /// Gathers rendered peer artifacts across all cached projects using single-report `@inline(never)` reads,
    /// ranking recently-opened artifacts first followed by newest `createdAt` descending.
    @inline(never)
    func recentUnifiedArtifacts(limit: Int = 8) -> [UnifiedArtifactDescriptor] {
        guard limit > 0 else { return [] }
        let reportIds = Array(whitePaperReports.keys)
        var seenIds = Set<String>()
        var collected: [UnifiedArtifactDescriptor] = []

        for reportId in reportIds {
            let descriptors = singleReportUnifiedArtifacts(reportId: reportId)
            for descriptor in descriptors {
                guard seenIds.insert(descriptor.id).inserted else { continue }
                guard actionItem(forReportId: descriptor.reportId, fallbackActionItemId: descriptor.actionItemId) != nil else {
                    continue
                }
                collected.append(descriptor)
            }
        }

        var recentRank: [String: Int] = [:]
        for (idx, id) in recentOpenedArtifactIds.enumerated() {
            recentRank[id] = idx
        }

        let keyed = collected.map { descriptor in
            (
                descriptor: descriptor,
                rank: recentRank[descriptor.id],
                parsedDate: DateFormatting.parseISO(descriptor.createdAt)
            )
        }
        let sorted = keyed.sorted { lhs, rhs in
            switch (lhs.rank, rhs.rank) {
            case let (lRank?, rRank?):
                return lRank < rRank
            case (.some, .none):
                return true
            case (.none, .some):
                return false
            case (.none, .none):
                switch (lhs.parsedDate, rhs.parsedDate) {
                case let (lDate?, rDate?) where lDate != rDate:
                    return lDate > rDate
                case (.some, .none):
                    return true
                case (.none, .some):
                    return false
                default:
                    if lhs.descriptor.createdAt != rhs.descriptor.createdAt {
                        return lhs.descriptor.createdAt > rhs.descriptor.createdAt
                    }
                    return lhs.descriptor.id < rhs.descriptor.id
                }
            }
        }
        return Array(sorted.prefix(limit).map(\.descriptor))
    }

    /// Resolves the live (non-dismissed, non-undone) `ActionItem` owning a given report ID.
    func actionItem(forReportId reportId: String, fallbackActionItemId: String) -> ActionItem? {
        let activeItems = actionItems.filter { $0.status != .dismissed && $0.status != .undone }
        let trimmedFallback = fallbackActionItemId.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedFallback.isEmpty,
           let direct = activeItems.first(where: { $0.id == trimmedFallback }) {
            return direct
        }
        if let byPrimary = activeItems.first(where: { $0.whitePaperId == reportId }) {
            return byPrimary
        }
        return activeItems.first { item in
            let safeId = item.id.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
            return "wp_\(safeId)" == reportId
                || Self.briefVideoReportId(for: item.id) == reportId
                || Self.briefInfographicReportId(for: item.id) == reportId
                || Self.briefSlidesReportId(for: item.id) == reportId
                || Self.briefSheetReportId(for: item.id) == reportId
                || Self.briefTutorialReportId(for: item.id) == reportId
                || Self.briefStudyDeckReportId(for: item.id) == reportId
        }
    }

    /// Compact single-report origin badge lookup so SwiftUI cards never hold a `WhitePaperReport` local.
    @inline(never)
    func projectOriginBadge(for item: ActionItem) -> (label: String, isUserSourcesOnly: Bool)? {
        guard item.kind == .searchQuery else { return nil }
        let safeId = item.id.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        let primaryId = item.whitePaperId ?? "wp_\(safeId)"
        if let report = whitePaperReports[primaryId] {
            let origin = report.effectiveOriginKind
            let userCount = max(report.userSources?.count ?? 0, item.userSourceCount ?? 0)
            switch origin {
            case .userSources:
                return ("USER SOURCES ONLY", true)
            case .hybrid:
                if userCount > 0 {
                    let noun = userCount == 1 ? "SOURCE" : "SOURCES"
                    return ("RESEARCH + \(userCount) \(noun)", false)
                }
                return ("RESEARCH + SOURCES", false)
            case .webResearch:
                return ("WEB RESEARCH", false)
            }
        }
        let userCount = item.userSourceCount ?? 0
        let webCount = item.sources?.count ?? 0
        if userCount > 0 && webCount == 0 {
            return ("USER SOURCES ONLY", true)
        }
        if userCount > 0 && webCount > 0 {
            let noun = userCount == 1 ? "SOURCE" : "SOURCES"
            return ("RESEARCH + \(userCount) \(noun)", false)
        }
        return ("WEB RESEARCH", false)
    }

    @inline(never)
    private func singleReportRunningJobBanner(reportId: String) -> ResearchJobBannerInfo? {
        guard let report = whitePaperReports[reportId] else { return nil }
        if report.isWhitePaperVariantRunning {
            return ResearchJobBannerInfo(
                kind: .whitePaper,
                stage: report.whitePaperVariantStage ?? "Authoring White Paper...",
                subtitle: "Crafting in White Paper Studio — tap to view live progress.",
                progress: report.whitePaperVariantProgress
            )
        }
        if report.isEnrichingResearch {
            return ResearchJobBannerInfo(
                kind: .enrichResearch,
                stage: report.enrichStage ?? "Enriching with Google Search...",
                subtitle: "Adding grounded web sources — tap to view live progress.",
                progress: nil
            )
        }
        if report.isParallaxStoryRunning {
            return ResearchJobBannerInfo(
                kind: .parallaxStory,
                stage: report.parallaxStoryStage ?? "Rendering 2.5D Story...",
                subtitle: "Building in 2.5D Story Studio — tap to view live progress.",
                progress: report.parallaxStoryProgress
            )
        }
        if report.isTutorialRunning {
            return ResearchJobBannerInfo(
                kind: .tutorial,
                stage: report.tutorialStage ?? "Building Tutorial Guide...",
                subtitle: "Verifying steps & compiling PDF — tap to view progress.",
                progress: report.tutorialProgress
            )
        }
        if report.isStudyDeckRunning {
            return ResearchJobBannerInfo(
                kind: .studyDeck,
                stage: report.studyDeckStage ?? "Building Study Deck...",
                subtitle: "Crafting spaced-repetition flashcards & quizzes — tap to view progress.",
                progress: report.studyDeckProgress
            )
        }
        if report.isInteractiveExplainerRunning {
            return ResearchJobBannerInfo(
                kind: .interactiveExplainer,
                stage: report.explainerStage ?? "Building Interactive Explainer...",
                subtitle: "Synthesizing live simulation & controls — tap to view progress.",
                progress: report.explainerProgress
            )
        }
        if report.isKnowledgeMapRunning {
            return ResearchJobBannerInfo(
                kind: .knowledgeMap,
                stage: report.knowledgeMapStage ?? "Building Knowledge Map...",
                subtitle: "Extracting concept graph & prerequisites — tap to view progress.",
                progress: report.knowledgeMapProgress
            )
        }
        if report.isPracticeExamRunning {
            return ResearchJobBannerInfo(
                kind: .practiceExam,
                stage: report.practiceExamStage ?? "Authoring Practice Exam...",
                subtitle: "Generating timed questions & answer rubric — tap to view progress.",
                progress: report.practiceExamProgress
            )
        }
        if report.isDecisionMatrixRunning {
            return ResearchJobBannerInfo(
                kind: .decisionMatrix,
                stage: report.decisionMatrixStage ?? "Building Decision Matrix...",
                subtitle: "Scoring criteria, weights & trade-offs — tap to view progress.",
                progress: report.decisionMatrixProgress
            )
        }
        if report.isGeneratingVideo {
            return ResearchJobBannerInfo(
                kind: .video,
                stage: report.videoStage ?? "Rendering Video Overview...",
                subtitle: "Producing in Video Studio — tap to view live progress.",
                progress: report.videoProgress
            )
        }
        if report.isGeneratingInfographic {
            return ResearchJobBannerInfo(
                kind: .infographic,
                stage: report.infographicStage ?? "Designing 4K infographic...",
                subtitle: "Rendering in Infographic Studio — tap to view live progress.",
                progress: report.infographicProgress
            )
        }
        if report.isGeneratingGoogleSlides {
            return ResearchJobBannerInfo(
                kind: .slides,
                stage: report.googleSlidesStage ?? "Designing Google Slides deck...",
                subtitle: "Building in Google Slides Studio — tap to view live progress.",
                progress: report.googleSlidesProgress
            )
        }
        if report.isGeneratingGoogleSheet {
            return ResearchJobBannerInfo(
                kind: .sheet,
                stage: report.googleSheetStage ?? "Building Google Sheet workbook...",
                subtitle: "Building in Google Sheets Studio — tap to view live progress.",
                progress: report.googleSheetProgress
            )
        }
        if report.isGeneratingFullAudio {
            let format = report.fullAudioFormat ?? .audiobook
            return ResearchJobBannerInfo(
                kind: .audio,
                stage: report.fullAudioStage ?? "Recording \(format.displayName)…",
                subtitle: "Rendering in Audio Studio — tap to view live progress.",
                progress: report.fullAudioProgress
            )
        }
        return nil
    }

    /// Compact single-report active job lookup for SwiftUI cards (zero `WhitePaperReport` locals in Views).
    @inline(never)
    func activeResearchJobBanner(for item: ActionItem) -> ResearchJobBannerInfo? {
        guard item.kind == .searchQuery else { return nil }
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
        for reportId in candidateReportIds(for: item) {
            if let banner = singleReportRunningJobBanner(reportId: reportId) {
                return banner
            }
        }
        if item.isGeneratingParallaxStory {
            return ResearchJobBannerInfo(
                kind: .parallaxStory,
                stage: "Rendering 2.5D Story...",
                subtitle: "Building in 2.5D Story Studio — tap to view live progress.",
                progress: nil
            )
        }
        if item.isGeneratingTutorial {
            return ResearchJobBannerInfo(
                kind: .tutorial,
                stage: "Building Tutorial Guide...",
                subtitle: "Verifying steps & compiling PDF — tap to view progress.",
                progress: item.tutorialProgress
            )
        }
        if item.isGeneratingStudyDeck {
            return ResearchJobBannerInfo(
                kind: .studyDeck,
                stage: "Building Study Deck...",
                subtitle: "Crafting spaced-repetition flashcards & quizzes — tap to view progress.",
                progress: item.studyDeckProgress
            )
        }
        if item.isGeneratingInteractiveExplainer {
            return ResearchJobBannerInfo(
                kind: .interactiveExplainer,
                stage: "Building Interactive Explainer...",
                subtitle: "Synthesizing live simulation & controls — tap to view progress.",
                progress: item.explainerProgress
            )
        }
        if item.isGeneratingKnowledgeMap {
            return ResearchJobBannerInfo(
                kind: .knowledgeMap,
                stage: "Building Knowledge Map...",
                subtitle: "Extracting concept graph & prerequisites — tap to view progress.",
                progress: item.knowledgeMapProgress
            )
        }
        if item.isGeneratingPracticeExam {
            return ResearchJobBannerInfo(
                kind: .practiceExam,
                stage: "Authoring Practice Exam...",
                subtitle: "Generating timed questions & answer rubric — tap to view progress.",
                progress: item.practiceExamProgress
            )
        }
        if item.isGeneratingDecisionMatrix {
            return ResearchJobBannerInfo(
                kind: .decisionMatrix,
                stage: "Building Decision Matrix...",
                subtitle: "Scoring criteria, weights & trade-offs — tap to view progress.",
                progress: item.decisionMatrixProgress
            )
        }
        if item.isGeneratingVideo {
            return ResearchJobBannerInfo(
                kind: .video,
                stage: "Rendering Video Overview...",
                subtitle: "Producing in Video Studio — tap to view live progress.",
                progress: item.videoProgress
            )
        }
        if item.isGeneratingInfographic {
            return ResearchJobBannerInfo(
                kind: .infographic,
                stage: "Designing 4K infographic...",
                subtitle: "Rendering in Infographic Studio — tap to view live progress.",
                progress: item.infographicProgress
            )
        }
        if item.isGeneratingGoogleSlides {
            return ResearchJobBannerInfo(
                kind: .slides,
                stage: "Designing Google Slides deck...",
                subtitle: "Building in Google Slides Studio — tap to view live progress.",
                progress: item.googleSlidesProgress
            )
        }
        if item.isGeneratingGoogleSheet {
            return ResearchJobBannerInfo(
                kind: .sheet,
                stage: "Building Google Sheet workbook...",
                subtitle: "Building in Google Sheets Studio — tap to view live progress.",
                progress: item.googleSheetProgress
            )
        }
        if item.isGeneratingFullAudio {
            let format = item.fullAudioFormat ?? .audiobook
            return ResearchJobBannerInfo(
                kind: .audio,
                stage: "Recording \(format.displayName)…",
                subtitle: "Rendering in Audio Studio — tap to view live progress.",
                progress: item.fullAudioProgress
            )
        }
        return nil
    }

    @inline(never)
    private func singleReportAsset(reportId: String, assetId: String) -> WhitePaperAsset? {
        guard let report = whitePaperReports[reportId] else { return nil }
        return report.assets.first(where: { $0.id == assetId })
    }

    @inline(never)
    func inferArtifactKindForThumbnail(reportId: String, assetId: String) -> PeerArtifactKind {
        let trimmed = assetId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let report = whitePaperReports[reportId] else {
            return .video
        }
        let stories = report.parallaxStoryVariants ?? []
        for story in stories {
            if story.thumbnailAssetId == trimmed {
                return .parallaxStory
            }
            if story.scenes.contains(where: {
                $0.sceneAssetId == trimmed || $0.midAssetId == trimmed || $0.nearAssetId == trimmed
            }) {
                return .parallaxStory
            }
        }
        let tutorials = report.tutorialVariants ?? []
        if report.tutorialThumbnailAssetId == trimmed || tutorials.contains(where: { $0.thumbnailAssetId == trimmed }) {
            return .tutorial
        }
        let studyDecks = report.studyDeckVariants ?? []
        if studyDecks.contains(where: { $0.thumbnailAssetId == trimmed || $0.id == trimmed }) {
            return .studyDeck
        }
        let infographics = report.infographicVariants ?? []
        if report.infographicAssetId == trimmed || infographics.contains(where: { $0.assetId == trimmed }) {
            return .infographic
        }
        if report.assets.contains(where: { $0.id == trimmed }) {
            return .whitePaper
        }
        return .video
    }

    /// Loads a white-paper asset payload from memory or off-main disk cache without blocking `@MainActor`.
    func loadWhitePaperAssetPayloadAsync(reportId: String, asset: WhitePaperAsset) async -> WhitePaperAssetPayload? {
        let key = "\(reportId)::\(asset.id)"
        if let cached = whitePaperAssetPayloads[key] {
            ByteBoundedLRUPolicy.touch(key, in: &whitePaperAssetPayloadOrder)
            return cached
        }
        let sessionGen = accountSession.generation
        guard let disk = await wpCache.loadAssetAsync(reportId: reportId, asset: asset),
              accountSession.generation == sessionGen else {
            return nil
        }
        setWhitePaperAssetPayload(disk, forKey: key)
        return disk
    }

    /// Loads a downsampled thumbnail `UIImage` for any peer artifact kind via `DecodedImageCache`.
    @inline(never)
    func loadUnifiedArtifactThumbnail(
        reportId: String,
        assetId: String,
        kind: PeerArtifactKind
    ) async -> UIImage? {
        let trimmedAssetId = assetId.trimmingCharacters(in: .whitespacesAndNewlines)
        let maxPx = ThumbnailDecodePolicy.shelfCardMaxPixelDimension
        switch kind {
        case .parallaxStory:
            guard !trimmedAssetId.isEmpty else { return nil }
            return await loadParallaxStoryThumbnail(reportId: reportId, assetId: trimmedAssetId)

        case .tutorial:
            guard !trimmedAssetId.isEmpty else { return nil }
            return await loadTutorialThumbnail(reportId: reportId, assetId: trimmedAssetId)

        case .studyDeck:
            return await loadStudyDeckThumbnail(reportId: reportId, assetId: trimmedAssetId.isEmpty ? nil : trimmedAssetId)

        case .interactiveExplainer:
            return await loadInteractiveExplainerThumbnail(reportId: reportId, assetId: trimmedAssetId.isEmpty ? nil : trimmedAssetId)

        case .knowledgeMap:
            return await loadKnowledgeMapThumbnail(reportId: reportId, assetId: trimmedAssetId.isEmpty ? nil : trimmedAssetId)

        case .practiceExam:
            return await loadPracticeExamThumbnail(reportId: reportId, assetId: trimmedAssetId.isEmpty ? nil : trimmedAssetId)

        case .decisionMatrix:
            return await loadDecisionMatrixThumbnail(reportId: reportId, assetId: trimmedAssetId.isEmpty ? nil : trimmedAssetId)

        case .video:
            guard let data = try? await loadVideoThumbnailData(
                reportId: reportId,
                assetId: trimmedAssetId.isEmpty ? nil : trimmedAssetId
            ) else {
                return nil
            }
            return await DecodedImageCache.shared.image(
                namespace: "video-thumb",
                id: "\(reportId)::\(trimmedAssetId)",
                data: data,
                maxPixelDimension: maxPx
            )

        case .infographic:
            guard let data = try? await loadInfographicImageData(
                reportId: reportId,
                assetId: trimmedAssetId.isEmpty ? nil : trimmedAssetId
            ) else {
                return nil
            }
            return await DecodedImageCache.shared.image(
                namespace: "infographic-thumb",
                id: "\(reportId)::\(trimmedAssetId)",
                data: data,
                maxPixelDimension: maxPx
            )

        case .whitePaper:
            guard !trimmedAssetId.isEmpty else { return nil }
            let sessionGen = accountSession.generation
            let cacheKey = "\(reportId)::\(trimmedAssetId)"
            if let mem = whitePaperAssetPayloads[cacheKey], !mem.data.isEmpty {
                ByteBoundedLRUPolicy.touch(cacheKey, in: &whitePaperAssetPayloadOrder)
                return await DecodedImageCache.shared.image(
                    namespace: "wp-thumb",
                    id: cacheKey,
                    data: mem.data,
                    maxPixelDimension: maxPx
                )
            }
            let assetMeta = singleReportAsset(reportId: reportId, assetId: trimmedAssetId)
            if let assetMeta,
               let disk = await wpCache.loadAssetAsync(reportId: reportId, asset: assetMeta),
               !disk.data.isEmpty {
                guard accountSession.generation == sessionGen else { return nil }
                setWhitePaperAssetPayload(disk, forKey: cacheKey)
                return await DecodedImageCache.shared.image(
                    namespace: "wp-thumb",
                    id: cacheKey,
                    data: disk.data,
                    maxPixelDimension: maxPx
                )
            }
            await ensureFirebaseAuthSession()
            guard accountSession.generation == sessionGen else { return nil }
            do {
                let fetched = try await performAuthedCloudCall {
                    try await self.api.fetchWhitePaperAssetData(reportId: reportId, assetId: trimmedAssetId)
                }
                guard !fetched.data.isEmpty, accountSession.generation == sessionGen else { return nil }
                guard let image = await DecodedImageCache.shared.image(
                    namespace: "wp-thumb",
                    id: cacheKey,
                    data: fetched.data,
                    maxPixelDimension: maxPx
                ) else {
                    return nil
                }
                guard accountSession.generation == sessionGen else { return nil }
                let payload = WhitePaperAssetPayload(mimeType: fetched.contentType, data: fetched.data)
                setWhitePaperAssetPayload(payload, forKey: cacheKey)
                if let assetMeta {
                    wpCache.saveAsset(reportId: reportId, asset: assetMeta, data: fetched.data, mimeType: fetched.contentType)
                }
                return image
            } catch {
                return nil
            }

        case .audio, .slides, .googleDoc, .googleSheet:
            return nil
        }
    }

    /// Convenience helper for shelf callbacks that receive `(reportId, assetId)` without an explicit `PeerArtifactKind`.
    @inline(never)
    func loadUnifiedArtifactThumbnail(
        reportId: String,
        assetId: String,
        inferredFrom artifacts: [UnifiedArtifactDescriptor]
    ) async -> UIImage? {
        let kind = artifacts.first(where: {
            $0.reportId == reportId && $0.thumbnailAssetId == assetId
        })?.kind ?? inferArtifactKindForThumbnail(reportId: reportId, assetId: assetId)
        return await loadUnifiedArtifactThumbnail(reportId: reportId, assetId: assetId, kind: kind)
    }

    /// Exports a quick PDF for a Research `ActionItem` without holding `WhitePaperReport` inside SwiftUI card views.
    @inline(never)
    func exportQuickPDFForActionItem(_ item: ActionItem) async -> URL? {
        let style = preferences.reportStyle
        let wp = await ensureWhitePaperHydratedForExport(for: item)
        prefetchResearchAudio(for: item, whitePaper: wp)
        if let wp {
            let assets = await cachedAssetMapAsync(for: wp)
            return try? await ResearchPDFExporter.exportWhitePaperPDF(
                report: wp,
                assetsByFileName: assets,
                style: style
            )
        }
        return try? await ResearchPDFExporter.exportPDF(for: item, style: style)
    }

    /// Pure read-only lookup for SwiftUI views (never mutates `@Observable` state or hits disk in `View.body`).
    /// Keeps at most one `WhitePaperReport?` on the stack at a time to stay well below arm64 stack limits.
    @inline(never)
    func googleSheetReport(for item: ActionItem) -> WhitePaperReport? {
        let briefId = Self.briefSheetReportId(for: item.id)
        if let wpId = item.whitePaperId, reportIsCompleted(id: wpId) {
            if reportHasGoogleSheetActivity(id: wpId) {
                return memoryReportLookup(id: wpId)
            }
            if reportHasGoogleSheetActivity(id: briefId) {
                return memoryReportLookup(id: briefId)
            }
            return memoryReportLookup(id: wpId)
        }
        return memoryReportLookup(id: briefId)
    }

    /// Generates an executive multi-tab Google Sheet from a White Paper, Research Brief, or fresh Capture item.
    func startGoogleSheet(
        for item: ActionItem,
        report: WhitePaperReport? = nil,
        style: ReportStyle? = nil,
        freshDataQuery: String? = nil,
        force: Bool = false
    ) async throws {
        try requireSourceScope(item, origin: report?.effectiveOriginKind)
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession(forceRefresh: cloudSettings.needsGoogleTokenRefresh())

        let chosenStyle = style ?? report?.style ?? preferences.reportStyle
        let isStandaloneBrief = (report == nil || report?.status != .completed)
        let targetReportId = isStandaloneBrief ? Self.briefSheetReportId(for: item.id) : report!.id

        let completedReportMd = (report?.status == .completed)
            ? report?.markdown.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        let detailedAnswerMd = item.detailedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasSubstantiveResearch = (completedReportMd?.isEmpty == false)
            || ((detailedAnswerMd?.count ?? 0) >= 40)
        let trimmedFreshQuery = freshDataQuery?.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveFreshQuery: String? = (trimmedFreshQuery?.isEmpty == false)
            ? trimmedFreshQuery
            : (hasSubstantiveResearch ? nil : item.title)

        let fallbackSeed: WhitePaperReport = {
            if let existing = report, existing.status == .completed,
               !existing.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return existing
            }
            // NEVER fall back to `item.notes` when `effectiveFreshQuery != nil`: short deliverable briefs
            // passed as markdown trick the backend into skipping live Google Search grounding!
            let bodyMd: String
            if hasSubstantiveResearch {
                bodyMd = [
                    detailedAnswerMd,
                    item.condensedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines),
                ]
                .compactMap { $0 }
                .first(where: { !$0.isEmpty }) ?? ""
            } else {
                bodyMd = ""
            }
            let wc = max(1, bodyMd.split(whereSeparator: \.isWhitespace).count)
            return WhitePaperReport(
                id: targetReportId,
                userId: cloudSettings.userId,
                actionItemId: item.id,
                query: item.title,
                title: item.title,
                abstract: hasSubstantiveResearch ? (item.condensedAnswer ?? String(bodyMd.prefix(280))) : "",
                markdown: hasSubstantiveResearch ? bodyMd : "",
                sources: hasSubstantiveResearch ? (item.sources ?? []) : [],
                style: chosenStyle,
                status: .completed,
                stageLabel: "Complete",
                progressPercent: 100,
                wordCount: wc,
                estimatedReadMinutes: max(1, Int((Double(wc) / 220.0).rounded(.up)))
            )
        }()

        // Immediate optimistic in-progress update so BOTH ResearchReportSheet and ActionItemCard flip instantaneously
        let rollbackRequest = accountSession.request(for: cloudSettings)
        let previousReport = whitePaperReports[targetReportId]
        let previousItem = actionItems.first(where: { $0.id == item.id })
        let initialSheetStatus: WhitePaperSheetStatus = effectiveFreshQuery != nil ? .researching : .queued
        var optimisticReport = previousReport ?? fallbackSeed
        optimisticReport.googleSheetStatus = initialSheetStatus
        optimisticReport.googleSheetProgress = 6
        optimisticReport.googleSheetStage = effectiveFreshQuery != nil
            ? "Gathering verified data via Google Search..."
            : "Starting Google Sheets Studio..."
        optimisticReport.googleSheetError = nil
        whitePaperReports[targetReportId] = optimisticReport
        if var optItem = previousItem {
            optItem.googleSheetStatus = initialSheetStatus
            optItem.googleSheetProgress = 6
            optItem.error = nil
            if optItem.status == .failed { optItem.status = .pending }
            replaceItem(optItem)
        }

        do {
            let updated = try await performAuthedCloudCall {
                try await self.api.startWhitePaperGoogleSheet(
                    reportId: targetReportId,
                    style: chosenStyle,
                    freshDataQuery: effectiveFreshQuery,
                    force: force,
                    fallbackReport: fallbackSeed
                )
            }
            if isStandaloneBrief {
                applyBriefSheetReport(updated, itemId: item.id)
            } else {
                applyFetchedWhitePaper(updated, itemId: item.id)
            }
            if updated.isGeneratingGoogleSheet {
                MeekerHaptics.lightTap()
                showToast(
                    effectiveFreshQuery != nil
                        ? "Researching data & building Google Sheet..."
                        : "Building structured Google Sheet with formulas..."
                )
                startPollingGoogleSheet(reportId: updated.id, itemId: item.id, isStandaloneBrief: isStandaloneBrief)
            } else if updated.hasCompletedGoogleSheet {
                MeekerHaptics.actionApproved()
                showToast("Google Sheet saved to Meeker Sheets!")
            }
        } catch {
            rollbackOptimisticStudioMutation(
                request: rollbackRequest,
                targetItemID: item.id,
                reportID: targetReportId,
                previousReport: previousReport,
                previousItem: previousItem,
                emitWarningHaptic: true
            )
            throw error
        }
    }

    /// Launches a standalone grounded data-research + multi-tab Google Sheet job ("find me this data & make a sheet").
    func startStandaloneGoogleSheet(
        query: String,
        style: ReportStyle? = nil,
        actionItemId: String? = nil
    ) async throws -> ActionItem {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw MeekerAPIError.httpError(400, "Enter a topic or dataset to research.")
        }
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession(forceRefresh: cloudSettings.needsGoogleTokenRefresh())
        if (cloudSettings.googleAccessToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await signInWithGoogle()
            await ensureFirebaseAuthSession()
        }
        guard let gToken = cloudSettings.googleAccessToken, !gToken.isEmpty else {
            throw MeekerAPIError.httpError(401, "Connect your Google account in Settings to create Google Sheets.")
        }
        let chosenStyle = style ?? preferences.reportStyle
        let result = try await performAuthedCloudCall {
            try await self.api.startStandaloneGoogleSheet(
                query: trimmed,
                style: chosenStyle,
                actionItemId: actionItemId
            )
        }
        replaceItem(result.item)
        applyBriefSheetReport(result.report, itemId: result.item.id)
        MeekerHaptics.actionApproved()
        showToast("Researching data & building Google Sheet...")
        startPollingGoogleSheet(reportId: result.report.id, itemId: result.item.id, isStandaloneBrief: true)
        return result.item
    }

    private func startPollingGoogleSheet(reportId: String, itemId: String, isStandaloneBrief: Bool) {
        registerPollTask(channel: .googleSheet, targetId: reportId) { [weak self] token, bgKey in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(250)
            var lastETag: String?
            while Date() < deadline {
                if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                try? await Task.sleep(for: self.adaptivePollInterval(fast: .seconds(2.5)))
                if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                do {
                    guard let remote = try await self.pollWhitePaperReportIfModified(reportId: reportId, lastETag: &lastETag) else {
                        continue
                    }
                    if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                    if isStandaloneBrief {
                        self.applyBriefSheetReport(remote, itemId: itemId)
                    } else {
                        self.applyFetchedWhitePaper(remote, itemId: itemId)
                    }
                    if remote.hasCompletedGoogleSheet {
                        MeekerHaptics.actionApproved()
                        MeekerNotificationManager.shared.notifyGoogleSheetReady(
                            report: remote,
                            enabled: self.preferences.enableCompletionNotifications
                        )
                        let tabs = remote.googleSheetTabCount ?? 2
                        self.showToast("Google Sheet ready (\(tabs) tabs saved in Meeker Sheets)!")
                        return
                    }
                    if remote.googleSheetStatus == .failed {
                        MeekerHaptics.warning()
                        MeekerNotificationManager.shared.notifyJobFailed(
                            title: "Google Sheet Failed",
                            detail: "\(remote.title): \(remote.googleSheetError ?? "Could not create spreadsheet.")",
                            itemId: itemId,
                            enabled: self.preferences.enableCompletionNotifications
                        )
                        self.showToast("Google Sheet failed: \(remote.googleSheetError ?? "Unknown error")")
                        return
                    }
                } catch {
                    // Keep polling through brief network hiccups
                }
            }
        }
    }

    /// Pure read-only lookup for SwiftUI views (never mutates `@Observable` state or hits disk in `View.body`).
    /// Keeps at most one `WhitePaperReport?` on the stack at a time to stay well below arm64 stack limits.
    @inline(never)
    func googleSlidesReport(for item: ActionItem) -> WhitePaperReport? {
        let briefId = Self.briefSlidesReportId(for: item.id)
        if let wpId = item.whitePaperId, reportIsCompleted(id: wpId) {
            if reportHasGoogleSlidesActivity(id: wpId) {
                return memoryReportLookup(id: wpId)
            }
            if reportHasGoogleSlidesActivity(id: briefId) {
                return memoryReportLookup(id: briefId)
            }
            return memoryReportLookup(id: wpId)
        }
        return memoryReportLookup(id: briefId)
    }

    /// Generates an executive Google Slides Studio v2 deck (15 curated 16:9 layouts, 2-pass SCQA critic,
    /// Visual Art Bible + Nano Banana artwork, on-demand 2400px charts, Multimodal Vision QA & speaker notes).
    func startGoogleSlidesDeck(
        for item: ActionItem,
        report: WhitePaperReport? = nil,
        style: ReportStyle? = nil,
        visualTheme: String? = nil,
        createNewVariant: Bool? = nil,
        deckMode: SlideDeckMode? = nil,
        targetSlideCount: Int? = nil,
        audience: String? = nil,
        instructions: String? = nil,
        force: Bool = false
    ) async throws {
        try requireSourceScope(item, origin: report?.effectiveOriginKind)
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession(forceRefresh: cloudSettings.needsGoogleTokenRefresh())

        let chosenStyle = style ?? report?.style ?? preferences.reportStyle
        let trimmedTheme = visualTheme?.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosenTheme: String? = (trimmedTheme?.isEmpty == false)
            ? trimmedTheme
            : preferences.defaultSlidesThemeId
        let effectiveSlideCount = targetSlideCount ?? item.requestedSlideCount
        let effectiveAudience = audience ?? item.deliverableAudience
        let effectiveInstructions = instructions ?? item.deliverableInstructions
        let isStandaloneBrief = (report == nil || report?.status != .completed)
        let targetReportId = isStandaloneBrief ? Self.briefSlidesReportId(for: item.id) : report!.id
        let hasSubstantiveResearch = (report?.status == .completed && !(report?.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true))
            || !(item.detailedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let freshTopicQuery: String? = hasSubstantiveResearch ? nil : item.title

        let fallbackSeed: WhitePaperReport? = {
            if let existing = report, existing.status == .completed,
               !existing.markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return existing
            }
            // Only hydrate from real completed research (`detailedAnswer`), NEVER from `item.notes`
            // (passing a short deliverable brief as `markdown` skips fresh Stage 0 Google Search grounding!).
            guard let bodyMd = item.detailedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines),
                  bodyMd.count >= 40 else {
                return nil
            }
            let wc = max(1, bodyMd.split(whereSeparator: \.isWhitespace).count)
            return WhitePaperReport(
                id: targetReportId,
                userId: cloudSettings.userId,
                actionItemId: item.id,
                query: item.title,
                title: item.title,
                abstract: item.condensedAnswer ?? String(bodyMd.prefix(280)),
                markdown: bodyMd,
                sources: item.sources ?? [],
                style: chosenStyle,
                status: .completed,
                stageLabel: "Complete",
                progressPercent: 100,
                wordCount: wc,
                estimatedReadMinutes: max(1, Int((Double(wc) / 220.0).rounded(.up)))
            )
        }()

        // Immediate optimistic in-progress update so BOTH ResearchReportSheet and ActionItemCard flip instantaneously
        let rollbackRequest = accountSession.request(for: cloudSettings)
        let previousReport = whitePaperReports[targetReportId]
        let previousItem = actionItems.first(where: { $0.id == item.id })
        let countPrefix = effectiveSlideCount.map { "\($0)-slide " } ?? ""
        var optimisticReport = previousReport ?? fallbackSeed ?? WhitePaperReport(
            id: targetReportId,
            userId: cloudSettings.userId,
            actionItemId: item.id,
            query: item.title,
            title: item.title,
            abstract: item.condensedAnswer ?? "",
            markdown: item.detailedAnswer ?? "",
            sources: item.sources ?? [],
            style: chosenStyle,
            status: .completed,
            stageLabel: "Complete",
            progressPercent: 100
        )
        optimisticReport.googleSlidesStatus = .queued
        optimisticReport.googleSlidesProgress = 5
        if let chosenTheme, !chosenTheme.isEmpty {
            optimisticReport.googleSlidesThemeId = chosenTheme
        }
        let slidesThemeShortName = chosenTheme.flatMap { VisualThemePreset.find($0)?.shortName }
        optimisticReport.googleSlidesStage = slidesThemeShortName.map {
            "Starting \(countPrefix)\($0) Slides Studio..."
        } ?? "Starting \(countPrefix)Slides Studio..."
        optimisticReport.googleSlidesError = nil
        whitePaperReports[targetReportId] = optimisticReport
        if var optItem = previousItem {
            optItem.googleSlidesStatus = .queued
            optItem.googleSlidesProgress = 5
            optItem.error = nil
            if optItem.status == .failed { optItem.status = .pending }
            replaceItem(optItem)
        }

        do {
            let updated = try await performAuthedCloudCall {
                try await self.api.startWhitePaperGoogleSlides(
                    reportId: targetReportId,
                    style: chosenStyle,
                    deckMode: deckMode,
                    targetSlideCount: effectiveSlideCount,
                    audience: effectiveAudience,
                    instructions: effectiveInstructions,
                    freshTopicQuery: freshTopicQuery,
                    force: force,
                    fallbackReport: fallbackSeed,
                    visualTheme: chosenTheme,
                    createNewVariant: createNewVariant
                )
            }
            if isStandaloneBrief {
                applyBriefSlidesReport(updated, itemId: item.id)
            } else {
                applyFetchedWhitePaper(updated, itemId: item.id)
            }
            if updated.isGeneratingGoogleSlides {
                MeekerHaptics.lightTap()
                let countLabel = effectiveSlideCount.map { "\($0)-slide " } ?? ""
                showToast(
                    createNewVariant == true
                        ? "Building new \(countLabel)slide deck variant..."
                        : "Building \(countLabel)slide deck with Nano Banana visuals..."
                )
                startPollingGoogleSlides(reportId: updated.id, itemId: item.id, isStandaloneBrief: isStandaloneBrief)
            } else if updated.hasCompletedGoogleSlides {
                MeekerHaptics.actionApproved()
                showToast("Slide deck ready!")
            }
        } catch {
            rollbackOptimisticStudioMutation(
                request: rollbackRequest,
                targetItemID: item.id,
                reportID: targetReportId,
                previousReport: previousReport,
                previousItem: previousItem,
                emitWarningHaptic: true
            )
            throw error
        }
    }

    private func startPollingGoogleSlides(reportId: String, itemId: String, isStandaloneBrief: Bool) {
        registerPollTask(channel: .googleSlides, targetId: reportId) { [weak self] token, bgKey in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(1800)
            var lastETag: String?
            while Date() < deadline {
                if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                try? await Task.sleep(for: self.adaptivePollInterval(fast: .seconds(2.5)))
                if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                do {
                    guard let remote = try await self.pollWhitePaperReportIfModified(reportId: reportId, lastETag: &lastETag) else {
                        continue
                    }
                    if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                    if isStandaloneBrief {
                        self.applyBriefSlidesReport(remote, itemId: itemId)
                    } else {
                        self.applyFetchedWhitePaper(remote, itemId: itemId)
                    }
                    if remote.hasCompletedGoogleSlides {
                        MeekerHaptics.actionApproved()
                        MeekerNotificationManager.shared.notifyGoogleSlidesReady(
                            report: remote,
                            enabled: self.preferences.enableCompletionNotifications
                        )
                        let slideCount = remote.googleSlidesCount ?? 10
                        self.showToast("Slide deck ready (\(slideCount) slides)!")
                        return
                    }
                    if remote.googleSlidesStatus == .failed {
                        MeekerHaptics.warning()
                        MeekerNotificationManager.shared.notifyJobFailed(
                            title: "Google Slides Failed",
                            detail: "\(remote.title): \(remote.googleSlidesError ?? "Could not create presentation.")",
                            itemId: itemId,
                            enabled: self.preferences.enableCompletionNotifications
                        )
                        self.showToast("Google Slides failed: \(remote.googleSlidesError ?? "Unknown error")")
                        return
                    }
                } catch {
                    // Keep polling through transient network hiccups
                }
            }
        }
    }

    /// Surgically refines an existing Google Slides presentation in place (or into a new variant deck).
    func refineGoogleSlidesDeck(
        for item: ActionItem,
        report: WhitePaperReport,
        instructions: String,
        style: ReportStyle? = nil,
        visualTheme: String? = nil,
        createNewVariant: Bool? = nil,
        deckMode: SlideDeckMode? = nil,
        targetSlideCount: Int? = nil
    ) async throws {
        try requireSourceScope(item, origin: report.effectiveOriginKind)
        let trimmed = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return }
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession(forceRefresh: cloudSettings.needsGoogleTokenRefresh())
        let trimmedTheme = visualTheme?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTheme: String? = (trimmedTheme?.isEmpty == false) ? trimmedTheme : nil
        let isStandaloneBrief = report.id == Self.briefSlidesReportId(for: item.id)
        let rollbackRequest = accountSession.request(for: cloudSettings)
        let previousReport = whitePaperReports[report.id]
        let previousItem = actionItems.first(where: { $0.id == item.id })
        var optimistic = report
        optimistic.googleSlidesStatus = .planning
        optimistic.googleSlidesProgress = 8
        if let cleanTheme { optimistic.googleSlidesThemeId = cleanTheme }
        optimistic.googleSlidesStage = createNewVariant == true
            ? "Creating new Google Slides variant..."
            : "Refining Google Slides deck..."
        optimistic.googleSlidesError = nil
        whitePaperReports[report.id] = optimistic
        if var optItem = previousItem {
            optItem.googleSlidesStatus = .planning
            optItem.googleSlidesProgress = 8
            replaceItem(optItem)
        }
        do {
            let updated = try await performAuthedCloudCall {
                try await self.api.refineWhitePaperGoogleSlides(
                    reportId: report.id,
                    instructions: trimmed,
                    style: style,
                    deckMode: deckMode,
                    targetSlideCount: targetSlideCount,
                    visualTheme: cleanTheme,
                    createNewVariant: createNewVariant
                )
            }
            if isStandaloneBrief {
                applyBriefSlidesReport(updated, itemId: item.id)
            } else {
                applyFetchedWhitePaper(updated, itemId: item.id)
            }
            MeekerHaptics.lightTap()
            showToast(
                createNewVariant == true
                    ? "Creating new Google Slides variant..."
                    : "Refining Google Slides deck in place..."
            )
            startPollingGoogleSlides(reportId: updated.id, itemId: item.id, isStandaloneBrief: isStandaloneBrief)
        } catch {
            rollbackOptimisticStudioMutation(
                request: rollbackRequest,
                targetItemID: item.id,
                reportID: report.id,
                previousReport: previousReport,
                previousItem: previousItem
            )
            throw error
        }
    }

    /// Convenience non-throwing `reportId` overload for refining a Google Slides deck.
    func refineGoogleSlidesDeck(
        for item: ActionItem,
        reportId: String,
        instructions: String,
        style: ReportStyle? = nil,
        visualTheme: String? = nil,
        createNewVariant: Bool? = nil,
        deckMode: SlideDeckMode? = nil,
        targetSlideCount: Int? = nil
    ) async {
        let rollbackRequest = accountSession.request(for: cloudSettings)
        let previousItemID = actionItems.first(where: { $0.id == item.id })?.id
        let resolvedReport = whitePaperReports[reportId]
            ?? wpCache.loadReport(reportId: reportId)
            ?? googleSlidesReport(for: item)
            ?? WhitePaperReport(
                id: reportId,
                userId: cloudSettings.userId,
                actionItemId: item.id,
                query: item.title,
                title: item.title,
                style: style ?? preferences.reportStyle,
                status: .completed
            )
        do {
            try await refineGoogleSlidesDeck(
                for: item,
                report: resolvedReport,
                instructions: instructions,
                style: style,
                visualTheme: visualTheme,
                createNewVariant: createNewVariant,
                deckMode: deckMode,
                targetSlideCount: targetSlideCount
            )
        } catch {
            rollbackOptimisticStudioMutation(
                request: rollbackRequest,
                previousItemID: previousItemID,
                targetItemID: item.id,
                emitWarningHaptic: true,
                toastMessage: "Slide deck refinement failed: \(error.localizedDescription)"
            )
        }
    }

    /// Downloads (or returns cached) standalone offline-capable 16:9 HTML5 native slide deck file URL.
    func ensureNativeSlidesHTMLCached(reportId: String, variantId: String, forceRefresh: Bool = false) async throws -> (indexURL: URL, bundleDir: URL) {
        let cache = ParallaxStoryCache.shared
        let bundleDir = cache.slidesDirectory(reportId: reportId, variantId: variantId)
        if !forceRefresh {
            let cached = await Task.detached(priority: .userInitiated) {
                cache.cachedSlidesHTMLURL(reportId: reportId, variantId: variantId)
            }.value
            try Task.checkCancellation()
            if let cached {
                return (cached, bundleDir)
            }
        }
        await ensureFirebaseAuthSession()
        try Task.checkCancellation()
        let htmlData = try await performAuthedCloudCall {
            try await self.api.downloadNativeSlidesHTML(reportId: reportId, variantId: variantId)
        }
        try Task.checkCancellation()
        let saved = try await Task.detached(priority: .userInitiated) {
            try cache.writeSlidesHTML(reportId: reportId, variantId: variantId, data: htmlData)
        }.value
        try Task.checkCancellation()
        return (saved, bundleDir)
    }

    /// Downloads printable 2-up speaker-notes handout HTML for a slide variant.
    func fetchNativeSlidesHandoutHTML(reportId: String, variantId: String) async throws -> String {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.downloadNativeSlidesHandoutHTML(reportId: reportId, variantId: variantId)
        }
    }

    /// Downloads editable PowerPoint (.pptx) binary to a temporary file URL for sharing / Files export.
    func exportNativeSlidesPPTXFile(reportId: String, variantId: String, title: String) async throws -> URL {
        await ensureFirebaseAuthSession()
        let downloaded = try await performAuthedCloudCall {
            try await self.api.downloadNativeSlidesPPTX(reportId: reportId, variantId: variantId)
        }
        let safeName = downloaded.fileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "\(ResearchMarkdownHTMLConverter.suggestedPDFFilename(for: title).replacingOccurrences(of: ".pdf", with: "")).pptx"
            : downloaded.fileName
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("MeekerPPTXExports", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = dir.appendingPathComponent(safeName)
        try downloaded.data.write(to: dest, options: .atomic)
        return dest
    }

    /// 1-tap sync of an existing standalone native slide variant to Google Slides in Google Drive.
    func syncNativeSlidesToGoogleSlides(reportId: String, variantId: String) async throws -> String {
        await ensureFirebaseAuthSession(forceRefresh: cloudSettings.needsGoogleTokenRefresh())
        if (cloudSettings.googleAccessToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await signInWithGoogle()
            await ensureFirebaseAuthSession()
        }
        guard let gToken = cloudSettings.googleAccessToken, !gToken.isEmpty else {
            throw MeekerAPIError.httpError(401, "Connect your Google account in Settings to sync to Google Slides.")
        }
        let result = try await performAuthedCloudCall {
            try await self.api.syncSlidesVariantToGoogleSlides(reportId: reportId, variantId: variantId)
        }
        applyFetchedWhitePaper(result.report, itemId: result.report.actionItemId)
        MeekerHaptics.actionApproved()
        showToast("Synced to Google Slides!")
        return result.slidesUrl
    }

    /// Runs an on-demand Narrative Critique against a generated Google Slides deck for a targeted coaching preset.
    func critiqueGoogleSlides(
        for item: ActionItem,
        report: WhitePaperReport,
        preset: SlideCritiquePreset
    ) async throws -> SlideCritiqueResponse {
        await ensureFirebaseAuthSession()
        let response = try await performAuthedCloudCall {
            try await self.api.critiqueWhitePaperSlides(
                reportId: report.id,
                preset: preset,
                fallbackReport: report
            )
        }
        MeekerHaptics.lightTap()
        return response
    }

    /// Surgically refines an existing Google Sheet in place (keeping the same Drive link).
    func refineGoogleSheet(
        for item: ActionItem,
        report: WhitePaperReport,
        instructions: String,
        style: ReportStyle? = nil
    ) async throws {
        try requireSourceScope(item, origin: report.effectiveOriginKind)
        let trimmed = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return }
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession(forceRefresh: cloudSettings.needsGoogleTokenRefresh())
        let isStandaloneBrief = report.id == Self.briefSheetReportId(for: item.id)
        let rollbackRequest = accountSession.request(for: cloudSettings)
        let previousReport = whitePaperReports[report.id]
        let previousItem = actionItems.first(where: { $0.id == item.id })
        var optimistic = report
        optimistic.googleSheetStatus = .structuring
        optimistic.googleSheetProgress = 8
        optimistic.googleSheetStage = "Refining Google Sheet..."
        optimistic.googleSheetError = nil
        whitePaperReports[report.id] = optimistic
        if var optItem = previousItem {
            optItem.googleSheetStatus = .structuring
            optItem.googleSheetProgress = 8
            replaceItem(optItem)
        }
        do {
            let updated = try await performAuthedCloudCall {
                try await self.api.refineWhitePaperGoogleSheet(
                    reportId: report.id,
                    instructions: trimmed,
                    style: style
                )
            }
            if isStandaloneBrief {
                applyBriefSheetReport(updated, itemId: item.id)
            } else {
                applyFetchedWhitePaper(updated, itemId: item.id)
            }
            MeekerHaptics.lightTap()
            showToast("Updating Google Sheet in place...")
            startPollingGoogleSheet(reportId: updated.id, itemId: item.id, isStandaloneBrief: isStandaloneBrief)
        } catch {
            rollbackOptimisticStudioMutation(
                request: rollbackRequest,
                targetItemID: item.id,
                reportID: report.id,
                previousReport: previousReport,
                previousItem: previousItem
            )
            throw error
        }
    }

    func fetchWorkbookSpec(
        reportId: String,
        variantId: String? = nil
    ) async throws -> WorkbookSpecResponse {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.fetchWorkbookSpec(reportId: reportId, variantId: variantId)
        }
    }

    func exportWorkbookFile(
        reportId: String,
        title: String,
        format: String = "xlsx",
        variantId: String? = nil,
        tabIndex: Int = 0
    ) async throws -> URL {
        await ensureFirebaseAuthSession()
        let data = try await performAuthedCloudCall {
            try await self.api.downloadWorkbookExport(
                reportId: reportId,
                format: format,
                variantId: variantId,
                tabIndex: tabIndex
            )
        }
        let cleanTitle = title
            .replacingOccurrences(of: #"[^A-Za-z0-9_-]+"#, with: "-", options: .regularExpression)
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let baseName = cleanTitle.isEmpty ? "Meeker-Workbook" : String(cleanTitle.prefix(64))
        let ext = format.lowercased() == "csv" ? "csv" : "xlsx"
        let outURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(baseName)-\(UUID().uuidString.prefix(6)).\(ext)")
        try data.write(to: outURL, options: .atomic)
        return outURL
    }

    func syncWorkbookToGoogleSheets(
        reportId: String,
        variantId: String? = nil
    ) async throws -> WorkbookSyncResponse {
        await ensureFirebaseAuthSession(forceRefresh: cloudSettings.needsGoogleTokenRefresh())
        if (cloudSettings.googleAccessToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await signInWithGoogle()
            await ensureFirebaseAuthSession()
        }
        guard let gToken = cloudSettings.googleAccessToken, !gToken.isEmpty else {
            throw MeekerAPIError.httpError(401, "Connect your Google account in Settings to sync to Google Sheets.")
        }
        let response = try await performAuthedCloudCall {
            try await self.api.syncWorkbookToGoogleSheets(reportId: reportId, variantId: variantId)
        }
        applyFetchedWhitePaper(response.report, itemId: response.report.actionItemId)
        MeekerHaptics.actionApproved()
        showToast("Synced to Google Sheets!")
        return response
    }

    /// Surgically refines an existing completed White Paper from voice or text instructions.
    func refineWhitePaper(
        for item: ActionItem,
        report: WhitePaperReport,
        instructions: String,
        style: ReportStyle? = nil
    ) async throws {
        try requireSourceScope(item, origin: report.effectiveOriginKind)
        let trimmed = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 3 else { return }
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()
        let rollbackRequest = accountSession.request(for: cloudSettings)
        let previousReport = whitePaperReports[report.id]
        let previousItem = actionItems.first(where: { $0.id == item.id })
        var optimistic = report
        optimistic.status = .writing
        optimistic.progressPercent = 12
        optimistic.stageLabel = "Refining white paper..."
        optimistic.error = nil
        whitePaperReports[report.id] = optimistic
        if var optItem = previousItem {
            optItem.whitePaperStatus = .writing
            optItem.whitePaperProgress = 12
            optItem.whitePaperStage = "Refining white paper..."
            replaceItem(optItem)
        }
        do {
            let updated = try await performAuthedCloudCall {
                try await self.api.refineWhitePaper(
                    reportId: report.id,
                    instructions: trimmed,
                    style: style
                )
            }
            applyFetchedWhitePaper(updated, itemId: item.id)
            invalidateCachedFullAudio(for: updated)
            MeekerHaptics.lightTap()
            showToast("Refining white paper...")
            startPollingWhitePaper(reportId: updated.id, itemId: item.id)
        } catch {
            rollbackOptimisticStudioMutation(
                request: rollbackRequest,
                targetItemID: item.id,
                reportID: report.id,
                previousReport: previousReport,
                previousItem: previousItem
            )
            throw error
        }
    }

    /// A preview belongs only to the open editor. Keep it out of report state and the offline cache.
    func previewImmersivePodcast(
        report: WhitePaperReport,
        podcastStyle: PodcastStyle,
        immersive: ImmersivePodcastSettings
    ) async throws -> Data {
        try await performAuthedCloudCall {
            try Task.checkCancellation()
            return try await self.api.previewImmersivePodcast(
                reportId: report.id,
                podcastStyle: podcastStyle,
                immersive: immersive,
                fallbackReport: report
            )
        }
    }

    /// Starts or refreshes a full-length audiobook or podcast.
    func startFullWhitePaperAudio(
        report: WhitePaperReport,
        format: AudioProductionFormat = .audiobook,
        podcastStyle: PodcastStyle? = nil,
        cohostVoiceName: String? = nil,
        immersive: ImmersivePodcastSettings? = nil,
        force: Bool = false
    ) async throws {
        if preferences.enableCompletionNotifications {
            await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
        }
        await ensureFirebaseAuthSession()
        let isPodcast = format != .audiobook
        let settings = format == .immersive ? (immersive ?? ImmersivePodcastSettings()) : nil
        let host = settings?.cast.first?.voiceName ?? preferences.voiceName
        let resolvedPodcastStyle: PodcastStyle? = isPodcast ? (podcastStyle ?? .conversational) : nil
        let trimmedCohost = settings?.cast.dropFirst().first?.voiceName
            ?? cohostVoiceName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedCohost: String? = isPodcast ? ((trimmedCohost?.isEmpty == false) ? trimmedCohost : nil) : nil
        let stage = isPodcast ? "Scripting \(format.displayName)…" : "Preparing full-paper narration (\(host))…"

        let rollbackRequest = accountSession.request(for: cloudSettings)
        let previousReport = whitePaperReports[report.id]
        let previousItem = actionItems.first(where: { $0.id == report.actionItemId })
        var optimistic = report
        optimistic.fullAudioStatus = .queued
        optimistic.fullAudioProgress = 4
        optimistic.fullAudioFormat = format
        optimistic.fullAudioVoiceName = host
        optimistic.fullAudioPodcastStyle = resolvedPodcastStyle
        optimistic.fullAudioCohostVoiceName = resolvedCohost
        optimistic.fullAudioImmersive = settings
        optimistic.fullAudioStage = stage
        optimistic.fullAudioError = nil
        whitePaperReports[report.id] = optimistic
        if var optItem = previousItem {
            optItem.fullAudioStatus = .queued
            optItem.fullAudioProgress = 4
            optItem.fullAudioFormat = format
            replaceItem(optItem)
        }
        do {
            let updated = try await performAuthedCloudCall {
                try await self.api.startWhitePaperFullAudio(
                    reportId: report.id,
                    voiceName: host,
                    format: format,
                    podcastStyle: resolvedPodcastStyle,
                    cohostVoiceName: resolvedCohost,
                    immersive: settings,
                    force: force,
                    fallbackReport: report
                )
            }
            applyFetchedWhitePaper(updated, itemId: report.actionItemId)
            if updated.isGeneratingFullAudio {
                MeekerHaptics.lightTap()
                showToast(stage)
                startPollingFullAudio(reportId: updated.id, itemId: report.actionItemId)
            } else if updated.hasCompletedFullAudio {
                _ = try? await downloadFullWhitePaperAudioFile(report: updated, variantId: updated.audioActiveVariantId)
                MeekerHaptics.actionApproved()
            }
        } catch {
            rollbackOptimisticStudioMutation(
                request: rollbackRequest,
                targetItemID: report.actionItemId,
                reportID: report.id,
                previousReport: previousReport,
                previousItem: previousItem,
                emitWarningHaptic: true
            )
            throw error
        }
    }

    /// Downloads (or returns cached) full white paper M4A/WAV file for a specific audio edition.
    func downloadFullWhitePaperAudioFile(report: WhitePaperReport, variantId: String? = nil) async throws -> URL {
        let accountGen = accountSession.generation
        let diskGen = mediaDiskGeneration.current()
        let genBox = mediaDiskGeneration
        let matchedVariant = variantId.flatMap { vid in
            report.resolvedAudioVariants.first(where: { $0.id == vid || $0.assetId == vid })
        } ?? report.resolvedAudioVariants.last
        let resolvedVariantId = matchedVariant?.id ?? variantId
        let localURL = fullAudioDiskURL(for: report, variant: matchedVariant)
        if (matchedVariant?.fileName ?? report.fullAudioFileName) != nil {
            let expectedByteSize = matchedVariant?.byteSize ?? report.fullAudioByteSize
            let cachedHit: Bool = await withCheckedContinuation { continuation in
                mediaDiskQueue.async {
                    guard genBox.current() == diskGen else {
                        continuation.resume(returning: false)
                        return
                    }
                    let fm = FileManager.default
                    guard fm.fileExists(atPath: localURL.path),
                          let attrs = try? fm.attributesOfItem(atPath: localURL.path),
                          let size = attrs[.size] as? Int,
                          size > 512,
                          expectedByteSize.map({ $0 == size }) ?? true else {
                        continuation.resume(returning: false)
                        return
                    }
                    continuation.resume(returning: true)
                }
            }
            guard accountSession.generation == accountGen, mediaDiskGeneration.current() == diskGen else {
                throw CancellationError()
            }
            if cachedHit {
                return localURL
            }
        }
        await ensureFirebaseAuthSession()
        guard accountSession.generation == accountGen, mediaDiskGeneration.current() == diskGen else {
            throw CancellationError()
        }
        let downloaded = try await performAuthedCloudCall {
            try await self.api.downloadWhitePaperFullAudio(reportId: report.id, variantId: resolvedVariantId)
        }
        try Task.checkCancellation()
        guard accountSession.generation == accountGen, mediaDiskGeneration.current() == diskGen else {
            throw CancellationError()
        }
        // Summary-only reports don't know the rendered filename or the actual codec yet.
        let finalURL = fullAudioDiskURL(for: report, variant: matchedVariant, responseName: downloaded.fileName)
        let dir = finalURL.deletingLastPathComponent()
        let audioData = downloaded.data
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            mediaDiskQueue.async {
                guard genBox.current() == diskGen else {
                    continuation.resume(throwing: CancellationError())
                    return
                }
                do {
                    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                    try audioData.write(to: finalURL, options: AppleDataProtection.cacheWriteOptions)
                    AppleDataProtection.applyProtection(to: finalURL, excludeFromBackup: true)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
        guard accountSession.generation == accountGen, mediaDiskGeneration.current() == diskGen else {
            throw CancellationError()
        }
        MeekerMediaCache.shared.scheduleDiskPrune(
            directory: fullAudioRootDirectoryURL(),
            maxBytes: MeekerMediaCache.maxAudioDiskBytes
        )
        return finalURL
    }

    /// Fetches interactive chapters and millisecond-aligned transcript turns for an audio edition.
    func fetchFullWhitePaperAudioTranscript(
        reportId: String,
        variantId: String? = nil
    ) async throws -> AudioTranscriptPayload {
        await ensureFirebaseAuthSession()
        return try await performAuthedCloudCall {
            try await self.api.fetchWhitePaperAudioTranscript(reportId: reportId, variantId: variantId)
        }
    }

    private func fullAudioRootDirectoryURL() -> URL {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return caches.appendingPathComponent("MeekerFullAudio", isDirectory: true)
    }

    private func fullAudioDiskURL(
        for report: WhitePaperReport,
        variant: AudioVariant? = nil,
        responseName: String? = nil
    ) -> URL {
        let safeId = report.id.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        let safeVariant = (variant?.id ?? "default")
            .replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        let mime = variant?.mimeType ?? report.fullAudioMimeType
        let ext = (mime?.lowercased().contains("wav") == true) ? "wav" : "m4a"
        let formatTag = (variant?.format ?? report.fullAudioFormat ?? .audiobook).shortName
        let defaultStem = ResearchMarkdownHTMLConverter.suggestedPDFFilename(for: report.title)
            .replacingOccurrences(of: ".pdf", with: "")
        let fileName: String = {
            if let raw = variant?.fileName ?? report.fullAudioFileName ?? responseName,
               !raw.isEmpty, raw != ".", raw != "..", !raw.contains("/") {
                return raw
            }
            return "\(defaultStem)-\(formatTag).\(ext)"
        }()
        return fullAudioRootDirectoryURL()
            .appendingPathComponent(safeId, isDirectory: true)
            .appendingPathComponent(safeVariant, isDirectory: true)
            .appendingPathComponent(fileName)
    }

    private func invalidateCachedFullAudio(for report: WhitePaperReport) {
        if AudioBriefPlayer.shared.isActive(id: "full-audio-\(report.id)") {
            AudioBriefPlayer.shared.stop()
        }
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let safeId = report.id.replacingOccurrences(of: #"[^A-Za-z0-9_-]"#, with: "_", options: .regularExpression)
        let dir = caches
            .appendingPathComponent("MeekerFullAudio", isDirectory: true)
            .appendingPathComponent(safeId, isDirectory: true)
        mediaDiskQueue.async {
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private func beginManagedBackgroundTask(key: String) {
        endManagedBackgroundTask(key: key)
        let box = ManagedBackgroundTaskBox()
        let id = UIApplication.shared.beginBackgroundTask(withName: key) { [weak self] in
            let expiredId = box.takeForExpiration()
            if expiredId != .invalid {
                UIApplication.shared.endBackgroundTask(expiredId)
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let current = self.managedBackgroundTasks[key],
                   current.box === box || (expiredId != .invalid && current.id == expiredId) {
                    self.managedBackgroundTasks.removeValue(forKey: key)
                }
            }
        }
        guard id != .invalid else { return }
        if box.store(id) {
            managedBackgroundTasks[key] = (id: id, box: box)
        } else {
            // Expiration handler already ran synchronously before store(id); end now.
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    private func endManagedBackgroundTask(key: String) {
        guard let entry = managedBackgroundTasks.removeValue(forKey: key) else { return }
        let id = entry.box.take()
        if id != .invalid {
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    private func endAllManagedBackgroundTasks() {
        let entries = managedBackgroundTasks
        managedBackgroundTasks.removeAll()
        for entry in entries.values {
            let id = entry.box.take()
            if id != .invalid {
                UIApplication.shared.endBackgroundTask(id)
            }
        }
    }

    private func isPolling(_ channel: PollChannel, id: String) -> Bool {
        pollTasks[PollTaskKey(channel: channel, targetId: id)] != nil
    }

    private func cancelPoll(_ channel: PollChannel, id: String) {
        let key = PollTaskKey(channel: channel, targetId: id)
        let bgKey = channel.bgKey(for: id)
        pollTasks.removeValue(forKey: key)?.cancel()
        pollTokens.removeValue(forKey: bgKey)
        endManagedBackgroundTask(key: bgKey)
    }

    private func registerPollTask(
        channel: PollChannel,
        targetId: String,
        body: @escaping @MainActor (UUID, String) async -> Void
    ) {
        let key = PollTaskKey(channel: channel, targetId: targetId)
        let bgKey = channel.bgKey(for: targetId)
        let token = UUID()
        pollTasks[key]?.cancel()
        pollTokens[bgKey] = token
        beginManagedBackgroundTask(key: bgKey)
        pollTasks[key] = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.pollTokens[bgKey] == token {
                    self.pollTokens.removeValue(forKey: bgKey)
                    self.pollTasks.removeValue(forKey: key)
                    self.endManagedBackgroundTask(key: bgKey)
                }
            }
            await body(token, bgKey)
        }
    }

    private func cancelLiveResearchPollTask(itemId: String) {
        cancelPoll(.liveResearch, id: itemId)
    }

    private func cancelAllPollTasks(forReportId reportId: String) {
        for channel in PollChannel.allCases where channel.isReportScoped {
            cancelPoll(channel, id: reportId)
        }
    }

    /// Conditionally polls a report using the poller's own ETag so unchanged ticks return HTTP 304
    /// with zero body transfer, zero JSON decoding, and zero SwiftUI `@Observable` redraw churn.
    private func pollWhitePaperReportIfModified(
        reportId: String,
        lastETag: inout String?
    ) async throws -> WhitePaperReport? {
        let ifNoneMatch = lastETag
        let response = try await performAuthedCloudCall {
            try await self.api.fetchWhitePaperReportConditional(
                reportId: reportId,
                ifNoneMatch: ifNoneMatch
            )
        }
        if let etag = response.etag {
            lastETag = etag
        }
        if response.notModified {
            return nil
        }
        return response.report
    }

    private func startPollingFullAudio(reportId: String, itemId: String) {
        registerPollTask(channel: .fullAudio, targetId: reportId) { [weak self] token, bgKey in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(1800)
            var lastETag: String?
            while Date() < deadline {
                if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                try? await Task.sleep(for: self.adaptivePollInterval(fast: .seconds(2.5)))
                if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                do {
                    guard let remote = try await self.pollWhitePaperReportIfModified(reportId: reportId, lastETag: &lastETag) else {
                        continue
                    }
                    if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                    self.applyFetchedWhitePaper(remote, itemId: itemId)
                    if remote.hasCompletedFullAudio {
                        _ = try? await self.downloadFullWhitePaperAudioFile(report: remote)
                        guard !Task.isCancelled, self.pollTokens[bgKey] == token else { return }
                        MeekerHaptics.actionApproved()
                        MeekerNotificationManager.shared.notifyFullAudioReady(
                            report: remote,
                            enabled: self.preferences.enableCompletionNotifications
                        )
                        let dur = remote.formattedFullAudioDuration ?? "Ready"
                        let label = (remote.fullAudioFormat ?? .audiobook).displayName
                        self.showToast("\(label) ready (\(dur))!")
                        return
                    }
                    if remote.fullAudioStatus == .failed {
                        MeekerHaptics.warning()
                        let label = (remote.fullAudioFormat ?? .audiobook).displayName
                        MeekerNotificationManager.shared.notifyJobFailed(
                            title: "\(label) Failed",
                            detail: "\(remote.title): \(remote.fullAudioError ?? "Could not narrate audio.")",
                            itemId: itemId,
                            enabled: self.preferences.enableCompletionNotifications
                        )
                        self.showToast("\(label) failed: \(remote.fullAudioError ?? "Unknown error")")
                        return
                    }
                } catch {
                    // Keep polling through transient network hiccups
                }
            }
        }
    }

    private func startPollingWhitePaper(reportId: String, itemId: String) {
        registerPollTask(channel: .whitePaper, targetId: reportId) { [weak self] token, bgKey in
            guard let self else { return }
            let deadline = Date().addingTimeInterval(1800)
            var lastETag: String?
            while Date() < deadline {
                if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                try? await Task.sleep(for: self.adaptivePollInterval(fast: .seconds(2.5)))
                if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                do {
                    guard let remote = try await self.pollWhitePaperReportIfModified(reportId: reportId, lastETag: &lastETag) else {
                        continue
                    }
                    if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                    self.applyFetchedWhitePaper(remote, itemId: itemId)
                    if remote.status == .completed {
                        await self.preloadWhitePaperAssets(for: remote)
                        if let latestItem = self.actionItems.first(where: { $0.id == itemId }) {
                            self.prefetchResearchAudio(for: latestItem, whitePaper: remote)
                        }
                        MeekerHaptics.actionApproved()
                        MeekerNotificationManager.shared.notifyWhitePaperReady(
                            report: remote,
                            enabled: self.preferences.enableCompletionNotifications
                        )
                        let figs = remote.figureAssets.count
                        self.showToast("White Paper ready: \(remote.wordCount) words · \(figs) visuals")
                        return
                    }
                    if remote.status == .failed {
                        MeekerHaptics.warning()
                        MeekerNotificationManager.shared.notifyJobFailed(
                            title: "White Paper Failed",
                            detail: "\(remote.title): \(remote.error ?? "Generation failed.")",
                            itemId: itemId,
                            enabled: self.preferences.enableCompletionNotifications
                        )
                        self.showToast("White Paper failed: \(remote.error ?? "Unknown error")")
                        return
                    }
                } catch {
                    // Transient network hiccup — keep polling cleanly
                }
            }
        }
    }

    private func applyBriefSlidesReport(_ report: WhitePaperReport, itemId: String) {
        whitePaperReports[report.id] = report
        touchWhitePaperReport(report.id)
        wpCache.saveReport(report)

        guard var item = actionItems.first(where: { $0.id == itemId }),
              item.status != .dismissed, item.status != .undone else { return }
        let previous = item
        item.applyArtifactMetadata(from: report, isStandaloneBrief: true)
        replaceItem(item)
        let surfaceChanged = SpotlightIndexBuilder.actionNeedsSurfaceRefresh(from: previous, to: item)
        persistAndReloadWidgets(reloadWidgets: surfaceChanged, indexSpotlight: surfaceChanged)
    }

    private func applyBriefSheetReport(_ report: WhitePaperReport, itemId: String) {
        whitePaperReports[report.id] = report
        touchWhitePaperReport(report.id)
        wpCache.saveReport(report)

        guard var item = actionItems.first(where: { $0.id == itemId }),
              item.status != .dismissed, item.status != .undone else { return }
        let previous = item
        item.applyArtifactMetadata(from: report, isStandaloneBrief: true)
        if !report.abstract.isEmpty && (item.condensedAnswer?.isEmpty ?? true) {
            item.condensedAnswer = report.abstract
        }
        if !report.markdown.isEmpty && (item.detailedAnswer?.isEmpty ?? true) {
            item.detailedAnswer = report.markdown
        }
        if !report.sources.isEmpty && (item.sources?.isEmpty ?? true) {
            item.sources = report.sources
        }
        if report.hasCompletedGoogleSheet {
            item.status = .completed
        }
        replaceItem(item)
        let surfaceChanged = SpotlightIndexBuilder.actionNeedsSurfaceRefresh(from: previous, to: item)
        persistAndReloadWidgets(reloadWidgets: surfaceChanged, indexSpotlight: surfaceChanged)
    }

    private func applyBriefInfographicReport(_ report: WhitePaperReport, itemId: String) {
        whitePaperReports[report.id] = report
        touchWhitePaperReport(report.id)
        wpCache.saveReport(report)

        guard var item = actionItems.first(where: { $0.id == itemId }),
              item.status != .dismissed, item.status != .undone else { return }
        let previous = item
        item.applyArtifactMetadata(from: report, isStandaloneBrief: true)
        if !report.abstract.isEmpty && (item.condensedAnswer?.isEmpty ?? true) {
            item.condensedAnswer = report.abstract
        }
        if !report.markdown.isEmpty && (item.detailedAnswer?.isEmpty ?? true) {
            item.detailedAnswer = report.markdown
        }
        if !report.sources.isEmpty && (item.sources?.isEmpty ?? true) {
            item.sources = report.sources
        }
        if report.hasCompletedInfographic {
            item.status = .completed
            item.error = nil
        } else if report.infographicStatus == .failed {
            if let err = report.infographicError, !err.isEmpty {
                item.error = err
            }
            if item.status == .pending {
                item.status = .failed
            }
        }
        item.updatedAt = report.updatedAt
        replaceItem(item)
        let surfaceChanged = SpotlightIndexBuilder.actionNeedsSurfaceRefresh(from: previous, to: item)
        persistAndReloadWidgets(reloadWidgets: surfaceChanged, indexSpotlight: surfaceChanged)
    }

    private func applyBriefVideoReport(_ report: WhitePaperReport, itemId: String) {
        whitePaperReports[report.id] = report
        touchWhitePaperReport(report.id)
        wpCache.saveReport(report)

        guard var item = actionItems.first(where: { $0.id == itemId }),
              item.status != .dismissed, item.status != .undone else { return }
        let previous = item
        item.applyArtifactMetadata(from: report, isStandaloneBrief: true)
        if !report.abstract.isEmpty && (item.condensedAnswer?.isEmpty ?? true) {
            item.condensedAnswer = report.abstract
        }
        if !report.markdown.isEmpty && (item.detailedAnswer?.isEmpty ?? true) {
            item.detailedAnswer = report.markdown
        }
        if !report.sources.isEmpty && (item.sources?.isEmpty ?? true) {
            item.sources = report.sources
        }
        if report.hasCompletedVideo {
            item.status = .completed
            item.error = nil
        } else if report.videoStatus == .failed {
            if let err = report.videoError, !err.isEmpty {
                item.error = err
            }
            if item.status == .pending {
                item.status = .failed
            }
        }
        item.updatedAt = report.updatedAt
        replaceItem(item)
        let surfaceChanged = SpotlightIndexBuilder.actionNeedsSurfaceRefresh(from: previous, to: item)
        persistAndReloadWidgets(reloadWidgets: surfaceChanged, indexSpotlight: surfaceChanged)
    }

    private func applyFetchedWhitePaper(_ report: WhitePaperReport, itemId: String) {
        whitePaperReports[report.id] = report
        touchWhitePaperReport(report.id)
        wpCache.saveReport(report)

        guard var item = actionItems.first(where: { $0.id == itemId }),
              item.status != .dismissed, item.status != .undone else { return }
        let previous = item
        item.whitePaperId = report.id
        item.whitePaperStatus = report.status
        item.whitePaperStage = report.stageLabel
        item.whitePaperProgress = report.progressPercent
        item.whitePaperFigureCount = report.figureAssets.count
        item.whitePaperWordCount = report.wordCount
        item.applyArtifactMetadata(from: report, isStandaloneBrief: false)
        if let userSources = report.userSources {
            item.userSourceCount = userSources.isEmpty ? nil : userSources.count
        }
        if report.status == .completed {
            item.status = .completed
            if !report.abstract.isEmpty { item.condensedAnswer = report.abstract }
            if !report.markdown.isEmpty { item.detailedAnswer = report.markdown }
            if !report.sources.isEmpty { item.sources = report.sources }
            item.error = nil
        } else if report.status == .failed {
            item.error = report.error
        }
        item.updatedAt = report.updatedAt
        replaceItem(item)
        let surfaceChanged = SpotlightIndexBuilder.actionNeedsSurfaceRefresh(from: previous, to: item)
        persistAndReloadWidgets(reloadWidgets: surfaceChanged, indexSpotlight: surfaceChanged)
    }

    func refreshLocalConflicts() {
        let hasCalendarEvents = actionItems.contains {
            $0.kind == .calendarEvent && $0.status != .dismissed && $0.status != .undone
        }
        guard hasCalendarEvents else { return }
        conflictRefreshTask?.cancel()
        conflictRefreshTask = Task(priority: .utility) { [weak self] in
            let now = Date()
            let horizon = Calendar.current.date(byAdding: .day, value: 14, to: now) ?? now.addingTimeInterval(14 * 86_400)
            let appleBlocks = await EventKitBridge.shared.busyBlocks(from: now.addingTimeInterval(-86_400), to: horizon)
            guard !Task.isCancelled, let self else { return }

            let itemsSnapshot = self.actionItems
            for idx in itemsSnapshot.indices {
                let item = itemsSnapshot[idx]
                guard item.kind == .calendarEvent, item.status != .dismissed, item.status != .undone else { continue }
                let localBlocks = ScheduleConflictEngine.busyBlocks(from: itemsSnapshot.filter { $0.status == .scheduled }, excludingId: item.id)
                let filteredApple = ScheduleConflictEngine.excludingSource(appleBlocks, identifier: item.appleEventId)
                let assessment = ScheduleConflictEngine.detectConflict(for: item, against: localBlocks + filteredApple)
                if let currentIdx = self.actionItems.firstIndex(where: { $0.id == item.id }),
                   self.actionItems[currentIdx].conflictWarning != assessment?.warning {
                    self.actionItems[currentIdx].conflictWarning = assessment?.warning
                }
            }
        }
    }

    func moveEventToNextFreeSlot(_ item: ActionItem) {
        guard item.kind == .calendarEvent,
              let startStr = item.start,
              let start = DateFormatting.parseISO(startStr) else {
            showToast("Set a start time first before finding a free slot.")
            return
        }
        let end = item.end.flatMap(DateFormatting.parseISO) ?? start.addingTimeInterval(1800)
        let duration = max(900, end.timeIntervalSince(start))
        let horizon = Calendar.current.date(byAdding: .day, value: 7, to: start) ?? start.addingTimeInterval(7 * 86_400)

        let moveReq = accountSession.request(for: cloudSettings)
        Task { [weak self] in
            guard let self else { return }
            let localBlocks = ScheduleConflictEngine.busyBlocks(from: self.actionItems.filter { $0.status == .scheduled }, excludingId: item.id)
            let appleBlocks = await EventKitBridge.shared.busyBlocks(
                from: start.addingTimeInterval(-3600),
                to: horizon,
                excludingIdentifier: item.appleEventId
            )
            guard self.accountSession.accepts(moveReq, in: self.cloudSettings),
                  let currentItem = self.actionItems.first(where: { $0.id == item.id }),
                  currentItem.status != .dismissed, currentItem.status != .undone else { return }

            guard let slot = ScheduleConflictEngine.findNextFreeSlot(
                startingAt: start,
                duration: duration,
                busyBlocks: localBlocks + appleBlocks
            ) else {
                self.showToast("No open slot found in the next 7 days.")
                return
            }

            var updated = currentItem
            updated.start = DateFormatting.localISOString(slot.start)
            updated.end = DateFormatting.localISOString(slot.end)
            updated.allDay = false
            updated.conflictWarning = nil
            updated.updatedAt = DateFormatting.isoString()
            self.replaceItem(updated)
            let mutation = PendingCloudMutation(itemId: updated.id, kind: .update)
            self.pendingMutations = OfflineMutationQueue.enqueue(mutation, into: self.pendingMutations)
            self.refreshLocalConflicts()
            self.syncLocalBriefingWithCurrentActions()
            self.persistAndReloadWidgets(markLocalMutation: true)
            MeekerHaptics.actionApproved()
            self.showToast("Moved \"\(item.title)\" to \(DateFormatting.shortEventString(slot.start))")

            let moved = self.actionItems.first(where: { $0.id == updated.id }) ?? updated
            let itemId = moved.id
            let mutationId = mutation.id
            if moved.appleEventId != nil || (moved.status == .scheduled && self.preferences.syncAppleCalendar) {
                if let appleId = try? await EventKitBridge.shared.createOrUpdateCalendarEvent(for: moved),
                   self.accountSession.accepts(moveReq, in: self.cloudSettings),
                   appleId != moved.appleEventId,
                   var current = self.actionItems.first(where: { $0.id == itemId }) {
                    current.appleEventId = appleId
                    self.replaceItem(current)
                    self.persistAndReloadWidgets()
                }
            }
            guard self.accountSession.accepts(moveReq, in: self.cloudSettings) else { return }
            let patch = ActionItemPatch(
                start: moved.start,
                end: moved.end,
                allDay: false,
                timeZone: moved.timeZone,
                conflictWarning: moved.conflictWarning
            )
            do {
                _ = try await self.performAuthedCloudCall {
                    try await self.api.patchAction(id: itemId, patch: patch)
                }
                guard self.accountSession.accepts(moveReq, in: self.cloudSettings) else { return }
                self.pendingMutations.removeAll { $0.id == mutationId }
                self.persistAndReloadWidgets(markLocalMutation: true)
                self.scheduleBriefingRefresh()
            } catch is CancellationError {
                return
            } catch {
                guard self.accountSession.accepts(moveReq, in: self.cloudSettings) else { return }
                if self.isClientDropError(error) {
                    self.pendingMutations.removeAll { $0.id == mutationId }
                    self.persistAndReloadWidgets()
                }
            }
        }
    }

    func approveAllPending() async -> Int {
        let pending = actionItems.filter {
            $0.status == .pending && !$0.isAnyBackgroundJobActive && !inFlightActionIds.contains($0.id)
        }
        guard !pending.isEmpty else { return 0 }
        var approvedCount = 0
        for item in pending {
            guard let live = actionItems.first(where: { $0.id == item.id }),
                  live.status == .pending,
                  !live.isAnyBackgroundJobActive,
                  !inFlightActionIds.contains(live.id) else { continue }
            await approveAction(live)
            approvedCount += 1
        }
        if approvedCount > 0 {
            showToast("Approved \(approvedCount) item\(approvedCount == 1 ? "" : "s")")
        }
        return approvedCount
    }

    @discardableResult
    func snoozeAllOverdueTasks() -> Int {
        let now = Date()
        let todayYMD = DateFormatting.ymdString(now)
        var updatedItems = actionItems
        var moved = 0
        var snoozedEntries: [(item: ActionItem, mutationId: String)] = []
        for idx in updatedItems.indices {
            let item = updatedItems[idx]
            guard item.kind == .task,
                  item.status != .completed,
                  item.status != .dismissed,
                  item.status != .undone,
                  let dueDate = item.dueDate,
                  String(dueDate.prefix(10)) < todayYMD else { continue }
            let snoozed = computeSnoozedTask(item, byDays: 1, referenceDate: now)
            updatedItems[idx] = snoozed
            moved += 1
            let mut = PendingCloudMutation(itemId: snoozed.id, kind: .update)
            pendingMutations = OfflineMutationQueue.enqueue(mut, into: pendingMutations)
            snoozedEntries.append((snoozed, mut.id))
        }
        guard moved > 0 else { return 0 }
        // Single batched @Observable update + single asynchronous disk write (eliminates N main-thread flocks).
        actionItems = updatedItems
        syncLocalBriefingWithCurrentActions()
        persistAndReloadWidgets(markLocalMutation: true)
        MeekerHaptics.actionApproved()
        showToast("Rescheduled \(moved) overdue task\(moved == 1 ? "" : "s") to tomorrow.")
        if !snoozedEntries.isEmpty {
            let entries = snoozedEntries
            let req = accountSession.request(for: cloudSettings)
            Task {
                var syncedAny = false
                for entry in entries {
                    guard self.accountSession.accepts(req, in: self.cloudSettings) else { return }
                    if self.preferences.syncAppleReminders, entry.item.appleEventId != nil {
                        _ = try? await EventKitBridge.shared.createOrUpdateReminder(
                            for: entry.item,
                            preferredListId: entry.item.suggestedReminderListId ?? self.preferences.appleRemindersDefaultListId
                        )
                    }
                    guard self.accountSession.accepts(req, in: self.cloudSettings) else { return }
                    guard let dueDate = entry.item.dueDate else {
                        self.pendingMutations.removeAll { $0.id == entry.mutationId }
                        continue
                    }
                    do {
                        _ = try await self.performAuthedCloudCall {
                            try await self.api.patchAction(id: entry.item.id, patch: ActionItemPatch(dueDate: dueDate))
                        }
                        guard self.accountSession.accepts(req, in: self.cloudSettings) else { return }
                        self.pendingMutations.removeAll { $0.id == entry.mutationId }
                        syncedAny = true
                    } catch is CancellationError {
                        return
                    } catch {
                        guard self.accountSession.accepts(req, in: self.cloudSettings) else { return }
                        if self.isClientDropError(error) {
                            self.pendingMutations.removeAll { $0.id == entry.mutationId }
                        }
                    }
                }
                guard self.accountSession.accepts(req, in: self.cloudSettings) else { return }
                self.persistAndReloadWidgets()
                if syncedAny {
                    await self.refreshBriefing()
                }
            }
        }
        return moved
    }

    @discardableResult
    func archiveCompletedTasks() -> Int {
        // Only archive completed TASKS — never wipe completed Research briefs / White Papers!
        let nowISO = DateFormatting.isoString()
        var updatedItems = actionItems
        var queued: [(itemId: String, mutationId: String)] = []
        for idx in updatedItems.indices where updatedItems[idx].kind == .task && updatedItems[idx].status == .completed {
            updatedItems[idx].status = .dismissed
            updatedItems[idx].externalId = nil
            updatedItems[idx].updatedAt = nowISO
            let itemId = updatedItems[idx].id
            let mut = PendingCloudMutation(itemId: itemId, kind: .dismiss)
            pendingMutations = OfflineMutationQueue.enqueue(mut, into: pendingMutations)
            queued.append((itemId, mut.id))
        }
        guard !queued.isEmpty else { return 0 }
        actionItems = updatedItems
        syncLocalBriefingWithCurrentActions()
        persistAndReloadWidgets(markLocalMutation: true)
        MeekerHaptics.lightTap()
        showToast("Archived \(queued.count) completed task\(queued.count == 1 ? "" : "s").")
        let toSync = queued
        let archiveReq = accountSession.request(for: cloudSettings)
        Task {
            let bgKey = "meeker-archive-completed"
            self.beginManagedBackgroundTask(key: bgKey)
            defer { self.endManagedBackgroundTask(key: bgKey) }

            var syncedAny = false
            for entry in toSync {
                guard self.accountSession.accepts(archiveReq, in: self.cloudSettings) else { return }
                do {
                    _ = try await self.performAuthedCloudCall {
                        try await self.api.patchAction(id: entry.itemId, patch: ActionItemPatch(status: .dismissed))
                    }
                    guard self.accountSession.accepts(archiveReq, in: self.cloudSettings) else { return }
                    self.pendingMutations.removeAll { $0.id == entry.mutationId }
                    syncedAny = true
                } catch is CancellationError {
                    return
                } catch {
                    guard self.accountSession.accepts(archiveReq, in: self.cloudSettings) else { return }
                    if self.isClientDropError(error) {
                        self.pendingMutations.removeAll { $0.id == entry.mutationId }
                        self.actionItems.removeAll { $0.id == entry.itemId }
                    }
                }
            }
            guard self.accountSession.accepts(archiveReq, in: self.cloudSettings) else { return }
            self.persistAndReloadWidgets(markLocalMutation: true)
            if syncedAny {
                self.scheduleBriefingRefresh()
            }
        }
        return queued.count
    }

    @discardableResult
    func addManualAction(
        kind: ActionItemKind,
        title: String,
        notes: String?,
        dueDate: String?,
        start: String?,
        end: String?,
        allDay: Bool,
        approveImmediately: Bool,
        requestedArtifact: RequestedArtifactKind? = nil,
        priority: ActionPriority? = nil,
        tags: [String]? = nil,
        sessionId: String? = nil,
        sourceText: String? = nil
    ) async -> ActionItem? {
        let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedTitle.isEmpty else { return nil }
        let cleanedNotes = notes?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let nowISO = DateFormatting.isoString()
        let inferredPriority: ActionPriority? = kind == .task
            ? (priority ?? {
                let p = ActionPriority.infer(from: cleanedTitle)
                return p == .normal ? nil : p
            }())
            : priority
        let uniqueHex = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased()
        let itemId = kind == .searchQuery ? "act_proj_\(uniqueHex)" : "act_manual_\(UUID().uuidString.prefix(8))"
        let resolvedSessionId = sessionId ?? (kind == .searchQuery
            ? "sess_proj_\(UUID().uuidString.lowercased())"
            : "sess_manual_\(UUID().uuidString.lowercased())")
        var item = ActionItem(
            id: itemId,
            userId: cloudSettings.userId,
            sessionId: resolvedSessionId,
            kind: kind,
            title: cleanedTitle,
            notes: cleanedNotes,
            status: .pending,
            start: kind == .calendarEvent ? start : nil,
            end: kind == .calendarEvent ? end : nil,
            allDay: kind == .calendarEvent ? allDay : nil,
            timeZone: TimeZone.current.identifier,
            dueDate: kind == .task ? dueDate : nil,
            uncertain: false,
            explicitCommand: true,
            sourceText: sourceText ?? "Manually added",
            requestedArtifact: kind == .searchQuery ? requestedArtifact : nil,
            priority: inferredPriority,
            tags: (tags?.isEmpty == false) ? tags : nil,
            createdAt: nowISO,
            updatedAt: nowISO
        )
        actionItems.insert(item, at: 0)
        let createMut = PendingCloudMutation(itemId: item.id, kind: .create)
        pendingMutations = OfflineMutationQueue.enqueue(createMut, into: pendingMutations)
        refreshLocalConflicts()
        syncLocalBriefingWithCurrentActions()
        persistAndReloadWidgets(markLocalMutation: true)

        // Persist to Cloud Run before approveAction so POST /api/actions/:id/approve finds it in Firestore.
        if let serverItem = try? await performAuthedCloudCall({ try await self.api.createAction(item) }) {
            var synced = serverItem
            if synced.conflictWarning == nil { synced.conflictWarning = item.conflictWarning }
            item = synced
            replaceItem(item)
            pendingMutations.removeAll { $0.id == createMut.id }
            syncLocalBriefingWithCurrentActions()
            persistAndReloadWidgets(markLocalMutation: true)
        }

        if approveImmediately {
            await approveAction(item)
        } else {
            scheduleBriefingRefresh()
        }
        return actionItems.first { $0.id == item.id }
    }

    // MARK: - Google Drive Export, Memory Bank & Daily Briefing

    func saveNotesToDrive() async {
        let body = [
            "# Meeker Session Notes",
            ideasSummary.isEmpty ? nil : "## Main Ideas\n\(ideasSummary)",
            liveSummary.isEmpty ? nil : "## Live Notes\n\(liveSummary)",
            transcript.isEmpty ? nil : "## Transcript\n\(transcript)",
        ].compactMap { $0 }.joined(separator: "\n\n")
        guard !body.isEmpty else { return }

        isSavingDrive = true
        defer { isSavingDrive = false }

        if cloudReachable {
            do {
                _ = try await api.saveNotesToGoogleDrive(
                    folderName: "Meeker Sessions",
                    fileName: "Session-\(DateFormatting.ymdString()).md",
                    markdown: body
                )
                showToast(cloudSettings.isGoogleConnected ? "Saved Markdown notes to Google Drive." : "Sandbox: simulated Drive upload succeeded.")
                return
            } catch {
                showToast("Drive save failed: \(error.localizedDescription)")
                return
            }
        }
        showToast("Saved locally (connect Cloud Run + Google to upload to Drive).")
    }

    private var memoryRevision = 0
    private var syncingMemories = Set<String>()

    private func recall(_ question: String) async -> (answer: String?, matches: [MemoryMatch], local: Bool) {
        let pending = sessions.filter { $0.pendingMemorySync == true && $0.userId == cloudSettings.userId }
        let pendingMatches = MemorySearch.matches(query: question, sessions: pending)
        if pendingMatches.isEmpty, cloudReachable,
           let response = try? await performAuthedCloudCall({ try await self.api.retrieveMemory(query: question) }),
           let first = response.memories.first {
            let answer = response.answer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return (answer.isEmpty ? MemorySearch.excerptAnswer(first) : answer, response.memories, false)
        }

        let currentSessions = sessions.filter { $0.userId == cloudSettings.userId }
        let matches = MemorySearch.matches(query: question, sessions: currentSessions)
        return (matches.first.map(MemorySearch.excerptAnswer), matches, true)
    }

    func queryMemory() async {
        let q = memoryQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        let revision = memoryRevision
        isSearchingMemory = true
        defer { if revision == memoryRevision { isSearchingMemory = false } }
        let result = await recall(q)
        guard revision == memoryRevision, memoryQuery.trimmingCharacters(in: .whitespacesAndNewlines) == q else { return }
        memoryAnswerIsLocal = result.local
        memoryMatches = result.matches
        memoryAnswer = result.answer ?? "No matching past captures found on this device."
    }

    func loadMemorySource(id: String) async throws {
        let userId = cloudSettings.userId
        let record = try await performAuthedCloudCall { try await self.api.fetchSession(id: id) }
        guard userId == cloudSettings.userId, record.userId == userId, record.id == id else { throw CancellationError() }
        mergeRemoteSession(record)
        persistAndReloadWidgets(reloadWidgets: false)
    }

    private func invalidateRecall(for id: String) {
        memoryRevision += 1
        isSearchingMemory = false
        memoryAnswer = nil
        memoryMatches = []
        if undoableCapture?.activeSessionId == id { dismissUndoClearBanner() }
        // A question in a different Capture conversation can quote this memory.
        for index in sessions.indices {
            guard let answers = sessions[index].captureAnswers else { continue }
            let keep = answers.filter { !CaptureIntent.isRecall($0.key) }
            if keep.count == answers.count { continue }
            if answers.values.contains(sessions[index].liveSummary) { sessions[index].liveSummary = "" }
            sessions[index].captureAnswers = keep.isEmpty ? nil : keep
        }
        if captureAnswers.values.contains(liveSummary) { liveSummary = "" }
        captureAnswers = captureAnswers.filter { !CaptureIntent.isRecall($0.key) }
    }

    private func applyCorrection(_ record: MeekerSession) {
        invalidateRecall(for: record.id)
        guard activeSessionId == record.id else { return }
        debounceTask?.cancel()
        activePipelineTask?.cancel()
        pipelineGeneration += 1
        pendingSince = nil
        busySummary = false
        busyPlan = false
        busyProof = false
        proofResult = nil
        transcript = record.memoryTranscript
        lastSentText = transcript
        lastPlannedText = transcript
        lastSyncedTranscript = transcript
        resetCaptureConversationState()
        liveSummary = record.shareableSummary
        ideasSummary = record.ideasSummary
        compaction = TokenMetrics.computeCompaction(rawText: transcript, summaryText: liveSummary)
    }

    private func mergeRemoteSession(_ incoming: MeekerSession) {
        guard incoming.userId == cloudSettings.userId else { return }
        let previous = sessions.first { $0.id == incoming.id }
        sessions = ActionSyncMerger.mergeSessions(local: sessions, remote: [incoming])
        if let previous, let edited = incoming.memoryEditedAt, edited > (previous.memoryEditedAt ?? ""),
           sessions.first(where: { $0.id == incoming.id })?.memoryEditedAt == edited {
            applyCorrection(incoming)
        }
    }

    private enum MemoryEditError: LocalizedError {
        case busy, changed
        var errorDescription: String? {
            switch self {
            case .busy: return "Finish recording or processing this conversation before saving."
            case .changed: return "This conversation has changed. Reopen it to edit the latest version."
            }
        }
    }

    func editMemory(_ session: MeekerSession, title: String, transcript: String,
                    ideasSummary: String, liveSummary: String) async throws {
        let userId = cloudSettings.userId
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !name.isEmpty, session.userId == userId,
              let current = sessions.first(where: { $0.id == session.id }),
              current.rawText == session.rawText, current.correctedText == session.correctedText else {
            throw MemoryEditError.changed
        }
        if activeSessionId == session.id && (speech.isRecording || isFinalizingRecording || busySummary || busyPlan || busyProof) {
            throw MemoryEditError.busy
        }
        var revised = current
        if hasCloudURL() && current.pendingMemorySync != true {
            let patch = SessionPatch(title: name, ideasSummary: ideasSummary, liveSummary: liveSummary,
                                     rawText: text, correctedText: text,
                                     expectedTranscript: session.memoryTranscript)
            revised = try await performAuthedCloudCall {
                guard self.cloudSettings.userId == userId else { throw CancellationError() }
                return try await self.api.patchSession(id: session.id, patch: patch)
            }
        } else {
            revised.title = name
            revised.rawText = text
            revised.correctedText = text
            revised.ideasSummary = ideasSummary
            revised.liveSummary = liveSummary
            revised.wordCount = text.split(whereSeparator: \.isWhitespace).count
            revised.updatedAt = DateFormatting.isoString()
            revised.memoryEditedAt = revised.updatedAt
        }
        guard cloudSettings.userId == userId, revised.userId == userId,
              let index = sessions.firstIndex(where: { $0.id == session.id }) else { throw MemoryEditError.changed }
        revised.composerDraft = sessions[index].composerDraft
        revised.captureAnswers = nil
        sessions[index] = revised
        sessions.sort { $0.updatedAt > $1.updatedAt }
        applyCorrection(revised)
        memoryStats = nil
        persistAndReloadWidgets(markLocalMutation: true, synchronous: true)
        MeekerHaptics.actionApproved()
        showToast(revised.pendingMemorySync == true ? "Memory updated on this device." : "Memory updated.")
    }

    /// Archive submitted project input without feeding project searches through
    /// the action planner or saving assistant suggestions as personal facts.
    func rememberProjectMessage(_ prompt: String, title: String) {
        var record = MeekerSession(id: "project_" + UUID().uuidString.lowercased(), userId: cloudSettings.userId,
                                   title: String(title.prefix(100)), rawText: prompt)
        record.pendingMemorySync = hasCloudURL() ? true : nil
        sessions.insert(record, at: 0)
        persistAndReloadWidgets(reloadWidgets: false)
        if cloudReachable { Task { await syncPendingMemories() } }
    }

    private func syncPendingMemories() async {
        let userId = cloudSettings.userId
        let req = accountSession.request(for: cloudSettings)
        let queue = sessions.filter { $0.userId == userId && $0.pendingMemorySync == true && !$0.rawText.isEmpty }
        for record in queue {
            guard accountSession.accepts(req, in: cloudSettings), !Task.isCancelled else { return }
            guard sessions.contains(record), syncingMemories.insert(record.id).inserted else { continue }
            defer { syncingMemories.remove(record.id) }
            do {
                let saved = try await performAuthedCloudCall {
                    try await self.api.archiveCapture(record)
                }
                guard accountSession.accepts(req, in: cloudSettings),
                      saved.userId == cloudSettings.userId, saved.id == record.id,
                      let index = sessions.firstIndex(where: { $0.id == record.id }),
                      sessions[index].rawText == record.rawText else { continue }
                sessions[index].pendingMemorySync = nil
                sessions[index].updatedAt = saved.updatedAt
                persistAndReloadWidgets(reloadWidgets: false)
            } catch is CancellationError {
                return
            } catch let error as MeekerAPIError where !error.isTransient && !error.isUnauthorized {
                continue
            } catch {
                return
            }
        }
    }

    func refreshBriefing() async {
        if hasCloudURL() {
            if let briefing = try? await performAuthedCloudCall({ try await self.api.fetchDailyBriefing(useAI: true) }) {
                let remoteEmpty = briefing.pendingApprovalsCount == 0 && briefing.upcomingEvents.isEmpty && briefing.priorityTasks.isEmpty
                let localHasActive = actionItems.contains { $0.status != .dismissed && $0.status != .undone }
                if remoteEmpty && localHasActive {
                    buildLocalBriefingFallback()
                    return
                }
                var temp = SharedStore.PersistedState(actionItems: actionItems, dailyBriefing: briefing)
                SharedStore.pruneDailyBriefing(in: &temp)
                if var pruned = temp.dailyBriefing {
                    reconcileBriefingPendingCount(&pruned)
                    dailyBriefing = pruned
                } else {
                    dailyBriefing = nil
                }
                persistAndReloadWidgets()
                return
            }
        }
        buildLocalBriefingFallback()
    }

    func loadAdkEvents() async {
        guard cloudReachable else { return }
        adkEvents = (try? await performAuthedCloudCall { try await self.api.fetchAdkEvents() }) ?? []
    }

    func clearAdkEvents() async {
        adkEvents = []
        guard cloudReachable else { return }
        try? await performAuthedCloudCall { try await self.api.clearAdkEvents() }
        showToast("Cleared your ADK event stream.")
    }

    func signInWithGoogle() async {
        guard !isSigningInWithGoogle, !Task.isCancelled else { return }
        accountSession.invalidate()
        let attempt = accountSession.generation
        isSigningInWithGoogle = true
        defer { isSigningInWithGoogle = false }

        // Ensure bundled GoogleService-Info.plist defaults (CLIENT_ID + API_KEY) are loaded BEFORE OAuth
        // so accounts:signInWithIdp always exchanges into the canonical cross-device Firebase UID.
        loadBundledFirebasePlistDefaults()

        // Capture any active anonymous Firebase session before switching UIDs so we can
        // seamlessly carry over existing white papers, visuals, sessions, and actions.
        let wasAnonymous = cloudSettings.firebaseSignInProvider == "anonymous"
            || (cloudSettings.userEmail ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        var previousAnonToken: String? = wasAnonymous ? cloudSettings.firebaseIdToken : nil
        let previousUserId = cloudSettings.userId
        let previousEmail = (cloudSettings.userEmail ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let previousSettingsForUnregister = cloudSettings
        if wasAnonymous, previousAnonToken == nil || cloudSettings.needsFirebaseTokenRefresh() {
            await ensureFirebaseAuthSession()
            if cloudSettings.firebaseSignInProvider == "anonymous" {
                previousAnonToken = cloudSettings.firebaseIdToken
            }
        }

        guard accountSession.generation == attempt, !Task.isCancelled else { return }
        do {
            let tokens = try await GoogleAuthManager.shared.signIn(
                clientId: cloudSettings.googleIosClientId,
                firebaseWebApiKey: cloudSettings.firebaseWebApiKey
            )
            guard accountSession.generation == attempt, !Task.isCancelled else { return }
            accountSession.invalidate()
            let signedIn = accountSession.generation
            let incomingUserId = tokens.userId
            let incomingEmail = (tokens.email ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let isDirectAccountSwitch = !wasAnonymous && (
                (!previousUserId.isEmpty && !incomingUserId.isEmpty && previousUserId != incomingUserId)
                || (!previousEmail.isEmpty && !incomingEmail.isEmpty && previousEmail != incomingEmail)
            )
            if isDirectAccountSwitch {
                Self.unregisterPushDeviceBestEffort(
                    settings: previousSettingsForUnregister,
                    deviceId: Self.stablePushDeviceId
                )
                stopLiveSyncStream()
                activeFocusSession = nil
                clearCurrentCapture()
                dismissUndoClearBanner()
                captureDraft = ""
                resetCaptureConversationState()
                actionItems = []
                sessions = []
                pendingMutations = []
                clearAccountScopedCachesAndTasks()
            }
            let existingRefresh = cloudSettings.userId == tokens.userId ? cloudSettings.googleRefreshToken : nil
            cloudSettings.googleAccessToken = tokens.googleAccessToken
            cloudSettings.googleRefreshToken = tokens.googleRefreshToken ?? existingRefresh
            cloudSettings.googleTokenExpiresAtISO = DateFormatting.isoString(
                Date().addingTimeInterval(TimeInterval(max(300, tokens.googleExpiresInSeconds - 60)))
            )
            if let fbToken = tokens.firebaseIdToken, !fbToken.isEmpty {
                cloudSettings.firebaseIdToken = fbToken
                cloudSettings.firebaseRefreshToken = tokens.firebaseRefreshToken
                cloudSettings.firebaseTokenExpiresAtISO = DateFormatting.isoString(Date().addingTimeInterval(55 * 60))
                cloudSettings.userId = tokens.userId
            } else {
                // Only reached when Firebase Web API Key is intentionally unconfigured (local sandbox mode).
                if isDirectAccountSwitch {
                    cloudSettings.firebaseIdToken = nil
                    cloudSettings.firebaseRefreshToken = nil
                }
                cloudSettings.firebaseTokenExpiresAtISO = nil
                await ensureFirebaseAuthSession(forceRefresh: true)
            }
            guard accountSession.generation == signedIn, !Task.isCancelled else { return }
            cloudSettings.userEmail = tokens.email
            cloudSettings.userDisplayName = tokens.displayName
            cloudSettings.userPicture = tokens.picture
            cloudSettings.sandboxMode = false
            cloudSettings.suppressAutoCloudIdentityRestore = false
            dismissedGuestSyncBanner = false
            lastActionsETag = nil
            persistAndReloadWidgets()
            mirrorCloudIdentityToICloudKeychainIfVerified()

            if let anonToken = previousAnonToken, !anonToken.isEmpty,
               previousUserId != cloudSettings.userId {
                try? await performAuthedCloudCall {
                    try await self.api.mergeAnonymousAccount(previousFirebaseIdToken: anonToken)
                }
            }
            guard accountSession.generation == signedIn, !Task.isCancelled else { return }
            if previousUserId != cloudSettings.userId || isDirectAccountSwitch {
                stopLiveSyncStream()
                startLiveSyncStream()
            }
            Task { [weak self] in
                await self?.syncPushDeviceRegistration()
            }

            showToast("Signed in as \(tokens.email ?? tokens.displayName ?? "Google user") — syncing across devices!")
            await checkCloudHealthAndSync()
        } catch {
            guard accountSession.generation == attempt, !Task.isCancelled else { return }
            showToast("Google sign-in: \(error.localizedDescription)")
        }
    }

    private nonisolated static func unregisterPushDeviceBestEffort(
        settings: CloudSettings,
        deviceId: String
    ) {
        let hasIdentity = !settings.userId.isEmpty
            && (settings.userId != "sandbox_user" || !(settings.firebaseIdToken ?? "").isEmpty)
        guard hasIdentity else { return }

        let baseRaw = settings.serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !baseRaw.isEmpty,
              let baseURL = URL(string: baseRaw),
              let scheme = baseURL.scheme?.lowercased(),
              let host = baseURL.host?.lowercased(),
              !host.isEmpty else {
            return
        }
        let allowedLoopbackHosts: Set<String> = ["localhost", "127.0.0.1", "::1", "[::1]"]
        guard scheme == "https" || (scheme == "http" && allowedLoopbackHosts.contains(host)) else {
            return
        }

        let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))
        let encodedDeviceId = deviceId.addingPercentEncoding(withAllowedCharacters: allowed) ?? deviceId
        guard let url = URL(string: "\(baseRaw)/api/devices/\(encodedDeviceId)") else { return }

        var req = URLRequest(url: url, timeoutInterval: 15)
        req.httpMethod = "DELETE"
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token = settings.firebaseIdToken, !token.isEmpty {
            req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        req.setValue(settings.userId, forHTTPHeaderField: "X-Meeker-User-Id")
        req.setValue(UUID().uuidString.lowercased(), forHTTPHeaderField: "X-Request-Id")

        Task.detached(priority: .utility) {
            _ = try? await URLSession.shared.data(for: req)
        }
    }

    /// Cancels all account-scoped pollers & background tasks and wipes every in-memory and on-disk
    /// confidential cache so sign-out and direct Google-to-Google account switches leave zero residual data.
    private func clearAccountScopedCachesAndTasks() {
        // 1. Cancel all studio poll tasks, tokens, and managed UIKit background tasks via unified registry.
        accountBoundaryToken = UUID()
        pollTasks.values.forEach { $0.cancel() }
        pollTasks.removeAll()
        pollTokens.removeAll()
        endAllManagedBackgroundTasks()

        // 2. Cancel background maintenance, debounce, and pending write tasks.
        warmCacheTask?.cancel()
        warmCacheTask = nil
        briefingDebounceTask?.cancel()
        briefingDebounceTask = nil
        conflictRefreshTask?.cancel()
        conflictRefreshTask = nil
        remindersRefreshDebounceTask?.cancel()
        remindersRefreshDebounceTask = nil
        debounceTask?.cancel()
        debounceTask = nil
        activePipelineTask?.cancel()
        activePipelineTask = nil
        undoExpiryTask?.cancel()
        undoExpiryTask = nil
        credentialSettingsSaveTask?.cancel()
        credentialSettingsSaveTask = nil
        for write in pendingActionWrites.values { write.task.cancel() }
        pendingActionWrites.removeAll()

        // 3. Clear in-memory account-scoped caches, telemetry, and navigation state.
        lastSessionsETag = nil
        lastReportsETag = nil
        lastPreferencesETag = nil
        projectChats.reset()
        adkEvents = []
        memoryStats = nil
        memoryRevision += 1
        isSearchingMemory = false
        memoryAnswer = nil
        memoryMatches = []
        memoryQuery = ""
        deepLinkedResearchItem = nil
        requestedProjectID = nil
        activeStudyDeckPresentation = nil
        dueStudyDecksSummary = DueStudyDecksSummary()
        liveCheckoffSession = nil
        dailyBriefing = nil
        inFlightActionIds.removeAll()
        whitePaperReports = [:]
        whitePaperAssetPayloads = [:]
        whitePaperAssetPayloadOrder.removeAll()
        whitePaperLoadingAssetKeys.removeAll()
        DecodedImageCache.shared.removeAll()
        infographicImageCache = [:]
        infographicImageCacheOrder.removeAll()
        videoThumbnailCache = [:]
        videoThumbnailCacheOrder.removeAll()
        parallaxStoryThumbnailCache.removeAll()
        tutorialThumbnailCache.removeAll()
        studyDeckThumbnailCache.removeAll()
        recentOpenedArtifactIds = []
        UserDefaults.standard.removeObject(forKey: Self.recentOpenedArtifactIdsKey)
        discardPendingRetryAudio()

        // 4. Wipe all confidential on-disk caches (White Paper, Audio, Parallax, Video, Infographics, Exports).
        mediaDiskGeneration.advance()
        wpCache.clearAll()
        AudioBriefPlayer.shared.clearAll()
        ParallaxStoryCache.shared.clearAll()
        let videoDir = videoMediaDirectoryURL()
        let thumbDir = videoThumbnailDirectoryURL()
        let audioDir = fullAudioRootDirectoryURL()
        let infographicDir = infographicImageDirectoryURL()
        let exportsDir = TemporaryExport.exportsRootDirectory
        let pptxExportsDir = FileManager.default.temporaryDirectory.appendingPathComponent("MeekerPPTXExports", isDirectory: true)
        let backupsDir = MeekerBackupCodec.backupsRootDirectory
        mediaDiskQueue.async {
            let fm = FileManager.default
            try? fm.removeItem(at: videoDir)
            try? fm.removeItem(at: thumbDir)
            try? fm.removeItem(at: audioDir)
            try? fm.removeItem(at: infographicDir)
            try? fm.removeItem(at: exportsDir)
            try? fm.removeItem(at: pptxExportsDir)
            try? fm.removeItem(at: backupsDir)
            _ = AccountBoundaryCleanup.purgeTransientAudioFiles(in: fm.temporaryDirectory, fileManager: fm)
        }
        SpotlightIndexer.shared.purgeAll()
        MeekerNotificationManager.shared.clearAllAccountNotifications()
        WKWebsiteDataStore.default().removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: .distantPast
        ) {}
    }

    func signOutGoogle(clearICloudSync: Bool = false) -> Bool {
        let outgoingSettings = cloudSettings
        credentialSettingsSaveTask?.cancel()
        credentialSettingsSaveTask = nil

        var signedOut = cloudSettings
        signedOut.googleAccessToken = nil
        signedOut.googleRefreshToken = nil
        signedOut.googleTokenExpiresAtISO = nil
        signedOut.firebaseIdToken = nil
        signedOut.firebaseRefreshToken = nil
        signedOut.firebaseTokenExpiresAtISO = nil
        signedOut.userId = "sandbox_user"
        signedOut.userEmail = nil
        signedOut.userDisplayName = nil
        signedOut.userPicture = nil
        signedOut.sandboxMode = true
        signedOut.suppressAutoCloudIdentityRestore = true

        // Finish queued saves, then commit before clearing the live identity
        // or removing credentials from other devices.
        persistQueue.sync {}
        let result = store.mutate { state in
            state.sessions = []
            state.actionItems = []
            state.preferences = preferences
            state.cloudSettings = signedOut
            state.dailyBriefing = nil
            state.pendingMutations = []
            state.lastLocalMutationAtISO = DateFormatting.isoString()
        }
        guard AccountBoundaryCleanup.shouldPurgeAccountSurfaces(isReadOnlySnapshot: result.isReadOnlySnapshot) else {
            return false
        }
        Self.unregisterPushDeviceBestEffort(settings: outgoingSettings, deviceId: Self.stablePushDeviceId)
        localWriteRevision += 1
        lastAppliedStoreVersion = max(lastAppliedStoreVersion, result.stateVersion)
        persistVersionTracker.advance(to: result.stateVersion)
        accountSession.invalidate()
        identityMirrorTask?.cancel()
        identityMirrorTask = nil
        if clearICloudSync {
            ICloudKeychainIdentitySync.shared.delete()
        }
        cloudSettings = signedOut
        activeFocusSession = nil
        clearCurrentCapture()
        dismissUndoClearBanner()
        captureDraft = ""
        resetCaptureConversationState()
        iCloudIdentityRestored = false
        dismissedGuestSyncBanner = false
        stopLiveSyncStream()
        lastActionsETag = nil
        // Clear cached account-scoped items, pollers, and confidential disk caches so switching users
        // never leaves cross-UID ghosts behind.
        actionItems = []
        sessions = []
        pendingMutations = []
        clearAccountScopedCachesAndTasks()
        scheduleWidgetTimelineReload()
        showToast(clearICloudSync ? "Signed out across all synced devices." : "Signed out on this device.")
        return true
    }

    func updatePreferences(_ mutatePrefs: (inout UserPreferences) -> Void) {
        let previousCalendar = preferences.syncAppleCalendar
        let previousReminders = preferences.syncAppleReminders
        let previousShowInToday = preferences.showAppleRemindersInToday
        mutatePrefs(&preferences)
        preferences.updatedAt = DateFormatting.isoString()
        applyHapticsPreference(preferences.enableHaptics)
        persistAndReloadWidgets()
        if preferences.syncAppleCalendar && !previousCalendar {
            Task { await self.refreshWidgetCalendarSnapshot() }
        }
        if (preferences.syncAppleReminders && !previousReminders)
            || (preferences.showAppleRemindersInToday && !previousShowInToday) {
            Task { await self.refreshAppleReminders(promptIfNeeded: false, force: true) }
        }
        if cloudReachable {
            let snapshot = preferences
            Task {
                _ = try? await self.performAuthedCloudCall {
                    try await self.api.updatePreferences(snapshot)
                }
            }
        }
    }

    func clearCurrentCapture() {
        let snapshot = CaptureUndoSnapshot(
            activeSessionId: activeSessionId,
            transcript: transcript,
            liveSummary: liveSummary,
            ideasSummary: ideasSummary,
            proofResult: proofResult,
            compaction: compaction
        )
        if speech.isRecording, let url = speech.stopRecording(allowFinalDrain: false, playHaptic: false) {
            try? FileManager.default.removeItem(at: url)
        }
        speech.finishDrainingFinalTranscript()
        LiveActivityManager.shared.end()
        debounceTask?.cancel()
        activePipelineTask?.cancel()
        pipelineGeneration += 1
        discardPendingRetryAudio()
        busySummary = false
        busyPlan = false
        busyProof = false
        transcript = ""
        liveSummary = ""
        ideasSummary = ""
        proofResult = nil
        compaction = nil
        lastSentText = ""
        lastPlannedText = ""
        lastSyncedTranscript = ""
        activeSessionId = "sess_\(UUID().uuidString.lowercased())"

        resetCaptureConversationState()
        captureDraft = ""
        if snapshot.hasContent {
            undoableCapture = snapshot
            undoExpiryTask?.cancel()
            let snapshotId = snapshot.id
            undoExpiryTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Int(CaptureUndoSnapshot.defaultWindowSeconds)))
                guard !Task.isCancelled, let self, self.undoableCapture?.id == snapshotId else { return }
                self.undoableCapture = nil
            }
            MeekerHaptics.lightTap()
        } else {
            dismissUndoClearBanner()
            showToast("Ready for a fresh brain dump.")
        }
    }

    func undoClearCapture() {
        guard let snap = undoableCapture, snap.isRestorable() else {
            dismissUndoClearBanner()
            return
        }
        dismissUndoClearBanner()
        activeSessionId = snap.activeSessionId
        transcript = snap.transcript
        captureAnswers = sessions.first { $0.id == snap.activeSessionId }?.captureAnswers ?? [:]
        captureDraft = sessions.first { $0.id == snap.activeSessionId }?.composerDraft ?? ""
        liveSummary = snap.liveSummary
        ideasSummary = snap.ideasSummary
        proofResult = snap.proofResult
        compaction = snap.compaction
        lastSentText = snap.transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        lastPlannedText = lastSentText
        lastSyncedTranscript = lastSentText
        MeekerHaptics.actionApproved()
        showToast("Restored cleared capture.")
    }

    func dismissUndoClearBanner() {
        undoExpiryTask?.cancel()
        undoExpiryTask = nil
        undoableCapture = nil
    }

    func applyCaptureTemplate(_ template: CaptureTemplate) {
        guard transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        dismissUndoClearBanner()
        transcript = template.starterText
        MeekerHaptics.lightTap()
    }

    var activeSessionMarkdown: String {
        let saved = sessions.first { $0.id == activeSessionId }
        let title = saved?.title
            ?? String(transcript.trimmingCharacters(in: .whitespacesAndNewlines).prefix(56))
        return MarkdownExporter.formatSession(
            title: title.isEmpty ? "Meeker Voice Session" : title,
            transcript: transcript,
            liveSummary: liveSummary,
            ideasSummary: ideasSummary,
            actionItems: activeSessionItems,
            compaction: compaction,
            exportedAt: saved?.captureDate ?? Date()
        )
    }

    func archiveAndStartNewSession() {
        checkpointActiveDraft()
        captureDraft = ""
        resetCaptureConversationState()
        dismissUndoClearBanner()
        if let url = speech.stopRecording(allowFinalDrain: false, playHaptic: false) {
            try? FileManager.default.removeItem(at: url)
        }
        LiveActivityManager.shared.end()
        debounceTask?.cancel()
        activePipelineTask?.cancel()
        pipelineGeneration += 1
        discardPendingRetryAudio()
        busySummary = false
        busyPlan = false
        busyProof = false
        transcript = ""
        liveSummary = ""
        ideasSummary = ""
        proofResult = nil
        compaction = nil
        lastSentText = ""
        lastPlannedText = ""
        lastSyncedTranscript = ""
        activeSessionId = "sess_\(UUID().uuidString.lowercased())"
        dismissToast()
    }

    var effectiveMemoryStats: MemoryStatsResponse {
        memoryStats ?? ActionSyncMerger.computeLocalMemoryStats(
            sessions: sessions,
            actionItems: actionItems,
            memoryBankConfigured: cloudConfig?.agentEngineId != nil
        )
    }

    // Read the observable source on cache hits too. A view that re-renders for
    // a keystroke must still observe the next edit to a conversation or action.
    @ObservationIgnored private var cachedMemoryWaiting: MemoryWaitingIndex?
    @ObservationIgnored private var cachedMemoryTopics: [MemoryTopic]?

    var memoryWaiting: MemoryWaitingIndex {
        let items = actionItems
        if let cachedMemoryWaiting { return cachedMemoryWaiting }
        let index = MemoryWaitingIndex(actions: items)
        cachedMemoryWaiting = index
        return index
    }

    var memoryTopics: [MemoryTopic] {
        let archive = sessions
        if let cachedMemoryTopics { return cachedMemoryTopics }
        let topics = MemoryTopicExtractor.extractTopTopics(from: archive, limit: 8)
        cachedMemoryTopics = topics
        return topics
    }

    func itemsLinked(to session: MeekerSession) -> [ActionItem] {
        let idSet = Set(session.actionItemIds)
        return actionItems.filter {
            ($0.sessionId == session.id || idSet.contains($0.id)) && $0.status != .dismissed
        }
    }

    func renameSession(_ session: MeekerSession, to newTitle: String) {
        let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != session.title else { return }
        guard let idx = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        sessions[idx].title = String(trimmed.prefix(120))
        sessions[idx].updatedAt = DateFormatting.isoString()
        let finalTitle = sessions[idx].title
        persistAndReloadWidgets()
        MeekerHaptics.actionApproved()
        showToast("Renamed session to \"\(finalTitle)\"")
        let sessionId = session.id
        Task {
            _ = try? await self.performAuthedCloudCall {
                try await self.api.patchSession(id: sessionId, patch: SessionPatch(title: finalTitle))
            }
        }
    }

    func deleteSession(_ session: MeekerSession) {
        SpotlightIndexer.shared.removeItem(domain: .session, rawId: session.id)
        invalidateRecall(for: session.id)
        let linkedIdSet = Set(session.actionItemIds)
        let nowISO = DateFormatting.isoString()
        var appleToRemove: [(kind: ActionItemKind, appleId: String)] = []
        var cascadedActionIds: [String] = []

        for idx in actionItems.indices {
            let item = actionItems[idx]
            let belongsToSession = item.sessionId == session.id || linkedIdSet.contains(item.id)
            guard belongsToSession, item.status != .completed, item.status != .dismissed else { continue }
            if let appleId = item.appleEventId, !appleId.isEmpty {
                appleToRemove.append((item.kind, appleId))
            }
            if activeFocusSession?.itemId == item.id {
                activeFocusSession = nil
            }
            actionItems[idx].status = .dismissed
            actionItems[idx].appleEventId = nil
            actionItems[idx].externalId = nil
            actionItems[idx].updatedAt = nowISO
            cascadedActionIds.append(item.id)
        }

        sessions.removeAll { $0.id == session.id }

        if activeSessionId == session.id {
            captureDraft = ""
            resetCaptureConversationState()
            if let url = speech.stopRecording(allowFinalDrain: false, playHaptic: false) {
                try? FileManager.default.removeItem(at: url)
            }
            LiveActivityManager.shared.end()
            debounceTask?.cancel()
            activePipelineTask?.cancel()
            pendingSince = nil
            pipelineGeneration += 1
            discardPendingRetryAudio()
            busySummary = false
            busyPlan = false
            busyProof = false
            transcript = ""
            liveSummary = ""
            ideasSummary = ""
            proofResult = nil
            compaction = nil
            lastSentText = ""
            lastPlannedText = ""
            lastSyncedTranscript = ""
            activeSessionId = "sess_\(UUID().uuidString.lowercased())"
        }

        memoryStats = ActionSyncMerger.computeLocalMemoryStats(
            sessions: sessions,
            actionItems: actionItems,
            memoryBankConfigured: cloudConfig?.agentEngineId != nil
        )
        refreshLocalConflicts()
        syncLocalBriefingWithCurrentActions()
        persistAndReloadWidgets()
        showToast("Removed \"\(session.title)\" from archive.")

        let sessionId = session.id
        let toRemoveApple = appleToRemove
        let fallbackActionIds = cascadedActionIds
        let deleteReq = accountSession.request(for: cloudSettings)
        Task {
            for entry in toRemoveApple {
                await self.removeAppleItem(kind: entry.kind, identifier: entry.appleId)
            }
            guard self.accountSession.accepts(deleteReq, in: self.cloudSettings) else { return }
            do {
                try await self.performAuthedCloudCall {
                    try await self.api.deleteSession(id: sessionId, cascadeActions: true)
                }
                guard self.accountSession.accepts(deleteReq, in: self.cloudSettings) else { return }
                await self.refreshBriefing()
            } catch is CancellationError {
                return
            } catch {
                guard self.accountSession.accepts(deleteReq, in: self.cloudSettings) else { return }
                if !self.isClientDropError(error) {
                    for actionId in fallbackActionIds {
                        self.queueOfflineMutation(itemId: actionId, kind: .dismiss)
                    }
                    self.persistAndReloadWidgets()
                }
            }
        }
    }

    func loadSessionIntoCapture(_ session: MeekerSession) {
        guard !speech.isRecording, !isFinalizingRecording, pendingRetryAudioURL == nil else {
            showToast("Finish the recording before switching conversations.")
            return
        }
        if activeSessionId != session.id {
            checkpointActiveDraft()
            captureDraft = session.composerDraft ?? ""
            resetCaptureConversationState()
            captureAnswers = session.captureAnswers ?? [:]
        }
        dismissUndoClearBanner()
        if let url = speech.stopRecording(allowFinalDrain: false, playHaptic: false) {
            try? FileManager.default.removeItem(at: url)
        }
        LiveActivityManager.shared.end()
        debounceTask?.cancel()
        activePipelineTask?.cancel()
        pendingSince = nil
        pipelineGeneration += 1
        discardPendingRetryAudio()
        busySummary = false
        busyPlan = false
        busyProof = false
        activeSessionId = session.id
        transcript = session.memoryTranscript
        liveSummary = session.shareableSummary
        ideasSummary = session.ideasSummary
        proofResult = nil
        compaction = TokenMetrics.computeCompaction(rawText: transcript, summaryText: liveSummary)
        lastSentText = transcript
        lastPlannedText = transcript
        lastSyncedTranscript = transcript
        selectedTab = .capture
        dismissToast()
    }

    // MARK: - Gemini 4 Live Companion Integration

    func applyLiveCheckoffSession(_ session: LiveCheckoffSession?) {
        liveCheckoffSession = session
        if session != nil {
            MeekerHaptics.actionApproved()
        }
    }

    func resetLiveCheckoffSession() {
        liveCheckoffSession = nil
    }

    /// Decodes a `/ws/live` `checkoff_progress` event payload (`{ type: "checkoff_progress", session: ... }`)
    /// into `liveCheckoffSession` for live rubric rendering in `LiveCompanionSheet`.
    func handleLiveCheckoffProgressMessage(_ obj: [String: Any]) {
        guard let sessionObj = obj["session"],
              let sessionData = try? JSONSerialization.data(withJSONObject: sessionObj),
              let decoded = try? JSONDecoder().decode(LiveCheckoffSession.self, from: sessionData) else {
            return
        }
        applyLiveCheckoffSession(decoded)
    }

    /// Builds the `tutorialContext` JSON payload sent inside `/ws/live` `start` messages,
    /// including optional `drillMode` (`socratic` | `scenario_checkoff`) and `protocolStandard`.
    func buildLiveTutorialContextPayload(
        _ tutorialContext: LiveTutorialContext?,
        drillMode: TutorialDrillMode = .socratic,
        protocolStandard: String? = nil
    ) -> [String: Any]? {
        let cleanProtocol = protocolStandard?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasProtocol = (cleanProtocol?.isEmpty == false)
        if tutorialContext == nil && drillMode == .socratic && !hasProtocol {
            return nil
        }
        var payload: [String: Any] = [
            "drillMode": drillMode.rawValue,
        ]
        if let tutorialContext {
            if !tutorialContext.reportId.isEmpty {
                payload["reportId"] = tutorialContext.reportId
            }
            if let vid = tutorialContext.variantId, !vid.isEmpty {
                payload["variantId"] = vid
            }
            if let pid = tutorialContext.problemId, !pid.isEmpty {
                payload["problemId"] = pid
            }
        }
        if let cleanProtocol, !cleanProtocol.isEmpty {
            payload["protocolStandard"] = cleanProtocol
        }
        return payload
    }

    func prepareLiveWebSocketRequest(forceRefresh: Bool = false) async throws -> URLRequest {
        await ensureFirebaseAuthSession(forceRefresh: forceRefresh)
        if !forceRefresh && cloudSettings.needsFirebaseTokenRefresh() {
            await ensureFirebaseAuthSession(forceRefresh: true)
        }
        let path = cloudConfig?.liveWebsocketPath ?? "/ws/live"
        return try api.makeLiveWebSocketRequest(path: path)
    }

    func toggleSpeakBriefing(_ briefing: DailyBriefing) {
        let script = AudioBriefPlayer.briefingScript(from: briefing)
        let voice = preferences.voiceName
        AudioBriefPlayer.shared.togglePlay(
            id: "daily-briefing",
            script: script,
            style: "briefing",
            voiceName: voice
        ) { [weak self] text, voiceName, style in
            guard let self else { throw MeekerAPIError.offline }
            return try await self.performAuthedCloudCall {
                try await self.api.synthesizeSpeech(text: text, voiceName: voiceName, style: style)
            }
        }
    }

    var showSettings = false
    var showQuickSwitcher = false
    var memoryAnswerIsLocal = false
    var captureDraft = ""
    var requestedCaptureItemID: String?
    private var requestedProjectID: String?
    var accountPictureURL: URL? {
        guard cloudSettings.isGoogleConnected, let raw = cloudSettings.userPicture,
              let url = URL(string: raw), url.scheme == "https" else { return nil }
        return url
    }

    // A direct link can arrive before the first action sync has completed.
    func resolveProjectLink() {
        guard selectedTab == .projects, let id = requestedProjectID,
              let item = actionItems.first(where: { $0.id == id && $0.kind == .searchQuery && $0.status != .dismissed }) else { return }
        requestedProjectID = nil
        if item.status == .pending && !item.isAnyBackgroundJobActive {
            reviewInCapture(item)
        } else {
            deepLinkedResearchItem = item
        }
    }

    func reviewInCapture(_ item: ActionItem) {
        guard !speech.isRecording, !isFinalizingRecording, pendingRetryAudioURL == nil else {
            selectedTab = .capture
            showToast("Finish the current recording to switch conversations.")
            return
        }
        if item.sessionId != activeSessionId || transcript.isEmpty {
            checkpointActiveDraft()
            if let session = sessions.first(where: { $0.id == item.sessionId || $0.actionItemIds.contains(item.id) }) {
                loadSessionIntoCapture(session)
            } else {
                // Shortcuts and older Quick Add items can arrive without a session record.
                let text = item.sourceText.flatMap { $0.isEmpty || $0 == "Manually added" ? nil : $0 } ?? item.title
                loadSessionIntoCapture(MeekerSession(
                    id: item.sessionId, userId: item.userId, title: item.title, rawText: text,
                    liveSummary: "", ideasSummary: "", actionItemIds: [item.id],
                    createdAt: item.createdAt, updatedAt: item.updatedAt
                ))
                checkpointActiveDraft()
            }
        }
        requestedCaptureItemID = item.id
        selectedTab = .capture
    }

    func openProject(_ item: ActionItem, initialLaunch: ProjectWorkspaceInitialLaunch = .defaultTab) {
        selectedTab = .projects
        requestedProjectID = nil
        deepLinkedResearchLaunch = initialLaunch
        deepLinkedResearchItem = item
    }

    func navigateToTodayBucket(for item: ActionItem) {
        if item.status == .pending && !item.isAnyBackgroundJobActive {
            reviewInCapture(item)
        } else if item.kind == .searchQuery {
            openProject(item)
        } else {
            requestedTodayBucket = "item:\(item.id)"
            selectedTab = .today
        }
    }

    /// Called immediately when `LiveCompanionSheet` closes so any queued live research, white paper,
    /// slides, task, or event is guaranteed visible in Projects immediately — plus performs a
    /// fast background follow-up sync in case the user tapped End right as a tool finished server-side.
    func handleLiveSessionClosed(liveActions: [ActionItem], hadConversation: Bool) {
        liveCheckoffSession = nil
        var queuedBackgroundTitles: [String] = []
        for item in liveActions {
            if !actionItems.contains(where: { $0.id == item.id }) {
                applyLiveActionUpsert(item)
            } else if item.isBackgroundResearching {
                startPollingLiveResearch(itemId: item.id)
            } else if item.isWhitePaperGenerating, let wpId = item.whitePaperId {
                startPollingWhitePaper(reportId: wpId, itemId: item.id)
            }
            if item.isBackgroundResearching
                || item.isWhitePaperGenerating
                || item.isGeneratingGoogleSlides
                || item.isGeneratingInfographic
                || item.isGeneratingVideo
                || item.isGeneratingParallaxStory
                || item.isGeneratingTutorial
                || item.isGeneratingStudyDeck {
                queuedBackgroundTitles.append(item.title)
            }
        }

        if let firstTitle = queuedBackgroundTitles.first {
            let shortTitle = firstTitle.count > 44 ? String(firstTitle.prefix(44)) + "…" : firstTitle
            if queuedBackgroundTitles.count == 1 {
                showToast("Running \"\(shortTitle)\" in background — live in Projects")
            } else {
                showToast("Running \(queuedBackgroundTitles.count) research jobs in background — live in Projects")
            }
        }

        guard hadConversation else { return }
        Task { [weak self] in
            guard let self else { return }
            await self.checkCloudHealthAndSync(forceIfInFlight: true)
            // Second quick check in case a server tool or session_saved write landed right after WS close.
            try? await Task.sleep(for: .milliseconds(1200))
            guard !Task.isCancelled else { return }
            await self.checkCloudHealthAndSync(forceIfInFlight: false)
        }
    }

    /// Cancels an active Studio job on Cloud Run and stops its local polling task immediately.
    func cancelStudioJob(
        reportId: String,
        kind: String,
        actionItemId: String? = nil,
        label: String? = nil
    ) async {
        let cleanReportId = reportId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanReportId.isEmpty else { return }

        // Stop the matching local poller right away so it doesn't race with cancellation.
        if let channel = Self.pollChannel(forServerJobKind: kind) {
            cancelPoll(channel, id: cleanReportId)
        }

        await ensureFirebaseAuthSession()
        do {
            let res = try await performAuthedCloudCall {
                try await self.api.cancelStudioJob(
                    reportId: cleanReportId,
                    kind: kind,
                    actionItemId: actionItemId
                )
            }
            lastActionsETag = nil
            lastReportsETag = nil
            let matchedItemId = actionItemId ?? actionItem(forReportId: cleanReportId, fallbackActionItemId: "")?.id
            if let updatedReport = res.report {
                let isStandalone = matchedItemId.map { Self.isStandaloneArtifactReportId(cleanReportId, itemId: $0) } ?? false
                applyUnifiedReportUpdate(updatedReport, itemId: matchedItemId, isStandaloneBrief: isStandalone)
            }
            MeekerHaptics.lightTap()
            let displayName = label ?? "Studio job"
            if res.cancelled {
                showToast("Cancelled \(displayName).")
            } else {
                showToast("\(displayName) had already finished.")
            }
        } catch {
            MeekerHaptics.warning()
            showToast("Could not cancel job: \(error.localizedDescription)")
        }
    }

    private static func pollChannel(forServerJobKind kind: String) -> PollChannel? {
        switch kind {
        case "whitepaper": return .whitePaper
        case "whitepaper_variant": return .whitePaperVariant
        case "enrich": return .enrichResearch
        case "slides": return .googleSlides
        case "sheet": return .googleSheet
        case "infographic": return .infographic
        case "video": return .video
        case "audio": return .fullAudio
        case "parallax_story": return .parallaxStory
        case "tutorial": return .tutorial
        case "study_deck": return .studyDeck
        case "interactive_explainer": return .explainer
        case "knowledge_map": return .knowledgeMap
        case "practice_exam": return .practiceExam
        case "decision_matrix": return .decisionMatrix
        default: return nil
        }
    }

    private func resumeBackgroundResearchPollersIfNeeded() {
        for item in actionItems where item.status != .dismissed && item.status != .undone {
            if item.isBackgroundResearching && !isPolling(.liveResearch, id: item.id) {
                startPollingLiveResearch(itemId: item.id)
            } else if item.isWhitePaperGenerating, let wpId = item.whitePaperId, !isPolling(.whitePaper, id: wpId) {
                startPollingWhitePaper(reportId: wpId, itemId: item.id)
            }
            if item.isGeneratingGoogleSlides {
                let targetId = item.whitePaperId ?? Self.briefSlidesReportId(for: item.id)
                let isBrief = item.whitePaperId == nil
                if !isPolling(.googleSlides, id: targetId) {
                    startPollingGoogleSlides(reportId: targetId, itemId: item.id, isStandaloneBrief: isBrief)
                }
            }
            if item.isGeneratingGoogleSheet {
                let targetId = item.whitePaperId ?? Self.briefSheetReportId(for: item.id)
                let isBrief = item.whitePaperId == nil
                if !isPolling(.googleSheet, id: targetId) {
                    startPollingGoogleSheet(reportId: targetId, itemId: item.id, isStandaloneBrief: isBrief)
                }
            }
            if item.isGeneratingInfographic {
                let isStandalone = !item.hasCompletedWhitePaper
                let targetId = isStandalone ? Self.briefInfographicReportId(for: item.id) : (item.whitePaperId ?? Self.briefInfographicReportId(for: item.id))
                if !isPolling(.infographic, id: targetId) {
                    startPollingInfographic(reportId: targetId, itemId: item.id, isStandaloneBrief: isStandalone)
                }
            }
            if item.isGeneratingVideo {
                let isStandalone = !item.hasCompletedWhitePaper
                let targetId = isStandalone ? Self.briefVideoReportId(for: item.id) : (item.whitePaperId ?? Self.briefVideoReportId(for: item.id))
                if !isPolling(.video, id: targetId) {
                    startPollingVideo(reportId: targetId, itemId: item.id, isStandaloneBrief: isStandalone)
                }
            }
            if item.isGeneratingParallaxStory {
                let targetId = resolveParallaxStoryReportId(for: item)
                    ?? item.whitePaperId
                    ?? Self.briefVideoReportId(for: item.id)
                if !isPolling(.parallaxStory, id: targetId) {
                    let isStandalone = Self.isStandaloneArtifactReportId(targetId, itemId: item.id)
                    startPollingParallaxStory(reportId: targetId, itemId: item.id, isStandaloneBrief: isStandalone)
                }
            }
            if item.isGeneratingTutorial {
                let targetId = item.whitePaperId ?? Self.briefTutorialReportId(for: item.id)
                if !isPolling(.tutorial, id: targetId) {
                    let isStandalone = Self.isStandaloneArtifactReportId(targetId, itemId: item.id)
                    startPollingTutorial(reportId: targetId, itemId: item.id, isStandaloneBrief: isStandalone)
                }
            }
            if item.isGeneratingStudyDeck {
                let targetId = item.whitePaperId ?? Self.briefStudyDeckReportId(for: item.id)
                if !isPolling(.studyDeck, id: targetId) {
                    let isStandalone = Self.isStandaloneArtifactReportId(targetId, itemId: item.id)
                    startPollingStudyDeck(reportId: targetId, itemId: item.id, isStandaloneBrief: isStandalone)
                }
            }
            if item.isGeneratingInteractiveExplainer {
                let targetId = item.whitePaperId ?? Self.briefExplainerReportId(for: item.id)
                if !isPolling(.explainer, id: targetId) {
                    let isStandalone = Self.isStandaloneArtifactReportId(targetId, itemId: item.id)
                    startPollingExplainer(reportId: targetId, itemId: item.id, isStandaloneBrief: isStandalone)
                }
            }
            if item.isGeneratingKnowledgeMap, let wpId = item.whitePaperId, !wpId.isEmpty {
                if !isPolling(.knowledgeMap, id: wpId) {
                    let isStandalone = Self.isStandaloneArtifactReportId(wpId, itemId: item.id)
                    startPollingKnowledgeMap(reportId: wpId, itemId: item.id, isStandaloneBrief: isStandalone)
                }
            }
            if item.isGeneratingPracticeExam, let wpId = item.whitePaperId, !wpId.isEmpty {
                if !isPolling(.practiceExam, id: wpId) {
                    let isStandalone = Self.isStandaloneArtifactReportId(wpId, itemId: item.id)
                    startPollingPracticeExam(reportId: wpId, itemId: item.id, isStandaloneBrief: isStandalone)
                }
            }
            if item.isGeneratingDecisionMatrix, let wpId = item.whitePaperId, !wpId.isEmpty {
                if !isPolling(.decisionMatrix, id: wpId) {
                    let isStandalone = Self.isStandaloneArtifactReportId(wpId, itemId: item.id)
                    startPollingDecisionMatrix(reportId: wpId, itemId: item.id, isStandaloneBrief: isStandalone)
                }
            }
        }
        for reportId in Array(whitePaperReports.keys) {
            if !isPolling(.parallaxStory, id: reportId) && reportIsParallaxStoryRunning(id: reportId) {
                let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
                let isStandalone = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false
                startPollingParallaxStory(reportId: reportId, itemId: matchedItemId, isStandaloneBrief: isStandalone)
            }
            if !isPolling(.tutorial, id: reportId) && reportIsTutorialRunning(id: reportId) {
                let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
                let isStandalone = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false
                startPollingTutorial(reportId: reportId, itemId: matchedItemId, isStandaloneBrief: isStandalone)
            }
            if !isPolling(.studyDeck, id: reportId) && reportIsStudyDeckRunning(id: reportId) {
                let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
                let isStandalone = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false
                startPollingStudyDeck(reportId: reportId, itemId: matchedItemId, isStandaloneBrief: isStandalone)
            }
            if !isPolling(.explainer, id: reportId) && (whitePaperReports[reportId]?.isInteractiveExplainerRunning == true) {
                let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
                let isStandalone = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false
                startPollingExplainer(reportId: reportId, itemId: matchedItemId, isStandaloneBrief: isStandalone)
            }
            if !isPolling(.knowledgeMap, id: reportId) && (whitePaperReports[reportId]?.isKnowledgeMapRunning == true) {
                let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
                let isStandalone = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false
                startPollingKnowledgeMap(reportId: reportId, itemId: matchedItemId, isStandaloneBrief: isStandalone)
            }
            if !isPolling(.practiceExam, id: reportId) && (whitePaperReports[reportId]?.isPracticeExamRunning == true) {
                let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
                let isStandalone = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false
                startPollingPracticeExam(reportId: reportId, itemId: matchedItemId, isStandaloneBrief: isStandalone)
            }
            if !isPolling(.decisionMatrix, id: reportId) && (whitePaperReports[reportId]?.isDecisionMatrixRunning == true) {
                let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
                let isStandalone = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false
                startPollingDecisionMatrix(reportId: reportId, itemId: matchedItemId, isStandaloneBrief: isStandalone)
            }
            if !isPolling(.whitePaperVariant, id: reportId) && reportIsWhitePaperVariantRunning(id: reportId) {
                let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
                let isStandalone = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false
                startPollingWhitePaperVariant(reportId: reportId, itemId: matchedItemId, isStandaloneBrief: isStandalone)
            }
            if !isPolling(.enrichResearch, id: reportId) && reportIsEnrichingResearch(id: reportId) {
                let matchedItemId = actionItem(forReportId: reportId, fallbackActionItemId: "")?.id
                let isStandalone = matchedItemId.map { Self.isStandaloneArtifactReportId(reportId, itemId: $0) } ?? false
                startPollingEnrichResearch(reportId: reportId, itemId: matchedItemId, isStandaloneBrief: isStandalone)
            }
        }
    }

    private func startPollingLiveResearch(itemId: String) {
        registerPollTask(channel: .liveResearch, targetId: itemId) { [weak self] token, bgKey in
            guard let self else { return }
            for _ in 0..<60 {
                if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                try? await Task.sleep(for: .seconds(2.5))
                if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                do {
                    let remote = try await self.performAuthedCloudCall {
                        try await self.api.fetchAction(id: itemId)
                    }
                    if Task.isCancelled || self.pollTokens[bgKey] != token || self.isDismissedOrUndoneLocally(id: itemId) { return }
                    self.replaceItem(remote)
                    self.syncLocalBriefingWithCurrentActions()
                    self.persistAndReloadWidgets()

                    if remote.isWhitePaperGenerating, let wpId = remote.whitePaperId {
                        self.startPollingWhitePaper(reportId: wpId, itemId: remote.id)
                        return
                    }
                    if remote.status == .completed && !remote.isBackgroundResearching {
                        self.prefetchResearchAudio(for: remote)
                        MeekerHaptics.actionApproved()
                        MeekerNotificationManager.shared.notifyResearchReady(
                            item: remote,
                            enabled: self.preferences.enableCompletionNotifications
                        )
                        self.showToast("Research ready: \"\(remote.title)\"")
                        return
                    }
                    if remote.status == .failed {
                        MeekerHaptics.warning()
                        MeekerNotificationManager.shared.notifyJobFailed(
                            title: "Research Failed",
                            detail: "\(remote.title): \(remote.error ?? "Search failed.")",
                            itemId: remote.id,
                            enabled: self.preferences.enableCompletionNotifications
                        )
                        self.showToast("Research failed for \"\(remote.title)\"")
                        return
                    }
                    if remote.status == .dismissed || remote.status == .undone {
                        return
                    }
                } catch {
                    // Keep polling through brief offline blips
                }
            }
        }
    }

    func applyLiveActionUpsert(_ item: ActionItem) {
        let existing = actionItems.first(where: { $0.id == item.id })
        if item.status == .dismissed || item.status == .undone {
            cancelLiveResearchPollTask(itemId: item.id)
            var dismissedIds: [String] = []
            if let wpId = item.whitePaperId ?? existing?.whitePaperId, !wpId.isEmpty {
                dismissedIds.append(wpId)
                cancelAllPollTasks(forReportId: wpId)
                invalidateAllCachedInfographicImages(for: wpId)
                invalidateAllCachedVideos(for: wpId)
            }
            let briefIds = [
                Self.briefSlidesReportId(for: item.id),
                Self.briefSheetReportId(for: item.id),
                Self.briefInfographicReportId(for: item.id),
                Self.briefVideoReportId(for: item.id),
                Self.briefTutorialReportId(for: item.id),
                Self.briefStudyDeckReportId(for: item.id),
                Self.briefExplainerReportId(for: item.id),
            ]
            for briefId in briefIds {
                dismissedIds.append(briefId)
                cancelAllPollTasks(forReportId: briefId)
            }
            invalidateAllCachedInfographicImages(for: Self.briefInfographicReportId(for: item.id))
            invalidateAllCachedVideos(for: Self.briefVideoReportId(for: item.id))
            pruneRecentOpenedArtifactIds(forReportIds: dismissedIds)
            if activeFocusSession?.itemId == item.id {
                activeFocusSession = nil
            }
            let oldAppleId = existing?.appleEventId ?? item.appleEventId
            var cleaned = item
            cleaned.appleEventId = nil
            cleaned.externalId = nil
            replaceItem(cleaned)
            refreshLocalConflicts()
            syncLocalBriefingWithCurrentActions(removedTitle: item.title)
            persistAndReloadWidgets()
            if let appleId = oldAppleId, !appleId.isEmpty {
                let kind = item.kind
                Task {
                    await self.removeAppleItem(kind: kind, identifier: appleId)
                }
            }
            return
        }

        var merged = item
        if merged.appleEventId == nil {
            merged.appleEventId = existing?.appleEventId
        }
        replaceItem(merged)
        refreshLocalConflicts()
        syncLocalBriefingWithCurrentActions()
        persistAndReloadWidgets()

        if merged.isBackgroundResearching {
            startPollingLiveResearch(itemId: merged.id)
        } else {
            cancelLiveResearchPollTask(itemId: merged.id)
        }
        if merged.isWhitePaperGenerating, let wpId = merged.whitePaperId {
            startPollingWhitePaper(reportId: wpId, itemId: merged.id)
        }
        if merged.isGeneratingGoogleSlides {
            let targetId = merged.whitePaperId ?? Self.briefSlidesReportId(for: merged.id)
            startPollingGoogleSlides(reportId: targetId, itemId: merged.id, isStandaloneBrief: merged.whitePaperId == nil)
        }
        if merged.isGeneratingGoogleSheet {
            let targetId = merged.whitePaperId ?? Self.briefSheetReportId(for: merged.id)
            startPollingGoogleSheet(reportId: targetId, itemId: merged.id, isStandaloneBrief: merged.whitePaperId == nil)
        }
        if merged.isGeneratingInfographic {
            let isStandalone = !merged.hasCompletedWhitePaper
            let targetId = isStandalone ? Self.briefInfographicReportId(for: merged.id) : (merged.whitePaperId ?? Self.briefInfographicReportId(for: merged.id))
            startPollingInfographic(reportId: targetId, itemId: merged.id, isStandaloneBrief: isStandalone)
        }
        if merged.isGeneratingVideo {
            let isStandalone = !merged.hasCompletedWhitePaper
            let targetId = isStandalone ? Self.briefVideoReportId(for: merged.id) : (merged.whitePaperId ?? Self.briefVideoReportId(for: merged.id))
            startPollingVideo(reportId: targetId, itemId: merged.id, isStandaloneBrief: isStandalone)
        }
        if merged.isGeneratingParallaxStory {
            let targetId = resolveParallaxStoryReportId(for: merged)
                ?? merged.whitePaperId
                ?? Self.briefVideoReportId(for: merged.id)
            let isStandalone = Self.isStandaloneArtifactReportId(targetId, itemId: merged.id)
            startPollingParallaxStory(reportId: targetId, itemId: merged.id, isStandaloneBrief: isStandalone)
        }
        if merged.kind == .calendarEvent && merged.status == .scheduled && preferences.syncAppleCalendar {
            let snapshot = merged
            let itemId = merged.id
            let req = accountSession.request(for: cloudSettings)
            Task {
                if let appleId = try? await EventKitBridge.shared.createOrUpdateCalendarEvent(for: snapshot),
                   self.accountSession.accepts(req, in: self.cloudSettings),
                   var current = self.actionItems.first(where: { $0.id == itemId && $0.status != .dismissed && $0.status != .undone }),
                   current.appleEventId != appleId {
                    current.appleEventId = appleId
                    self.replaceItem(current)
                    self.persistAndReloadWidgets()
                }
            }
        } else if merged.kind == .task && merged.status == .created && preferences.syncAppleReminders {
            let snapshot = merged
            let itemId = merged.id
            let req = accountSession.request(for: cloudSettings)
            Task {
                if let appleId = try? await EventKitBridge.shared.createOrUpdateReminder(
                    for: snapshot,
                    preferredListId: snapshot.suggestedReminderListId ?? self.preferences.appleRemindersDefaultListId
                ),
                   self.accountSession.accepts(req, in: self.cloudSettings),
                   var current = self.actionItems.first(where: { $0.id == itemId && $0.status != .dismissed && $0.status != .undone }),
                   current.appleEventId != appleId {
                    current.appleEventId = appleId
                    self.replaceItem(current)
                    self.persistAndReloadWidgets()
                }
            }
        }
    }

    // MARK: - Native Apple Reminders (EventKit-Authoritative Read/Write & Two-Way Sync)

    var defaultReminderScope: String {
        preferences.defaultReminderScope(in: appleReminderLists)
    }

    var defaultAppleReminderList: AppleReminderList? {
        preferences.defaultAppleReminderList(in: appleReminderLists)
    }

    func requestAppleRemindersAccess() async {
        let granted = await EventKitBridge.shared.ensureRemindersAccess()
        appleRemindersAuthorized = granted
        if granted {
            await refreshAppleReminders(promptIfNeeded: false, force: true)
            MeekerHaptics.actionApproved()
            showToast("Apple Reminders connected (\(appleReminderLists.count) list\(appleReminderLists.count == 1 ? "" : "s")).")
        } else {
            showToast("Enable Reminders access in iOS Settings → Meeker.")
        }
    }

    func refreshAppleReminders(promptIfNeeded: Bool = false, force: Bool = false) async {
        if !force && !promptIfNeeded && appleRemindersAuthorized == EventKitBridge.hasRemindersAuthorization {
            if activeReminderRefresh != nil { return }
            if let last = lastAppleRemindersRefreshAt, Date().timeIntervalSince(last) < 3.0 {
                return
            }
        }
        // EventKit fetch callbacks may finish out of order after edits or a change
        // in authorization. Only the latest request may update the displayed lists.
        let refresh = UUID()
        activeReminderRefresh = refresh
        defer { if activeReminderRefresh == refresh { activeReminderRefresh = nil } }

        let authorized: Bool
        if promptIfNeeded {
            authorized = await EventKitBridge.shared.ensureRemindersAccess()
        } else {
            authorized = EventKitBridge.hasRemindersAuthorization
        }
        guard activeReminderRefresh == refresh else { return }
        if appleRemindersAuthorized != authorized {
            appleRemindersAuthorized = authorized
        }
        guard authorized else {
            if !appleReminders.isEmpty { appleReminders = [] }
            if !appleReminderLists.isEmpty { appleReminderLists = [] }
            lastAppleRemindersRefreshAt = Date()
            if deviceAgendaStore.updateReminders(open: [], completedToday: [], completedLinkedIds: [], authorized: false) {
                scheduleWidgetTimelineReload()
            }
            return
        }

        async let snapshotTask = EventKitBridge.shared.fetchAllReminders(includeCompleted: false, promptIfNeeded: false)
        async let completedTodayTask = EventKitBridge.shared.fetchCompletedRemindersToday()
        let snapshot = await snapshotTask
        let completedToday = await completedTodayTask
        guard activeReminderRefresh == refresh else { return }
        if appleReminders != snapshot.reminders {
            appleReminders = snapshot.reminders
        }
        if appleReminderLists != snapshot.lists {
            appleReminderLists = snapshot.lists
        }
        lastAppleRemindersRefreshAt = Date()

        // Two-way sync: batch-check linked Apple Reminders off the main thread in one EventKit pass.
        var completedLinkedIds = Set<String>()
        if preferences.syncAppleReminders {
            let linkedOpenTasks = actionItems.filter {
                $0.kind == .task && $0.status == .created && $0.appleEventId != nil
            }
            let linkedIds = linkedOpenTasks.compactMap(\.appleEventId)
            if !linkedIds.isEmpty {
                let completedAppleIds = await EventKitBridge.shared.completedLinkedReminderIds(identifiers: linkedIds)
                completedLinkedIds = completedAppleIds
                for item in linkedOpenTasks {
                    guard activeReminderRefresh == refresh, preferences.syncAppleReminders else { return }
                    if let appleId = item.appleEventId, completedAppleIds.contains(appleId),
                       let current = actionItems.first(where: { $0.id == item.id && $0.appleEventId == appleId && $0.status == .created }) {
                        // Already completed in Apple Reminders — do not re-save EKReminder (avoids EKEventStoreChanged loop).
                        await toggleTaskCompleted(current, syncToEventKit: false)
                    }
                }
            }
        }

        if deviceAgendaStore.updateReminders(
            open: snapshot.reminders,
            completedToday: completedToday,
            completedLinkedIds: completedLinkedIds,
            authorized: true
        ) {
            scheduleWidgetTimelineReload()
        }
    }

    /// Mirrors the upcoming Apple Calendar window into the device-local App Group cache
    /// and reloads widgets only when the visible calendar occurrences changed.
    func refreshWidgetCalendarSnapshot() async {
        guard !isUITest else { return }
        let authorized = EventKitBridge.hasCalendarAuthorization
        guard authorized else {
            if deviceAgendaStore.updateCalendar(events: [], authorized: false) {
                scheduleWidgetTimelineReload()
            }
            return
        }
        let events = await EventKitBridge.shared.fetchCalendarSnapshotsForWidgets()
        if deviceAgendaStore.updateCalendar(events: events, authorized: true) {
            scheduleWidgetTimelineReload()
        }
    }

    func createMeekerReminderList() async {
        do {
            _ = try await EventKitBridge.shared.createReminderList(named: "Meeker")
            await refreshAppleReminders(promptIfNeeded: false, force: true)
            MeekerHaptics.actionApproved()
            showToast("Created the Meeker list in Apple Reminders.")
        } catch {
            MeekerHaptics.warning()
            showToast("Could not create list: \(error.localizedDescription)")
        }
    }

    func toggleAppleReminderCompleted(_ reminder: AppleReminderItem) async {
        let nextCompleted = !reminder.isCompleted
        if nextCompleted {
            appleReminders.removeAll { $0.id == reminder.id }
            MeekerHaptics.actionApproved()
        } else {
            MeekerHaptics.taskCompleted()
        }
        if deviceAgendaStore.recordReminderCompleted(id: reminder.id, completed: nextCompleted) {
            scheduleWidgetTimelineReload()
        }
        do {
            _ = try await EventKitBridge.shared.updateNativeReminder(id: reminder.id, isCompleted: nextCompleted)
            await refreshAppleReminders(promptIfNeeded: false, force: true)
            showToast(nextCompleted ? "Completed \"\(reminder.title)\" in \(reminder.listName)" : "Reopened \"\(reminder.title)\"")
        } catch {
            MeekerHaptics.warning()
            showToast("Reminders update failed: \(error.localizedDescription)")
            await refreshAppleReminders(promptIfNeeded: false, force: true)
        }
    }

    func createAppleReminder(
        title: String,
        notes: String = "",
        dueDate: String? = nil,
        dueTime: String? = nil,
        priority: ActionPriority = .normal,
        listId: String? = nil
    ) async throws {
        do {
            let created = try await EventKitBridge.shared.createNativeReminder(
                title: title,
                notes: notes,
                dueDate: dueDate,
                dueTime: dueTime,
                priority: priority,
                listId: listId,
                defaultListId: preferences.appleRemindersDefaultListId
            )
            await refreshAppleReminders(promptIfNeeded: false, force: true)
            MeekerHaptics.actionApproved()
            showToast("Added \"\(created.title)\" to \(created.listName)")
        } catch {
            MeekerHaptics.warning()
            throw error
        }
    }

    func updateAppleReminder(
        _ reminder: AppleReminderItem,
        title: String,
        notes: String,
        dueDate: String?,
        dueTime: String?? = nil,
        priority: ActionPriority,
        listId: String?
    ) async throws {
        do {
            let updated = try await EventKitBridge.shared.updateNativeReminder(
                id: reminder.id,
                title: title,
                notes: notes,
                dueDate: dueDate == reminder.dueDate ? nil : .some(dueDate),
                dueTime: dueTime,
                priority: priority,
                listId: listId == reminder.listId ? nil : listId
            )
            await refreshAppleReminders(promptIfNeeded: false, force: true)
            MeekerHaptics.actionApproved()
            showToast("Updated \"\(updated.title)\" (\(updated.listName))")
        } catch {
            MeekerHaptics.warning()
            throw error
        }
    }

    func snoozeAppleReminder(_ reminder: AppleReminderItem, byDays days: Int) async {
        let cal = Calendar.current
        let todayStart = cal.startOfDay(for: Date())
        let base: Date
        if let due = reminder.dueDate, let parsed = DateFormatting.parseISO(due) {
            base = max(cal.startOfDay(for: parsed), todayStart)
        } else {
            base = todayStart
        }
        let nextDate = cal.date(byAdding: .day, value: max(1, days), to: base) ?? todayStart
        let nextYMD = DateFormatting.ymdString(nextDate)
        do {
            _ = try await EventKitBridge.shared.updateNativeReminder(id: reminder.id, dueDate: .some(nextYMD))
            await refreshAppleReminders(promptIfNeeded: false, force: true)
            MeekerHaptics.lightTap()
            showToast("Snoozed \"\(reminder.title)\" to \(nextYMD)")
        } catch {
            MeekerHaptics.warning()
            showToast("Could not snooze reminder: \(error.localizedDescription)")
        }
    }

    func snoozeAppleReminderToNextMonday(_ reminder: AppleReminderItem) async {
        let cal = Calendar.current
        let now = Date()
        let base = max(now, reminder.dueDate.flatMap(DateFormatting.parseISO) ?? now)
        let weekday = cal.component(.weekday, from: base)
        let daysUntilMonday = ((9 - weekday) % 7 == 0) ? 7 : ((9 - weekday) % 7)
        await snoozeAppleReminder(reminder, byDays: daysUntilMonday)
    }

    func deleteAppleReminder(_ reminder: AppleReminderItem) async {
        appleReminders.removeAll { $0.id == reminder.id }
        MeekerHaptics.lightTap()
        do {
            try await EventKitBridge.shared.deleteNativeReminder(id: reminder.id)
            await refreshAppleReminders(promptIfNeeded: false, force: true)
            showToast("Deleted \"\(reminder.title)\" from \(reminder.listName)")
        } catch {
            MeekerHaptics.warning()
            showToast("Could not delete reminder: \(error.localizedDescription)")
            await refreshAppleReminders(promptIfNeeded: false, force: true)
        }
    }

    func applyLiveSavedSession(_ session: MeekerSession) {
        guard session.userId == cloudSettings.userId else { return }
        mergeRemoteSession(session)
        persistAndReloadWidgets()
        showToast("Saved Live Companion session to Memory.")
    }

    /// Fetches and caches a persisted Live Companion visual (graph, camera remix, or generated image)
    /// attached to a saved Memory session, downsampled off `@MainActor` via `DecodedImageCache`.
    func loadSessionVisualImage(sessionId: String, assetId: String) async -> UIImage? {
        let trimmedAsset = assetId.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedAsset.isEmpty else { return nil }
        let sessionGen = accountSession.generation
        let cacheKey = "sess_vis::\(sessionId)::\(trimmedAsset)"
        let maxPx = ThumbnailDecodePolicy.sessionVisualMaxPixelDimension
        if let cached = whitePaperAssetPayloads[cacheKey], !cached.data.isEmpty {
            ByteBoundedLRUPolicy.touch(cacheKey, in: &whitePaperAssetPayloadOrder)
            return await DecodedImageCache.shared.image(
                namespace: "session-visual",
                id: cacheKey,
                data: cached.data,
                maxPixelDimension: maxPx
            )
        }
        await ensureFirebaseAuthSession()
        guard accountSession.generation == sessionGen else { return nil }
        do {
            let fetched = try await performAuthedCloudCall {
                try await self.api.fetchSessionAssetData(sessionId: sessionId, assetId: trimmedAsset)
            }
            guard !fetched.data.isEmpty, accountSession.generation == sessionGen else { return nil }
            guard let image = await DecodedImageCache.shared.image(
                namespace: "session-visual",
                id: cacheKey,
                data: fetched.data,
                maxPixelDimension: maxPx
            ) else {
                return nil
            }
            guard accountSession.generation == sessionGen else { return nil }
            setWhitePaperAssetPayload(
                WhitePaperAssetPayload(mimeType: fetched.contentType, data: fetched.data),
                forKey: cacheKey
            )
            return image
        } catch {
            return nil
        }
    }

    // MARK: - Helpers

    private func convertPlanToItems(_ plan: PlanResponse, sessionId: String) -> [ActionItem] {
        var out: [ActionItem] = []
        for evt in plan.calendarEvents ?? [] {
            out.append(ActionItem(
                userId: cloudSettings.userId,
                sessionId: sessionId,
                kind: .calendarEvent,
                title: evt.title,
                notes: evt.description ?? "",
                status: .pending,
                start: evt.start,
                end: evt.end,
                allDay: evt.allDay,
                timeZone: evt.timeZone ?? TimeZone.current.identifier,
                uncertain: evt.uncertain ?? false,
                explicitCommand: evt.explicitCommand ?? false,
                sourceText: evt.sourceText,
                speaker: evt.speaker,
                conflictWarning: evt.conflictWarning
            ))
        }
        for t in plan.tasks ?? [] {
            out.append(ActionItem(
                userId: cloudSettings.userId,
                sessionId: sessionId,
                kind: .task,
                title: t.title,
                notes: t.notes ?? "",
                status: .pending,
                dueDate: (t.dueDate?.isEmpty == false) ? t.dueDate : nil,
                uncertain: t.uncertain ?? false,
                explicitCommand: t.explicitCommand ?? false,
                sourceText: t.sourceText,
                assignee: t.assignee,
                requestedBy: t.requestedBy
            ))
        }
        for q in plan.searchQueries ?? [] {
            let artifact = q.requestedArtifact ?? (q.whitePaper == true ? .whitepaper : nil)
            var noteParts: [String] = []
            if artifact == .slides {
                noteParts.append(q.requestedSlideCount.map { "\($0)-slide Google Slides deck" } ?? "Google Slides presentation")
            } else if artifact == .sheet {
                noteParts.append("Google Sheet workbook")
            } else if artifact == .infographic {
                let orient = (q.requestedInfographicOrientation ?? preferences.defaultInfographicOrientation).displayName
                noteParts.append("\(orient) Infographic")
            } else if artifact == .video {
                let modeLabel = (preferences.defaultVideoMode ?? .explainer).shortName
                let aspectLabel = (preferences.defaultVideoAspectRatio ?? .landscape).shortName
                noteParts.append("Video Overview (\(modeLabel) · \(aspectLabel))")
            } else if artifact == .whitepaper {
                noteParts.append("Full illustrated White Paper")
            }
            if let aud = q.audience, !aud.isEmpty { noteParts.append("Audience: \(aud)") }
            if let qNotes = q.notes, !qNotes.isEmpty { noteParts.append(qNotes) }
            out.append(ActionItem(
                userId: cloudSettings.userId,
                sessionId: sessionId,
                kind: .searchQuery,
                title: q.query,
                notes: noteParts.joined(separator: " · "),
                status: .pending,
                explicitCommand: q.explicitCommand ?? false,
                sourceText: q.sourceText,
                requestedArtifact: artifact,
                requestedSlideCount: q.requestedSlideCount,
                requestedInfographicOrientation: q.requestedInfographicOrientation,
                deliverableAudience: q.audience,
                deliverableInstructions: q.instructions
            ))
        }
        return out
    }

    private func mergeSessionActionItems(incoming: [ActionItem], editing: Bool) {
        let previous = actionItems.filter { $0.sessionId == activeSessionId }
        let otherSessions = actionItems.filter { $0.sessionId != activeSessionId }
        actionItems = CaptureExchange.merge(incoming: incoming, previous: previous, editing: editing) + otherSessions
        lastActionsETag = nil
    }

    private func replaceItem(_ updated: ActionItem) {
        lastActionsETag = nil
        if let idx = actionItems.firstIndex(where: { $0.id == updated.id }) {
            actionItems[idx] = updated
        } else {
            actionItems.insert(updated, at: 0)
        }
    }

    private func upsertActiveSessionRecord(rawText: String) {
        let title = ideasSummary
            .components(separatedBy: .newlines)
            .map { $0.replacingOccurrences(of: "- ", with: "").replacingOccurrences(of: "**", with: "").trimmingCharacters(in: .whitespaces) }
            .first(where: { !$0.isEmpty }) ?? String(rawText.prefix(54))
        let existing = sessions.first(where: { $0.id == activeSessionId })
        let hasStructuredCaptureArchive = (existing?.mathExpressions?.isEmpty == false) || (existing?.visuals?.isEmpty == false)
        let validCorrected = (proofResult?.corrected == rawText) ? proofResult?.corrected : (hasStructuredCaptureArchive ? existing?.correctedText : nil)
        let nowISO = DateFormatting.isoString()
        var record = MeekerSession(
            id: activeSessionId,
            userId: cloudSettings.userId,
            title: rawText.isEmpty ? "Unsent message" : (existing?.rawText.isEmpty == false ? existing?.title ?? title : title),
            rawText: hasStructuredCaptureArchive ? (existing?.rawText ?? rawText) : rawText,
            correctedText: validCorrected,
            liveSummary: hasStructuredCaptureArchive && !(existing?.liveSummary.isEmpty ?? true) ? (existing?.liveSummary ?? liveSummary) : liveSummary,
            ideasSummary: hasStructuredCaptureArchive && !(existing?.ideasSummary.isEmpty ?? true) ? (existing?.ideasSummary ?? ideasSummary) : ideasSummary,
            actionItemIds: activeSessionItems.map(\.id),
            mathExpressions: existing?.mathExpressions,
            visuals: existing?.visuals,
            compactionRatio: compaction?.ratioPercent,
            createdAt: existing?.createdAt ?? nowISO,
            updatedAt: nowISO
        )
        record.memoryEditedAt = existing?.memoryEditedAt
        record.pendingMemorySync = existing?.pendingMemorySync
        record.composerDraft = captureDraft.isEmpty ? nil : captureDraft
        let answers = captureAnswers.filter { rawText.contains($0.key) }
        record.captureAnswers = answers.isEmpty ? nil : answers
        if let idx = sessions.firstIndex(where: { $0.id == activeSessionId }) {
            sessions[idx] = record
        } else {
            sessions.insert(record, at: 0)
        }
    }

    private func buildLocalBriefingFallback(persist: Bool = true) {
        let hour = Calendar.current.component(.hour, from: Date())
        let greeting = hour < 12 ? "Good morning" : hour < 17 ? "Good afternoon" : "Good evening"
        let (upcoming, tasks, awaitingReview) = SharedStore.briefingSelection(from: actionItems, at: Date())

        let headline: String
        if let next = upcoming.first {
            headline = "Up next: \(next.title)"
        } else if !tasks.isEmpty {
            headline = "\(tasks.count) focus task\(tasks.count == 1 ? "" : "s") on deck"
        } else {
            headline = "All clear — tap the mic to capture a thought"
        }

        let bullets = upcoming.prefix(2).map { "Schedule: \($0.title)" } + tasks.prefix(2).map { "Focus: \($0.title)" }
        dailyBriefing = DailyBriefing(
            greeting: greeting,
            headline: headline,
            focusBullets: bullets.isEmpty ? ["Your day is open."] : bullets,
            conflicts: [],
            upcomingEvents: Array(upcoming.prefix(5)),
            priorityTasks: Array(tasks.prefix(5)),
            pendingApprovalsCount: awaitingReview
        )
        if persist {
            persistAndReloadWidgets()
        }
    }

    private func approvalToast(for item: ActionItem) -> String {
        switch item.kind {
        case .calendarEvent: return "Scheduled \"\(item.title)\""
        case .task: return "Added task \"\(item.title)\""
        case .searchQuery: return "Researched \"\(item.title)\""
        }
    }

    // MARK: - Opt-In Shareable Web Reader Links

    func createShareLink(
        for report: WhitePaperReport,
        ttlDays: Int = 14,
        includeVideo: Bool = true,
        includeParallaxStory: Bool = true,
        allowStudentSync: Bool? = nil,
        regenerate: Bool = false
    ) async throws -> ReportShareLinkInfo {
        let link = try await performAuthedCloudCall {
            try await self.api.createReportShareLink(
                reportId: report.id,
                ttlDays: ttlDays,
                includeSlidesLink: true,
                includeAudio: true,
                includeVideo: includeVideo,
                includeParallaxStory: includeParallaxStory,
                allowStudentSync: allowStudentSync,
                regenerate: regenerate
            )
        }
        var updated = report
        updated.shareToken = link.token
        updated.shareUrl = link.shareUrl
        updated.shareExpiresAt = link.expiresAt
        updated.shareAllowStudentSync = link.allowStudentSync
        whitePaperReports[report.id] = updated
        wpCache.saveReport(updated)
        persistAndReloadWidgets()
        return link
    }

    func revokeShareLink(for report: WhitePaperReport) async throws {
        try await performAuthedCloudCall {
            try await self.api.revokeReportShareLink(reportId: report.id)
        }
        var updated = report
        updated.shareToken = nil
        updated.shareUrl = nil
        updated.shareExpiresAt = nil
        updated.shareAllowStudentSync = nil
        whitePaperReports[report.id] = updated
        wpCache.saveReport(updated)
        persistAndReloadWidgets()
    }

    // MARK: - Proactive Morning Briefing & Remote Push Registration

    private static var stablePushDeviceId: String {
        let key = "meeker.stablePushDeviceId"
        if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty {
            return existing
        }
        let fresh = "ios_\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(16).lowercased())"
        UserDefaults.standard.set(fresh, forKey: key)
        return fresh
    }

    func syncMorningBriefingLocally() {
        MeekerNotificationManager.shared.syncMorningBriefingSchedule(
            enabled: preferences.morningBriefingEnabled,
            hour: preferences.morningBriefingHour,
            minute: preferences.morningBriefingMinute
        )
    }

    func syncPushDeviceRegistration(apnsToken: String? = nil) async {
        syncMorningBriefingLocally()
        guard hasCloudURL() else { return }
        let token = apnsToken ?? MeekerNotificationManager.shared.apnsDeviceTokenHex
        #if DEBUG
        let env = "sandbox"
        #else
        let env = "production"
        #endif
        _ = try? await performAuthedCloudCall {
            try await self.api.registerPushDevice(
                deviceId: Self.stablePushDeviceId,
                apnsToken: token,
                environment: env,
                timeZone: self.preferences.timeZone,
                morningBriefingEnabled: self.preferences.morningBriefingEnabled,
                morningBriefingHour: self.preferences.morningBriefingHour,
                morningBriefingMinute: self.preferences.morningBriefingMinute
            )
        }
    }

    func sendTestMorningBriefing() async {
        if hasCloudURL() {
            await syncPushDeviceRegistration()
            if let res = try? await performAuthedCloudCall({ try await self.api.sendTestBriefingPush() }) {
                if res.deliveredCount > 0 {
                    showToast("Sent remote push briefing to \(res.deliveredCount) device(s)!")
                    return
                }
                MeekerNotificationManager.shared.postLocalMorningBriefingNow(
                    title: res.preview.title,
                    body: res.preview.body
                )
                showToast("Sent Morning Briefing preview notification!")
                return
            }
        }
        let headline = dailyBriefing?.headline ?? "Your schedule and top tasks are ready."
        MeekerNotificationManager.shared.postLocalMorningBriefingNow(
            title: "Good Morning — Meeker Briefing",
            body: headline
        )
        showToast("Sent Morning Briefing notification!")
    }

    // MARK: - Real-Time Live Meeting Mode Studio

    func startCloudMeetingSession(title: String) async throws -> MeetingSession {
        try await performAuthedCloudCall {
            try await self.api.startMeetingSession(title: title.isEmpty ? nil : title)
        }
    }

    func uploadCloudMeetingChunk(
        meetingId: String,
        chunkIndex: Int,
        startSeconds: Int,
        durationSeconds: Int,
        audioData: Data,
        maxSpeakers: Int
    ) async throws -> MeetingChunkResponse {
        try await performAuthedCloudCall {
            try await self.api.uploadMeetingChunk(
                meetingId: meetingId,
                chunkIndex: chunkIndex,
                startSeconds: startSeconds,
                durationSeconds: durationSeconds,
                audioData: audioData,
                mimeType: "audio/wav",
                maxSpeakers: maxSpeakers
            )
        }
    }

    func renameCloudMeetingSpeakers(meetingId: String, speakerNames: [String: String]) async throws -> MeetingSession {
        try await performAuthedCloudCall {
            try await self.api.renameMeetingSpeakers(meetingId: meetingId, speakerNames: speakerNames)
        }
    }

    func finalizeCloudMeetingSession(
        meetingId: String,
        title: String?,
        expectedAccountBoundaryToken: UUID? = nil
    ) async throws -> MeetingFinalizeResponse {
        guard MeetingFinalizationPolicy.acceptsAccountBoundary(
            expectedToken: expectedAccountBoundaryToken,
            currentToken: accountBoundaryToken,
            isTaskCancelled: Task.isCancelled
        ) else {
            throw CancellationError()
        }
        let boundaryToken = expectedAccountBoundaryToken ?? accountBoundaryToken
        let res = try await performAuthedCloudCall {
            try await self.api.finalizeMeetingSession(meetingId: meetingId, title: title)
        }
        guard MeetingFinalizationPolicy.acceptsAccountBoundary(
            expectedToken: boundaryToken,
            currentToken: accountBoundaryToken,
            isTaskCancelled: Task.isCancelled
        ) else {
            throw CancellationError()
        }
        if let idx = sessions.firstIndex(where: { $0.id == res.session.id }) {
            sessions[idx] = res.session
        } else {
            sessions.insert(res.session, at: 0)
        }
        for item in res.actionItems {
            if let idx = actionItems.firstIndex(where: { $0.id == item.id }) {
                actionItems[idx] = item
            } else {
                actionItems.insert(item, at: 0)
            }
        }
        lastActionsETag = nil
        whitePaperReports[res.report.id] = res.report
        persistAndReloadWidgets()
        loadSessionIntoCapture(res.session)
        return res
    }

    func exportMeetingReportToGoogleDocs(_ report: WhitePaperReport) async throws -> WhitePaperGoogleDocExportResponse {
        await ensureFirebaseAuthSession(forceRefresh: cloudSettings.needsGoogleTokenRefresh())
        if (cloudSettings.googleAccessToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await signInWithGoogle()
            await ensureFirebaseAuthSession()
        }
        let chosenTheme = preferences.defaultDocThemeId
        return try await performAuthedCloudCall {
            try await self.api.exportWhitePaperToGoogleDocs(
                reportId: report.id,
                style: report.style,
                visualTheme: chosenTheme
            )
        }
    }

    func startMeetingRecapGoogleSlides(_ report: WhitePaperReport) async throws {
        await ensureFirebaseAuthSession(forceRefresh: cloudSettings.needsGoogleTokenRefresh())
        if (cloudSettings.googleAccessToken ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            await signInWithGoogle()
            await ensureFirebaseAuthSession()
        }
        let deckMode = preferences.brandKit?.defaultDeckMode ?? .executive
        let chosenTheme = preferences.defaultSlidesThemeId
        let updated = try await performAuthedCloudCall {
            try await self.api.startWhitePaperGoogleSlides(
                reportId: report.id,
                style: report.style,
                deckMode: deckMode,
                force: true,
                fallbackReport: report,
                visualTheme: chosenTheme
            )
        }
        whitePaperReports[updated.id] = updated
        wpCache.saveReport(updated)
        persistAndReloadWidgets()
        if updated.isGeneratingGoogleSlides || (!updated.hasCompletedGoogleSlides && updated.googleSlidesStatus != .failed) {
            startPollingGoogleSlides(reportId: updated.id, itemId: updated.actionItemId, isStandaloneBrief: false)
        }
    }
}
