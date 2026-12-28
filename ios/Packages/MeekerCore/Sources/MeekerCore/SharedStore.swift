#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// Persistent App Group state container shared instantaneously between the Meeker iOS app,
/// WidgetKit Home/Lock Screen widgets, Control Center widgets, Live Activities, and Siri App Intents.
public final class SharedStore: @unchecked Sendable {
    public static let appGroupIdentifier = "group.com.meeker.shared"
    public static let appGroupInfoKey = "MEEKER_APP_GROUP_ID"
    public static let shared = SharedStore()

    /// Resolves the platform-specific App Group identifier (e.g. `TEAMID.group.com.meeker.shared`
    /// under macOS App Sandbox on Mac Catalyst, or `group.com.meeker.shared` on iOS/iPadOS).
    public static func resolvedAppGroupIdentifier(infoDictionary: [String: Any]? = Bundle.main.infoDictionary) -> String {
        if let raw = infoDictionary?[appGroupInfoKey] as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty,
               !trimmed.contains("$("),
               !trimmed.hasPrefix("."),
               trimmed.hasSuffix(appGroupIdentifier) {
                return trimmed
            }
        }
        return appGroupIdentifier
    }

    public struct PersistedState: Codable, Sendable {
        public var sessions: [MeekerSession]
        public var actionItems: [ActionItem]
        public var preferences: UserPreferences
        public var cloudSettings: CloudSettings
        public var widgetFilter: WidgetFilterMode
        public var dailyBriefing: DailyBriefing?
        public var hasSeededDemo: Bool
        public var pendingMutations: [PendingCloudMutation]
        public var stateVersion: Int
        fileprivate var focusCheckpoint: FocusCheckpoint?

        public internal(set) var activeFocusSession: FocusSessionState? {
            get { focusCheckpoint?.restore(accountID: cloudSettings.userId, actions: actionItems) }
            set { focusCheckpoint = newValue.map { FocusCheckpoint($0, accountID: cloudSettings.userId) } }
        }

        /// Call inside mutate. If another process finished the reminder or a
        /// different session took its place, leave the current timer intact.
        public mutating func replaceFocus(
            _ expected: FocusCheckpoint?, with next: FocusSessionState?, accountID: String
        ) -> Bool {
            guard cloudSettings.userId == accountID, focusCheckpoint == expected else { return false }
            let proposed = next.map { FocusCheckpoint($0, accountID: accountID) }
            if let proposed, proposed.restore(accountID: accountID, actions: actionItems) == nil { return false }
            focusCheckpoint = proposed
            return true
        }

        fileprivate mutating func reconcileFocus() {
            if focusCheckpoint != nil, activeFocusSession == nil { focusCheckpoint = nil }
        }

        /// A failed transaction can return the last readable local content for display.
        /// Never use this transient, token-free snapshot to replace a live session.
        public fileprivate(set) var isReadOnlySnapshot = false
        /// True when `meeker-state-v1.json` existed on disk but failed JSON decoding
        /// and was quarantined instead of being overwritten with an empty state.
        public fileprivate(set) var isCorruptSnapshot = false
        public var lastLocalMutationAtISO: String?
        public var lastWidgetCloudFetchISO: String?
        public var studyNudges: [StudyReviewNudge]

        // Legacy snapshots use the original four account names. After a
        // sign-out, new sessions must not reuse slots that failed to delete.
        fileprivate var credentialNamespace: UUID?

        /// A widget request may outlive a foreground save, a credential rotation,
        /// or a full sign-out and sign-in of the same account.
        public func matchesWidgetRefresh(_ expected: Self, now: Date = .now) -> Bool {
            let settings = cloudSettings
            guard !Task.isCancelled, !isReadOnlySnapshot, !expected.isReadOnlySnapshot,
                  stateVersion == expected.stateVersion, credentialNamespace == expected.credentialNamespace,
                  settings == expected.cloudSettings, pendingMutations == expected.pendingMutations,
                  settings.shortAccountTag != nil, !settings.explicitlySignedOut,
                  !settings.serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let token = settings.firebaseIdToken,
                  !token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !settings.needsFirebaseTokenRefresh(now: now) else { return false }
            // Legacy opaque credentials use the existing expiry checks. A decoded
            // subject can veto a request, never establish authentication.
            if let subject = CloudSettings.decodeJWTSubject(token) { return subject == settings.userId }
            return true
        }

        fileprivate func slot(_ name: String) -> String {
            credentialNamespace.map { "\(name).\($0.uuidString)" } ?? name
        }

        public init(
            sessions: [MeekerSession] = [],
            actionItems: [ActionItem] = [],
            preferences: UserPreferences = UserPreferences(),
            cloudSettings: CloudSettings = CloudSettings(),
            widgetFilter: WidgetFilterMode = .pending,
            dailyBriefing: DailyBriefing? = nil,
            hasSeededDemo: Bool = false,
            pendingMutations: [PendingCloudMutation] = [],
            stateVersion: Int = 0,
            lastLocalMutationAtISO: String? = nil,
            lastWidgetCloudFetchISO: String? = nil,
            studyNudges: [StudyReviewNudge] = []
        ) {
            self.sessions = sessions
            self.actionItems = actionItems
            self.preferences = preferences
            self.cloudSettings = cloudSettings
            self.widgetFilter = widgetFilter
            self.dailyBriefing = dailyBriefing
            self.hasSeededDemo = hasSeededDemo
            self.pendingMutations = pendingMutations
            self.stateVersion = stateVersion
            self.lastLocalMutationAtISO = lastLocalMutationAtISO
            self.lastWidgetCloudFetchISO = lastWidgetCloudFetchISO
            self.studyNudges = studyNudges
        }

        private enum CodingKeys: String, CodingKey {
            case sessions, actionItems, preferences, cloudSettings, widgetFilter, dailyBriefing, hasSeededDemo, pendingMutations
            case stateVersion, lastLocalMutationAtISO, lastWidgetCloudFetchISO, credentialNamespace, focusCheckpoint, studyNudges
        }

        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.sessions = try c.decodeIfPresent([MeekerSession].self, forKey: .sessions) ?? []
            self.actionItems = try c.decodeIfPresent([ActionItem].self, forKey: .actionItems) ?? []
            self.preferences = try c.decodeIfPresent(UserPreferences.self, forKey: .preferences) ?? UserPreferences()
            self.cloudSettings = try c.decodeIfPresent(CloudSettings.self, forKey: .cloudSettings) ?? CloudSettings()
            self.widgetFilter = try c.decodeIfPresent(WidgetFilterMode.self, forKey: .widgetFilter) ?? .pending
            self.dailyBriefing = try c.decodeIfPresent(DailyBriefing.self, forKey: .dailyBriefing)
            self.hasSeededDemo = try c.decodeIfPresent(Bool.self, forKey: .hasSeededDemo) ?? false
            self.pendingMutations = try c.decodeIfPresent([PendingCloudMutation].self, forKey: .pendingMutations) ?? []
            self.stateVersion = try c.decodeIfPresent(Int.self, forKey: .stateVersion) ?? 0
            self.lastLocalMutationAtISO = try c.decodeIfPresent(String.self, forKey: .lastLocalMutationAtISO)
            self.lastWidgetCloudFetchISO = try c.decodeIfPresent(String.self, forKey: .lastWidgetCloudFetchISO)
            credentialNamespace = try c.decodeIfPresent(UUID.self, forKey: .credentialNamespace)
            // A malformed optional timer must never invalidate a conversation.
            focusCheckpoint = try? c.decodeIfPresent(FocusCheckpoint.self, forKey: .focusCheckpoint)
            self.studyNudges = (try? c.decodeIfPresent([StudyReviewNudge].self, forKey: .studyNudges)) ?? []
            reconcileFocus()
        }
    }

    private let fileURL: URL
    private let lockFileURL: URL
    private let tokenStore: any SecureTokenBackend
    private let lock = NSLock()
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    public init(directoryURL: URL? = nil, tokenStore: (any SecureTokenBackend)? = nil) {
        let baseDir: URL
        let groupId = Self.resolvedAppGroupIdentifier()
        if let directoryURL {
            baseDir = directoryURL
        } else if let groupURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: groupId)
                    ?? (groupId != Self.appGroupIdentifier
                        ? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier)
                        : nil) {
            baseDir = groupURL
        } else {
            baseDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
        }
        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        self.fileURL = baseDir.appendingPathComponent("meeker-state-v1.json")
        self.lockFileURL = baseDir.appendingPathComponent("meeker-state-v1.lock")
        self.tokenStore = tokenStore ?? KeychainTokenBackend()

        let enc = JSONEncoder()
        self.encoder = enc
        self.decoder = JSONDecoder()
    }

    static func retryInterrupted(_ operation: () -> Int32) -> Int32 {
        var result: Int32
        repeat { result = operation() } while result == -1 && errno == EINTR
        return result
    }

    // Even a load can migrate credentials and rewrite JSON. Only the fallback
    // below may read without the cross-process lock.
    private func withCrossProcessLock(_ body: () -> PersistedState) -> PersistedState {
        lock.lock()
        defer { lock.unlock() }
        let path = lockFileURL.path
        let fd = Self.retryInterrupted { open(path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600) }
        guard fd >= 0 else { return readOnlySnapshot() }
        defer { close(fd) }
        guard Self.retryInterrupted({ flock(fd, LOCK_EX) }) == 0 else { return readOnlySnapshot() }
        defer { _ = flock(fd, LOCK_UN) }
        return body()
    }

    /// The pinned clock never needs to hydrate credentials, migrate a file,
    /// seed an empty account or contact the server.
    public func focusWidgetTiming() -> FocusActivityState? {
        let state = withCrossProcessLock { decodeSnapshot() }
        guard !state.isReadOnlySnapshot else { return nil }
        return state.activeFocusSession.map(FocusActivityState.init)
    }

    /// Starts a Focus sprint on the requested open task (or top open confirmed task if `itemId == nil`)
    /// directly from Siri, Shortcuts, Control Center, or Interactive Widgets.
    @discardableResult
    public func startFocusTimer(itemId: String? = nil, minutes: Int = 25, now: Date = Date()) -> FocusSessionState? {
        let clampedMinutes = max(5, min(120, minutes))
        var started: FocusSessionState?
        _ = update { state in
            guard !state.isReadOnlySnapshot else { return false }
            let candidate: ActionItem?
            if let itemId, !itemId.isEmpty {
                candidate = state.actionItems.first { $0.id == itemId && $0.kind == .task && $0.status == .created }
            } else {
                candidate = AppleEntityLookup.openTasks(from: state.actionItems, limit: 1).first { $0.status == .created }
            }
            guard let target = candidate else { return false }
            let session = FocusSessionState(
                itemId: target.id,
                itemTitle: target.title,
                durationSeconds: clampedMinutes * 60,
                startedAt: now
            )
            state.activeFocusSession = session
            started = state.activeFocusSession
            return started != nil
        }
        return started
    }

    /// Pauses a running Focus timer or resumes a paused one atomically under the cross-process lock.
    @discardableResult
    public func toggleActiveFocusTimer(now: Date = Date()) -> FocusSessionState? {
        var updated: FocusSessionState?
        _ = update { state in
            guard !state.isReadOnlySnapshot, let current = state.activeFocusSession, !current.isFinished(at: now) else {
                return false
            }
            let next = current.isPaused ? current.resumed(at: now) : current.paused(at: now)
            state.activeFocusSession = next
            updated = state.activeFocusSession
            return updated != nil
        }
        return updated
    }

    /// Sets the Focus timer running state explicitly for `ControlWidgetToggle` (`SetValueIntent`).
    /// When turning on with no active session, starts a 25-minute sprint on the top open confirmed task.
    @discardableResult
    public func setFocusTimerRunning(_ running: Bool, now: Date = Date()) -> FocusSessionState? {
        var updated: FocusSessionState?
        _ = update { state in
            guard !state.isReadOnlySnapshot else { return false }
            if let current = state.activeFocusSession, !current.isFinished(at: now) {
                if running && current.isPaused {
                    state.activeFocusSession = current.resumed(at: now)
                } else if !running && !current.isPaused {
                    state.activeFocusSession = current.paused(at: now)
                }
                updated = state.activeFocusSession
                return true
            }
            guard running,
                  let target = AppleEntityLookup.openTasks(from: state.actionItems, limit: 1).first(where: { $0.status == .created }) else {
                return false
            }
            state.activeFocusSession = FocusSessionState(itemId: target.id, itemTitle: target.title, startedAt: now)
            updated = state.activeFocusSession
            return updated != nil
        }
        return updated
    }

    /// Extends the active Focus sprint by `minutes` (clamped 1...60) atomically under the cross-process lock.
    @discardableResult
    public func extendActiveFocusTimer(minutes: Int = 5, now: Date = Date()) -> FocusSessionState? {
        let clampedMinutes = max(1, min(60, minutes))
        var updated: FocusSessionState?
        _ = update { state in
            guard !state.isReadOnlySnapshot, let current = state.activeFocusSession else { return false }
            state.activeFocusSession = current.extended(bySeconds: clampedMinutes * 60, at: now)
            updated = state.activeFocusSession
            return updated != nil
        }
        return updated
    }

    public func load() -> PersistedState {
        withCrossProcessLock {
            readLocked()
        }
    }

    @discardableResult
    public func mutate(_ transform: (inout PersistedState) -> Void) -> PersistedState {
        update { state in
            transform(&state)
            return true
        }
    }

    /// Persists an app snapshot under the cross-process lock, informing the caller whether another
    /// process (WidgetKit, AppIntents, Siri) advanced `stateVersion` since `expectedVersion` so
    /// out-of-process edits can be merged instead of overwritten.
    @discardableResult
    public func persistAppSnapshot(
        expectedVersion: Int,
        _ apply: (inout PersistedState, _ hadExternalUpdates: Bool) -> Void
    ) -> PersistedState {
        update { state in
            let hadExternal = state.stateVersion > expectedVersion
            apply(&state, hadExternal)
            return true
        }
    }

    /// Explicitly recovers from a corrupt `meeker-state-v1.json` snapshot after ensuring its bytes
    /// are preserved in a quarantine backup file. Moves the corrupt primary file aside and writes
    /// a fresh writable state so the user is never permanently locked out.
    @discardableResult
    public func recoverFromCorruptSnapshot() -> PersistedState {
        withCrossProcessLock {
            let current = decodeSnapshot(quarantineOnCorruption: true)
            guard current.isCorruptSnapshot else {
                return readLocked()
            }
            let fm = FileManager.default
            try? fm.removeItem(at: fileURL)
            let fresh = PersistedState()
            guard writeScrubbedJSONLocked(fresh) else {
                return readOnlySnapshot()
            }
            return readLocked()
        }
    }

    /// Mutates and persists state only if the store is writable, still belongs to
    /// `expectedAccountKey`, and `transform` returns `true` (actually mutating state).
    /// Returning `false` skips writing and leaves `stateVersion` unchanged.
    @discardableResult
    public func updateIfAccountMatches(
        expectedAccountKey: String,
        _ transform: (inout PersistedState) -> Bool
    ) -> Bool {
        guard !expectedAccountKey.isEmpty else { return false }
        var accepted = false
        let result = update { state in
            guard !state.isReadOnlySnapshot,
                  AccountSession.key(for: state.cloudSettings) == expectedAccountKey else {
                return false
            }
            guard transform(&state) else { return false }
            accepted = true
            return true
        }
        return accepted && !result.isReadOnlySnapshot
    }

    /// Mutates and persists state only if the store is writable and still belongs
    /// to `expectedAccountKey` (`AccountSession.key(for:)`). Returns `false` without
    /// writing if the snapshot is read-only or the active account changed mid-flight.
    @discardableResult
    public func mutateIfAccountMatches(
        expectedAccountKey: String,
        _ transform: (inout PersistedState) -> Void
    ) -> Bool {
        updateIfAccountMatches(expectedAccountKey: expectedAccountKey) { state in
            transform(&state)
            return true
        }
    }

    /// Offline captures can coexist with unrelated edits, but must still belong
    /// to the same account session when the file is written.
    @discardableResult
    public func applyShortcut(
        matching expected: PersistedState,
        _ transform: (inout PersistedState) -> Void
    ) -> PersistedState? {
        var accepted = false
        let result = update { state in
            guard !Task.isCancelled, !expected.isReadOnlySnapshot,
                  state.credentialNamespace == expected.credentialNamespace,
                  state.cloudSettings.userId == expected.cloudSettings.userId,
                  state.cloudSettings.serverURL == expected.cloudSettings.serverURL,
                  state.cloudSettings.explicitlySignedOut == expected.cloudSettings.explicitlySignedOut
            else { return false }
            transform(&state)
            accepted = true
            return true
        }
        return accepted && !result.isReadOnlySnapshot ? result : nil
    }

    /// Order request submission with account changes, including switches that
    /// happen while the API client is still preparing a request.
    func startWidgetTask(_ task: URLSessionDataTask, matching expected: PersistedState) -> Bool {
        var started = false
        _ = withCrossProcessLock {
            let current = readLocked()
            if current.matchesWidgetRefresh(expected) {
                task.resume()
                started = true
            }
            return current
        }
        return started
    }

    /// Check and write under the same cross-process lock. A rejected refresh
    /// must not increment the revision, reconcile a timer or rewrite credentials.
    @discardableResult
    public func applyWidgetRefresh(
        matching expected: PersistedState,
        _ transform: (inout PersistedState) -> Void
    ) -> PersistedState? {
        var accepted = false
        let result = update { state in
            guard state.matchesWidgetRefresh(expected) else { return false }
            transform(&state)
            accepted = true
            return true
        }
        return accepted && !result.isReadOnlySnapshot ? result : nil
    }

    private func update(_ apply: (inout PersistedState) -> Bool) -> PersistedState {
        withCrossProcessLock {
            var state = readLocked()
            guard !state.isReadOnlySnapshot else { return state }
            let previous = state.cloudSettings
            let wasSignedOut = previous.explicitlySignedOut
            guard apply(&state) else { return state }
            state.reconcileFocus()
            state.stateVersion += 1
            let signedOut = state.cloudSettings.explicitlySignedOut
            if signedOut { state.cloudSettings.clearLocalTokens() }
            // The new file can outlive an interrupted Keychain update. A direct
            // account switch must never look up the previous account's slots.
            let hadIdentity = previous.userId != "sandbox_user" || previous.firebaseIdToken != nil
                || previous.firebaseRefreshToken != nil || previous.googleAccessToken != nil
                || previous.googleRefreshToken != nil
            let switching = !wasSignedOut && hadIdentity && previous.userId != state.cloudSettings.userId
            if switching || (signedOut && !wasSignedOut) || (wasSignedOut && state.credentialNamespace == nil) {
                let oldSlots = [TokenAccount.firebaseIdToken, TokenAccount.firebaseRefreshToken,
                                TokenAccount.googleAccessToken, TokenAccount.googleRefreshToken].map(state.slot)
                state.credentialNamespace = UUID()
                guard writeLocked(state) else { return readOnlySnapshot() }
                for slot in oldSlots { tokenStore.delete(account: slot) }
            } else {
                guard writeLocked(state) else { return readOnlySnapshot() }
            }
            return state
        }
    }

    public func seedStarterDataIfNeeded() -> PersistedState {
        let existing = load()
        guard !existing.isReadOnlySnapshot, !existing.hasSeededDemo,
              existing.actionItems.isEmpty, existing.sessions.isEmpty else {
            return existing
        }
        return mutate { state in
            guard !state.hasSeededDemo && state.actionItems.isEmpty && state.sessions.isEmpty else { return }
            state.hasSeededDemo = true
            let now = Date()
            let cal = Calendar.current
            let nextMeeting = cal.date(byAdding: .hour, value: 2, to: now) ?? now
            let nextMeetingEnd = cal.date(byAdding: .minute, value: 30, to: nextMeeting) ?? nextMeeting
            let tomorrowYmd = DateFormatting.ymdString(cal.date(byAdding: .day, value: 1, to: now) ?? now)
            let todayYmd = DateFormatting.ymdString(now)
            let sessionId = "sess_welcome"

            let session = MeekerSession(
                id: sessionId,
                userId: state.cloudSettings.userId,
                title: "Morning planning & quick errands",
                rawText: "Remind me to renew my passport by tomorrow, grab oat milk today, schedule a quick sync with Alex in two hours, and look up the best pour-over coffee shops in Tokyo.",
                correctedText: "Remind me to renew my passport by tomorrow, grab oat milk today, schedule a quick sync with Alex in two hours, and look up the best pour-over coffee shops in Tokyo.",
                liveSummary: "- Renew passport by **tomorrow**\n- Grab oat milk today\n- Quick sync with **Alex** in 2 hours\n- Look up Tokyo pour-over coffee shops",
                ideasSummary: "- Handle passport renewal and quick grocery run\n- Sync with **Alex** on upcoming plans",
                actionItemIds: ["act_demo_1", "act_demo_2", "act_demo_3", "act_demo_4"],
                compactionRatio: 52.0
            )
            state.sessions = [session]
            state.actionItems = [
                ActionItem(
                    id: "act_demo_1",
                    userId: state.cloudSettings.userId,
                    sessionId: sessionId,
                    kind: .calendarEvent,
                    title: "Quick sync with Alex",
                    notes: "Review priorities for the week",
                    status: .pending,
                    start: DateFormatting.localISOString(nextMeeting),
                    end: DateFormatting.localISOString(nextMeetingEnd),
                    allDay: false,
                    timeZone: TimeZone.current.identifier,
                    explicitCommand: true,
                    sourceText: "schedule a quick sync with Alex in two hours"
                ),
                ActionItem(
                    id: "act_demo_2",
                    userId: state.cloudSettings.userId,
                    sessionId: sessionId,
                    kind: .task,
                    title: "Grab oat milk",
                    notes: "Stopped by the corner market",
                    status: .created,
                    dueDate: todayYmd,
                    explicitCommand: true,
                    sourceText: "grab oat milk today",
                    pinned: true
                ),
                ActionItem(
                    id: "act_demo_3",
                    userId: state.cloudSettings.userId,
                    sessionId: sessionId,
                    kind: .task,
                    title: "Renew passport",
                    notes: "Check photo requirements and submit online",
                    status: .pending,
                    dueDate: tomorrowYmd,
                    explicitCommand: true,
                    sourceText: "Remind me to renew my passport by tomorrow"
                ),
                ActionItem(
                    id: "act_demo_4",
                    userId: state.cloudSettings.userId,
                    sessionId: sessionId,
                    kind: .searchQuery,
                    title: "Best pour-over coffee shops in Tokyo",
                    status: .pending,
                    explicitCommand: true,
                    sourceText: "look up the best pour-over coffee shops in Tokyo"
                ),
            ]
        }
    }

    // MARK: - Interactive Widget Mutations

    /// Outcome of an atomic background task mutation (e.g. notification quick action) so callers
    /// can mirror EventKit state, clear invalidated Focus Live Activities, and target widget reloads
    /// without TOCTOU races across separate `load()`/`mutate()` calls.
    public struct BackgroundTaskActionResult: Equatable, Sendable {
        public let item: ActionItem
        public let previousStatus: ActionItemStatus
        public let clearedFocus: Bool
        public let mutation: PendingCloudMutation
    }

    /// Atomically completes (or, when `allowReopen` is `true`, toggles) a task, enqueues a durable
    /// `PendingCloudMutation`, prunes `dailyBriefing`, updates `lastLocalMutationAtISO`, and reports
    /// whether an active Focus session on that task was cleared. Returns `nil` without bumping
    /// `stateVersion` if the item is missing, not a `.task`, in a terminal state (`.dismissed`/`.undone`),
    /// already `.completed` with `allowReopen == false`, the snapshot is read-only, or `expectedAccountKey`
    /// does not match.
    @discardableResult
    public func completeOrReopenTaskFromBackground(
        itemId: String,
        allowReopen: Bool = true,
        expectedAccountKey: String? = nil,
        referenceDate: Date = Date()
    ) -> BackgroundTaskActionResult? {
        guard !itemId.isEmpty else { return nil }
        var outcome: BackgroundTaskActionResult?
        let persisted = update { state in
            if let expectedAccountKey {
                guard !expectedAccountKey.isEmpty,
                      AccountSession.key(for: state.cloudSettings) == expectedAccountKey else {
                    return false
                }
            }
            guard let idx = state.actionItems.firstIndex(where: { $0.id == itemId }) else { return false }
            var item = state.actionItems[idx]
            guard item.kind == .task,
                  item.status != .dismissed,
                  item.status != .undone else {
                return false
            }
            if item.status == .completed && !allowReopen {
                return false
            }
            let previousStatus = item.status
            let hadFocus = state.activeFocusSession?.itemId == item.id
            if item.status == .completed {
                item.status = item.externalId != nil ? .created : .pending
            } else {
                item.status = .completed
            }
            let nowISO = DateFormatting.isoString(referenceDate)
            item.updatedAt = nowISO
            state.actionItems[idx] = item
            state.lastLocalMutationAtISO = nowISO
            let mut = PendingCloudMutation(
                itemId: item.id,
                kind: item.status == .completed ? .complete : .uncomplete,
                queuedAt: nowISO
            )
            state.pendingMutations = OfflineMutationQueue.enqueue(mut, into: state.pendingMutations)
            Self.pruneDailyBriefing(
                in: &state,
                removedTitle: item.status == .completed ? item.title : nil,
                referenceDate: referenceDate
            )
            outcome = BackgroundTaskActionResult(
                item: item,
                previousStatus: previousStatus,
                clearedFocus: hadFocus && item.status == .completed,
                mutation: mut
            )
            return true
        }
        return persisted.isReadOnlySnapshot ? nil : outcome
    }

    /// Atomically snoozes an open task by `days` (`>= 1`), enqueues a durable `.update`
    /// `PendingCloudMutation`, prunes `dailyBriefing`, and updates `lastLocalMutationAtISO`.
    /// Returns `nil` without bumping `stateVersion` if the item is missing, not an open `.task`
    /// (`.completed`/`.dismissed`/`.undone` are ignored), the snapshot is read-only, or
    /// `expectedAccountKey` mismatches.
    @discardableResult
    public func snoozeTaskFromBackground(
        itemId: String,
        byDays days: Int = 1,
        referenceDate: Date = Date(),
        expectedAccountKey: String? = nil
    ) -> BackgroundTaskActionResult? {
        guard !itemId.isEmpty else { return nil }
        var outcome: BackgroundTaskActionResult?
        let cal = Calendar.current
        let persisted = update { state in
            if let expectedAccountKey {
                guard !expectedAccountKey.isEmpty,
                      AccountSession.key(for: state.cloudSettings) == expectedAccountKey else {
                    return false
                }
            }
            guard let idx = state.actionItems.firstIndex(where: { $0.id == itemId }) else { return false }
            var item = state.actionItems[idx]
            guard item.kind == .task,
                  item.status != .completed,
                  item.status != .dismissed,
                  item.status != .undone else {
                return false
            }
            let previousStatus = item.status
            let due = ReminderDeadline(item.dueDate, referenceDate: referenceDate, calendar: cal)
            let nextDate = cal.date(byAdding: .day, value: max(1, days), to: due.baseDay) ?? due.baseDay
            let nowISO = DateFormatting.isoString(referenceDate)
            item.dueDate = due.moved(to: nextDate)
            item.updatedAt = nowISO
            state.actionItems[idx] = item
            state.lastLocalMutationAtISO = nowISO
            let mut = PendingCloudMutation(itemId: item.id, kind: .update, queuedAt: nowISO)
            state.pendingMutations = OfflineMutationQueue.enqueue(mut, into: state.pendingMutations)
            Self.pruneDailyBriefing(in: &state, referenceDate: referenceDate)
            outcome = BackgroundTaskActionResult(
                item: item,
                previousStatus: previousStatus,
                clearedFocus: false,
                mutation: mut
            )
            return true
        }
        return persisted.isReadOnlySnapshot ? nil : outcome
    }

    @discardableResult
    public func toggleTaskCompletion(itemId: String) -> ActionItem? {
        var updated: ActionItem?
        let result = mutate { state in
            guard let idx = state.actionItems.firstIndex(where: { $0.id == itemId }) else { return }
            var item = state.actionItems[idx]
            if item.status == .completed {
                item.status = item.externalId != nil ? .created : .pending
            } else {
                item.status = .completed
            }
            let nowISO = DateFormatting.isoString()
            item.updatedAt = nowISO
            state.actionItems[idx] = item
            state.lastLocalMutationAtISO = nowISO
            updated = item
            Self.pruneDailyBriefing(in: &state, removedTitle: item.status == .completed ? item.title : nil)
        }
        return result.isReadOnlySnapshot ? nil : updated
    }

    @discardableResult
    public func approveActionLocally(itemId: String, externalId: String? = nil) -> ActionItem? {
        var updated: ActionItem?
        let result = mutate { state in
            guard let idx = state.actionItems.firstIndex(where: { $0.id == itemId }) else { return }
            var item = state.actionItems[idx]
            switch item.kind {
            case .calendarEvent: item.status = .scheduled
            case .task: item.status = .created
            case .searchQuery: item.status = .completed
            }
            if let externalId { item.externalId = externalId }
            let nowISO = DateFormatting.isoString()
            item.error = nil
            item.updatedAt = nowISO
            state.actionItems[idx] = item
            state.lastLocalMutationAtISO = nowISO
            updated = item
            Self.pruneDailyBriefing(in: &state)
        }
        return result.isReadOnlySnapshot ? nil : updated
    }

    @discardableResult
    public func dismissActionLocally(itemId: String) -> ActionItem? {
        var updated: ActionItem?
        let result = mutate { state in
            guard let idx = state.actionItems.firstIndex(where: { $0.id == itemId }) else { return }
            let removedTitle = state.actionItems[idx].title
            let nowISO = DateFormatting.isoString()
            state.actionItems[idx].status = .dismissed
            state.actionItems[idx].externalId = nil
            state.actionItems[idx].updatedAt = nowISO
            state.lastLocalMutationAtISO = nowISO
            updated = state.actionItems[idx]
            Self.pruneDailyBriefing(in: &state, removedTitle: removedTitle)
        }
        return result.isReadOnlySnapshot ? nil : updated
    }

    @discardableResult
    public func snoozeTask(itemId: String, byDays days: Int = 1, referenceDate: Date = Date()) -> ActionItem? {
        var updated: ActionItem?
        let cal = Calendar.current
        let result = mutate { state in
            guard let idx = state.actionItems.firstIndex(where: { $0.id == itemId }) else { return }
            var item = state.actionItems[idx]
            let due = ReminderDeadline(item.dueDate, referenceDate: referenceDate, calendar: cal)
            let nextDate = cal.date(byAdding: .day, value: max(1, days), to: due.baseDay) ?? due.baseDay
            let nowISO = DateFormatting.isoString(referenceDate)
            item.dueDate = due.moved(to: nextDate)
            item.updatedAt = nowISO
            state.actionItems[idx] = item
            state.lastLocalMutationAtISO = nowISO
            updated = item
            Self.pruneDailyBriefing(in: &state, referenceDate: referenceDate)
        }
        return result.isReadOnlySnapshot ? nil : updated
    }

    /// Select commitments before applying row limits so proposals cannot crowd them out.
    public static func briefingSelection(
        from items: [ActionItem], at now: Date
    ) -> (events: [ActionItem], tasks: [ActionItem], pendingCount: Int) {
        let events = items.compactMap { item -> (item: ActionItem, start: Date)? in
            guard item.kind == .calendarEvent, item.status == .scheduled else { return nil }
            let event = CalendarAgendaEvent(item: item)
            guard let start = event.start, let end = event.end, end > now else { return nil }
            return (item, start)
        }.sorted { $0.start < $1.start }.map(\.item)
        let tasks = items.filter { $0.kind == .task && $0.status == .created }
        return (events, ActionSyncMerger.sortTasks(tasks, by: .smart), items.count { $0.awaitingResponse })
    }

    /// Reconciles `state.dailyBriefing` in place against current `state.actionItems` so dismissed,
    /// undone, completed, or edited items never linger in Today Hub or Home Screen widgets.
    public static func pruneDailyBriefing(
        in state: inout PersistedState,
        removedTitle: String? = nil,
        referenceDate: Date = Date()
    ) {
        guard var briefing = state.dailyBriefing else { return }

        let (upcomingEvents, openTasks, pendingCount) = briefingSelection(from: state.actionItems, at: referenceDate)

        let todayYmd = DateFormatting.ymdString(referenceDate)
        let overdueCount = openTasks.filter { task in
            guard let day = ReminderDay.dayKey(task.dueDate) else { return false }
            return day < todayYmd
        }.count

        var staleTitles = state.actionItems
            .filter { $0.status == .dismissed || $0.status == .undone }
            .map(\.title)
        let currentTitles = Set((upcomingEvents + openTasks).map { $0.title.lowercased() })
        for old in briefing.upcomingEvents + briefing.priorityTasks where !currentTitles.contains(old.title.lowercased()) {
            staleTitles.append(old.title)
        }
        if let removedTitle, !removedTitle.isEmpty {
            staleTitles.append(removedTitle)
        }

        let activeEventTitles = Set(upcomingEvents.map { $0.title.lowercased() })
        briefing.upcomingEvents = Array(upcomingEvents.prefix(5))
        briefing.priorityTasks = Array(openTasks.prefix(5))
        briefing.pendingApprovalsCount = pendingCount
        briefing.conflicts = briefing.conflicts.filter { conflict in
            activeEventTitles.contains(conflict.proposedTitle.lowercased())
                && !textMentionsAnyTitle(conflict.proposedTitle, titles: staleTitles)
        }

        let cleanedBullets = briefing.focusBullets.filter { bullet in
            if bullet.hasPrefix("Schedule: ") { return upcomingEvents.prefix(2).contains { bullet == "Schedule: \($0.title)" } }
            if bullet.hasPrefix("Focus: ") { return openTasks.prefix(2).contains { bullet == "Focus: \($0.title)" } }
            return !textMentionsAnyTitle(bullet, titles: staleTitles)
        }
        if cleanedBullets.isEmpty {
            let rebuilt = upcomingEvents.prefix(2).map { "Schedule: \($0.title)" }
                + openTasks.prefix(2).map { "Focus: \($0.title)" }
            briefing.focusBullets = rebuilt.isEmpty
                ? ["Start a voice dump to extract events, tasks, and answers."]
                : rebuilt
        } else {
            briefing.focusBullets = cleanedBullets
        }

        let headlineMentionsStale = textMentionsAnyTitle(briefing.headline, titles: staleTitles)
        let headlineLower = briefing.headline.lowercased()
        let headlineMentionsStaleCount =
            (pendingCount == 0 && (headlineLower.contains("ready to approve") || headlineLower.contains("waiting for review")))
            || (openTasks.isEmpty && (headlineLower.contains("focus task") || headlineLower.contains("open task") || headlineLower.contains("overdue task")))
        let noActionableItems = pendingCount == 0 && upcomingEvents.isEmpty && openTasks.isEmpty

        if briefing.headline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (briefing.headline.hasPrefix("Up next: ") && briefing.headline != upcomingEvents.first.map { "Up next: \($0.title)" })
            || noActionableItems
            || headlineMentionsStale
            || headlineMentionsStaleCount {
            briefing.headline = deterministicBriefingHeadline(
                pendingCount: pendingCount,
                overdueCount: overdueCount,
                nextEventTitle: upcomingEvents.first?.title,
                openTasksCount: openTasks.count
            )
        }

        state.dailyBriefing = briefing
    }

    private static func deterministicBriefingHeadline(
        pendingCount: Int,
        overdueCount: Int,
        nextEventTitle: String?,
        openTasksCount: Int
    ) -> String {
        if overdueCount > 0 {
            return "\(overdueCount) overdue task\(overdueCount == 1 ? "" : "s") need attention"
        } else if pendingCount > 0 {
            return "\(pendingCount) captured item\(pendingCount == 1 ? "" : "s") ready to approve"
        } else if let nextEventTitle, !nextEventTitle.isEmpty {
            return "Up next: \(nextEventTitle)"
        } else if openTasksCount > 0 {
            return "\(openTasksCount) focus task\(openTasksCount == 1 ? "" : "s") on deck"
        } else {
            return "All clear — tap the mic to capture a thought"
        }
    }

    private static func textMentionsAnyTitle(_ text: String, titles: [String]) -> Bool {
        let haystack = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !haystack.isEmpty else { return false }
        let stopWords: Set<String> = [
            "the", "and", "for", "with", "about", "from", "into", "this", "that", "your", "have", "will", "task", "event",
        ]
        for rawTitle in titles {
            let needle = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard needle.count >= 3 else { continue }
            if haystack.contains(needle) { return true }
            let words = needle
                .map { ($0.isLetter || $0.isNumber || $0.isWhitespace) ? $0 : Character(" ") }
            let tokens = String(words)
                .split(whereSeparator: \.isWhitespace)
                .map(String.init)
                .filter { $0.count >= 3 && !stopWords.contains($0) }
            if tokens.count >= 2 && tokens.allSatisfy({ haystack.contains($0) }) {
                return true
            }
        }
        return false
    }

    @discardableResult
    public func togglePin(itemId: String) -> ActionItem? {
        var updated: ActionItem?
        let result = mutate { state in
            guard let idx = state.actionItems.firstIndex(where: { $0.id == itemId }) else { return }
            var item = state.actionItems[idx]
            let nowISO = DateFormatting.isoString()
            item.pinned = !(item.pinned ?? false)
            item.updatedAt = nowISO
            state.actionItems[idx] = item
            state.lastLocalMutationAtISO = nowISO
            updated = item
        }
        return result.isReadOnlySnapshot ? nil : updated
    }

    @discardableResult
    public func cycleAutonomyMode() -> AutonomyMode {
        mutate { state in
            state.preferences.autonomyMode = state.preferences.autonomyMode.next
            state.preferences.updatedAt = DateFormatting.isoString()
        }.preferences.autonomyMode
    }

    @discardableResult
    public func cycleWidgetFilter() -> WidgetFilterMode {
        mutate { state in
            state.widgetFilter = state.widgetFilter.next
        }.widgetFilter
    }

    // MARK: - Widget Snapshot Builder

    public func buildWidgetSnapshot(referenceDate: Date = Date()) -> WidgetSnapshot {
        let state = load()
        return Self.makeWidgetSnapshot(from: state, referenceDate: referenceDate)
    }

    private static func rankedOpenTasks(in active: [ActionItem]) -> [ActionItem] {
        ActionSyncMerger.sortTasks(active.filter { $0.kind == .task && $0.status != .completed }, by: .smart)
    }

    public static func makeWidgetSnapshot(from state: PersistedState, referenceDate: Date = Date()) -> WidgetSnapshot {
        makeWidgetSnapshot(from: state, referenceDate: referenceDate, orderedOpenTasks: nil)
    }

    static func makeWidgetSnapshot(
        from state: PersistedState, referenceDate: Date, orderedOpenTasks: [ActionItem]?
    ) -> WidgetSnapshot {
        let cal = Calendar.current
        let active = state.actionItems.filter { $0.status != .dismissed && $0.status != .undone }

        let pending = active
            .filter { $0.status == .pending && !$0.isAnyBackgroundJobActive }
            .sorted {
                if $0.explicitCommand != $1.explicitCommand { return $0.explicitCommand && !$1.explicitCommand }
                return $0.updatedAt > $1.updatedAt
            }

        let openTasks = orderedOpenTasks ?? rankedOpenTasks(in: active)

        let todayYmd = DateFormatting.ymdString(referenceDate)
        let overdueTasksCount = openTasks.filter { task in
            guard let day = ReminderDay.dayKey(task.dueDate) else { return false }
            return day < todayYmd
        }.count

        let completedToday = state.actionItems.filter { item in
            guard item.kind == .task && item.status == .completed else { return false }
            if let date = DateFormatting.parseISO(item.updatedAt) {
                return cal.isDate(date, inSameDayAs: referenceDate)
            }
            return item.updatedAt.hasPrefix(todayYmd)
        }.count

        let events = active
            .filter { $0.kind == .calendarEvent }
            .sorted { ($0.start ?? "9999") < ($1.start ?? "9999") }
        let nowPrefix = DateFormatting.localISOString(referenceDate)
        let nextEvent = events.first(where: { ($0.start ?? "") >= nowPrefix }) ?? events.first

        let staleTitles = state.actionItems
            .filter { $0.status == .dismissed || $0.status == .undone }
            .map(\.title)
        let hasActionableItems = !pending.isEmpty || !openTasks.isEmpty || nextEvent != nil
        let briefingHeadlineIsFresh: Bool = {
            guard hasActionableItems,
                  let briefing = state.dailyBriefing,
                  !briefing.headline.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return false
            }
            if textMentionsAnyTitle(briefing.headline, titles: staleTitles) {
                return false
            }
            let lower = briefing.headline.lowercased()
            if pending.isEmpty && (lower.contains("ready to approve") || lower.contains("waiting for review")) {
                return false
            }
            if openTasks.isEmpty && (lower.contains("focus task") || lower.contains("open task") || lower.contains("overdue task")) {
                return false
            }
            return true
        }()

        let headline: String
        if briefingHeadlineIsFresh, let briefingHeadline = state.dailyBriefing?.headline {
            headline = briefingHeadline
        } else if overdueTasksCount > 0 {
            headline = "\(overdueTasksCount) overdue task\(overdueTasksCount == 1 ? "" : "s") need attention"
        } else if !pending.isEmpty {
            headline = "\(pending.count) item\(pending.count == 1 ? "" : "s") waiting for review"
        } else if let nextEvent {
            headline = "Next up: \(nextEvent.title)"
        } else if !openTasks.isEmpty {
            headline = "\(openTasks.count) open task\(openTasks.count == 1 ? "" : "s") today"
        } else {
            headline = "All clear — tap to capture a thought"
        }

        return WidgetSnapshot(
            generatedAt: DateFormatting.isoString(referenceDate),
            autonomyMode: state.preferences.autonomyMode,
            allowUncertain: state.preferences.allowUncertain,
            pendingApprovalsCount: pending.count,
            openTasksCount: openTasks.count,
            completedTodayCount: completedToday,
            overdueTasksCount: overdueTasksCount,
            nextEvent: nextEvent,
            topTasks: Array(openTasks.prefix(6)),
            pendingApprovals: Array(pending.prefix(5)),
            dailyHeadline: headline,
            recentSessionTitle: state.sessions.first?.title
        )
    }

    private func decodeSnapshot(quarantineOnCorruption: Bool = true) -> PersistedState {
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch CocoaError.fileReadNoSuchFile {
            return PersistedState()
        } catch {
            var unavailable = PersistedState()
            unavailable.isReadOnlySnapshot = true
            return unavailable
        }

        do {
            return try decoder.decode(PersistedState.self, from: data)
        } catch {
            if quarantineOnCorruption {
                quarantineCorruptSnapshotLocked(data: data)
            }
            var corrupt = PersistedState()
            corrupt.isReadOnlySnapshot = true
            corrupt.isCorruptSnapshot = true
            return corrupt
        }
    }

    private func quarantineCorruptSnapshotLocked(data: Data) {
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        let stem = fileURL.deletingPathExtension().lastPathComponent
        let prefix = "\(stem).corrupt-"
        var existingQuarantines: [(url: URL, modified: Date)] = []
        if let existing = try? fm.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
        ) {
            for url in existing where url.lastPathComponent.hasPrefix(prefix) && url.pathExtension == "json" {
                let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
                let fileSize = values?.fileSize
                if fileSize == nil || fileSize == data.count,
                   let existingData = try? Data(contentsOf: url), existingData == data {
                    return
                }
                existingQuarantines.append((url, values?.contentModificationDate ?? .distantPast))
            }
        }
        let timestamp = Int(Date().timeIntervalSince1970)
        var quarantineURL = fileURL.deletingPathExtension().appendingPathExtension("corrupt-\(timestamp).json")
        if fm.fileExists(atPath: quarantineURL.path) {
            let suffix = UUID().uuidString.prefix(8)
            quarantineURL = fileURL.deletingPathExtension().appendingPathExtension("corrupt-\(timestamp)-\(suffix).json")
        }
        try? fm.copyItem(at: fileURL, to: quarantineURL)

        // Bound retained quarantine backups to the 5 most recent files so repeated corruptions never grow unboundedly.
        let maxRetainedQuarantines = 5
        if existingQuarantines.count >= maxRetainedQuarantines {
            let sorted = existingQuarantines.sorted { $0.modified < $1.modified }
            let excess = (existingQuarantines.count + 1) - maxRetainedQuarantines
            for entry in sorted.prefix(max(0, excess)) {
                try? fm.removeItem(at: entry.url)
            }
        }
    }

    private func readOnlySnapshot() -> PersistedState {
        var state = decodeSnapshot(quarantineOnCorruption: false)
        state.isReadOnlySnapshot = true
        state.cloudSettings.clearLocalTokens()
        return state
    }

    private func readLocked() -> PersistedState {
        var state = decodeSnapshot()
        guard !state.isReadOnlySnapshot else { return state }

        // Migrate any legacy plaintext tokens found on disk into secure Keychain storage
        // and immediately rewrite the scrubbed JSON so secrets never remain in cleartext.
        let hadPlaintextSecrets =
            !(state.cloudSettings.firebaseIdToken ?? "").isEmpty ||
            !(state.cloudSettings.firebaseRefreshToken ?? "").isEmpty ||
            !(state.cloudSettings.googleAccessToken ?? "").isEmpty ||
            !(state.cloudSettings.googleRefreshToken ?? "").isEmpty

        if state.cloudSettings.explicitlySignedOut {
            state.cloudSettings.clearLocalTokens()
            if hadPlaintextSecrets { writeScrubbedJSONLocked(state) }
            return state
        }

        if hadPlaintextSecrets {
            if let idToken = state.cloudSettings.firebaseIdToken, !idToken.isEmpty {
                tokenStore.write(idToken, account: state.slot(TokenAccount.firebaseIdToken))
            }
            if let refreshToken = state.cloudSettings.firebaseRefreshToken, !refreshToken.isEmpty {
                tokenStore.write(refreshToken, account: state.slot(TokenAccount.firebaseRefreshToken))
            }
            if let googleToken = state.cloudSettings.googleAccessToken, !googleToken.isEmpty {
                tokenStore.write(googleToken, account: state.slot(TokenAccount.googleAccessToken))
            }
            if let googleRefresh = state.cloudSettings.googleRefreshToken, !googleRefresh.isEmpty {
                tokenStore.write(googleRefresh, account: state.slot(TokenAccount.googleRefreshToken))
            }
            writeScrubbedJSONLocked(state)
        }

        // Hydrate sensitive tokens from Keychain (falling back to migrated values if backend is unavailable).
        if let storedId = tokenStore.read(account: state.slot(TokenAccount.firebaseIdToken)) {
            state.cloudSettings.firebaseIdToken = storedId
        }
        if let storedRefresh = tokenStore.read(account: state.slot(TokenAccount.firebaseRefreshToken)) {
            state.cloudSettings.firebaseRefreshToken = storedRefresh
        }
        if let storedGoogle = tokenStore.read(account: state.slot(TokenAccount.googleAccessToken)) {
            state.cloudSettings.googleAccessToken = storedGoogle
        }
        if let storedGoogleRefresh = tokenStore.read(account: state.slot(TokenAccount.googleRefreshToken)) {
            state.cloudSettings.googleRefreshToken = storedGoogleRefresh
        }
        return state
    }

    private func writeLocked(_ state: PersistedState) -> Bool {
        guard writeScrubbedJSONLocked(state) else { return false }
        guard !state.cloudSettings.explicitlySignedOut else { return true }
        tokenStore.write(state.cloudSettings.firebaseIdToken, account: state.slot(TokenAccount.firebaseIdToken))
        tokenStore.write(state.cloudSettings.firebaseRefreshToken, account: state.slot(TokenAccount.firebaseRefreshToken))
        tokenStore.write(state.cloudSettings.googleAccessToken, account: state.slot(TokenAccount.googleAccessToken))
        tokenStore.write(state.cloudSettings.googleRefreshToken, account: state.slot(TokenAccount.googleRefreshToken))
        return true
    }

    @discardableResult
    private func writeScrubbedJSONLocked(_ state: PersistedState) -> Bool {
        var scrubbed = state
        scrubbed.cloudSettings.clearLocalTokens()
        do {
            let data = try encoder.encode(scrubbed)
            #if os(iOS)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: fileURL, options: [.atomic])
            #endif
            return true
        } catch {
            return false
        }
    }
}

public extension AccountSession {
    /// Stable account identity key derived from `CloudSettings` so interactive widget
    /// intents and background token refreshes can fence mutations against account switches
    /// or sign-outs.
    static func key(for settings: CloudSettings) -> String {
        let userId = settings.userId.trimmingCharacters(in: .whitespacesAndNewlines)
        let server = settings.serverURL.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        let mode = settings.explicitlySignedOut ? "signed_out" : "active"
        return "\(mode)|\(userId)|\(server)"
    }
}
