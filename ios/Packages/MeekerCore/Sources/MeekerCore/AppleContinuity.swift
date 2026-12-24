#if canImport(CoreFoundation)
import CoreFoundation
#endif
import Foundation

/// Apple Continuity Handoff (`NSUserActivity`) definitions and privacy-safe codecs
/// allowing seamless cross-device handoff between iPhone, iPad, and Mac.
public enum AppleHandoffActivity: String, CaseIterable, Sendable, Equatable {
    case capture = "com.meeker.activity.capture"
    case today = "com.meeker.activity.today"
    case project = "com.meeker.activity.project"
    case memory = "com.meeker.activity.memory"

    public static let deepLinkKey = "meekerDeepLink"
    public static let targetIDKey = "meekerTargetId"

    public var defaultTitle: String {
        switch self {
        case .capture: "Capture in Meeker"
        case .today: "Today in Meeker"
        case .project: "Project in Meeker"
        case .memory: "Memory in Meeker"
        }
    }

    private static func deepLinkURL(host: String, targetId: String?) -> String {
        guard let targetId else { return "meeker://\(host)" }
        var comps = URLComponents()
        comps.scheme = "meeker"
        comps.host = host
        comps.queryItems = [URLQueryItem(name: "id", value: targetId)]
        return comps.url?.absoluteString ?? "meeker://\(host)"
    }

    public func userInfo(targetId: String? = nil) -> [String: String] {
        let trimmed = targetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validId = (trimmed?.isEmpty == false) ? trimmed : nil
        let urlString: String
        switch self {
        case .capture:
            urlString = "meeker://capture"
        case .today:
            urlString = Self.deepLinkURL(host: "today", targetId: validId)
        case .project:
            urlString = Self.deepLinkURL(host: "projects", targetId: validId)
        case .memory:
            urlString = validId.flatMap(AppleCommandRoute.memorySessionURL)?.absoluteString ?? "meeker://memory"
        }
        var info = [Self.deepLinkKey: urlString]
        if let validId {
            info[Self.targetIDKey] = validId
        }
        return info
    }

    public static func resolveURL(activityType: String, userInfo: [AnyHashable: Any]?) -> URL? {
        guard let kind = AppleHandoffActivity(rawValue: activityType) else { return nil }
        if let raw = userInfo?[deepLinkKey] as? String,
           let url = URL(string: raw),
           url.scheme?.lowercased() == "meeker" {
            return url
        }
        let targetId = userInfo?[targetIDKey] as? String
        if let fallback = kind.userInfo(targetId: targetId)[deepLinkKey] {
            return URL(string: fallback)
        }
        return nil
    }
}

/// Pure scheduling policy for the iOS `BGAppRefreshTask` (`com.meeker.morning-briefing`)
/// so background wakeups are submitted only when Morning Briefing is enabled and permitted.
public enum MorningBriefingRefreshPolicy: Sendable {
    public static let taskIdentifier = "com.meeker.morning-briefing"
    public static let refreshInterval: TimeInterval = 6 * 3600

    public static func shouldScheduleBackgroundRefresh(
        morningBriefingEnabled: Bool,
        isReadOnlySnapshot: Bool = false,
        notificationsAuthorized: Bool = true
    ) -> Bool {
        morningBriefingEnabled && !isReadOnlySnapshot && notificationsAuthorized
    }
}

/// Platform-independent CoreSpotlight record representation used across iOS, iPadOS, and macOS
/// so Spotlight indexing and tap-to-open deep linking are deterministically unit-testable.
public struct SpotlightIndexRecord: Equatable, Sendable, Identifiable {
    public enum Domain: String, Sendable, Equatable {
        case session = "com.meeker.spotlight.session"
        case project = "com.meeker.spotlight.project"
        case action = "com.meeker.spotlight.action"
    }

    public let id: String
    public let domain: Domain
    public let title: String
    public let snippet: String
    public let keywords: [String]
    public let contentModificationDate: Date?

    public var deepLinkURL: URL? {
        Self.resolveURL(fromUniqueIdentifier: id)
    }

    public static func uniqueIdentifier(for domain: Domain, rawId: String) -> String {
        switch domain {
        case .session: "session:\(rawId)"
        case .project: "project:\(rawId)"
        case .action: "action:\(rawId)"
        }
    }

    public static func rawSessionId(fromUniqueIdentifier identifier: String) -> String? {
        let prefix = uniqueIdentifier(for: .session, rawId: "")
        guard identifier.hasPrefix(prefix) else { return nil }
        let raw = String(identifier.dropFirst(prefix.count))
        return raw.isEmpty ? nil : raw
    }

    public static func resolveURL(fromUniqueIdentifier identifier: String) -> URL? {
        let trimmed = identifier.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("session:") {
            let raw = String(trimmed.dropFirst("session:".count))
            return AppleCommandRoute.memorySessionURL(id: raw)
        }
        if trimmed.hasPrefix("project:") {
            let raw = String(trimmed.dropFirst("project:".count))
            guard !raw.isEmpty else { return nil }
            var comps = URLComponents()
            comps.scheme = "meeker"
            comps.host = "projects"
            comps.queryItems = [URLQueryItem(name: "id", value: raw)]
            return comps.url
        }
        if trimmed.hasPrefix("action:") {
            let raw = String(trimmed.dropFirst("action:".count))
            guard !raw.isEmpty else { return nil }
            var comps = URLComponents()
            comps.scheme = "meeker"
            comps.host = "today"
            comps.queryItems = [URLQueryItem(name: "id", value: raw)]
            return comps.url
        }
        return nil
    }
}

public struct SpotlightSessionFingerprint: Equatable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let memoryTranscript: String
    public let shareableSummary: String
    public let ideasSummary: String
    public let updatedAt: String

    public init(session: MeekerSession) {
        self.id = session.id
        self.title = session.title
        self.memoryTranscript = session.memoryTranscript
        self.shareableSummary = session.shareableSummary
        self.ideasSummary = session.ideasSummary
        self.updatedAt = session.updatedAt
    }
}

public struct SpotlightSessionCacheEntry: Equatable, Sendable {
    public let fingerprint: SpotlightSessionFingerprint
    public let record: SpotlightIndexRecord?

    public init(fingerprint: SpotlightSessionFingerprint, record: SpotlightIndexRecord?) {
        self.fingerprint = fingerprint
        self.record = record
    }
}

public struct SpotlightIncrementalBuildResult: Equatable, Sendable {
    public let records: [SpotlightIndexRecord]
    public let updatedSessionCache: [String: SpotlightSessionCacheEntry]

    public init(
        records: [SpotlightIndexRecord],
        updatedSessionCache: [String: SpotlightSessionCacheEntry]
    ) {
        self.records = records
        self.updatedSessionCache = updatedSessionCache
    }
}

public enum SpotlightIndexBuilder {
    public static let maxSessions = 150
    public static let maxActions = 150

    /// Returns `true` only when fields visible in CoreSpotlight or WidgetKit changed between two
    /// versions of an `ActionItem`, allowing studio polling progress ticks to skip redundant storms.
    public static func actionNeedsSurfaceRefresh(from previous: ActionItem, to updated: ActionItem) -> Bool {
        previous.id != updated.id
            || previous.title != updated.title
            || previous.kind != updated.kind
            || previous.status != updated.status
            || previous.isAnyBackgroundJobActive != updated.isAnyBackgroundJobActive
            || previous.condensedAnswer != updated.condensedAnswer
            || previous.notes != updated.notes
            || previous.tags != updated.tags
            || previous.dueDate != updated.dueDate
            || previous.start != updated.start
            || previous.end != updated.end
            || previous.allDay != updated.allDay
            || previous.recurrence != updated.recurrence
            || previous.appleEventId != updated.appleEventId
            || previous.suggestedReminderListName != updated.suggestedReminderListName
            || previous.pinned != updated.pinned
            || previous.priority != updated.priority
    }

    public static func buildRecords(
        sessions: [MeekerSession],
        actionItems: [ActionItem],
        enabled: Bool = true,
        isReadOnlySnapshot: Bool = false
    ) -> [SpotlightIndexRecord] {
        buildRecordsIncremental(
            sessions: sessions,
            actionItems: actionItems,
            enabled: enabled,
            isReadOnlySnapshot: isReadOnlySnapshot,
            sessionCache: [:]
        ).records
    }

    /// Reuses cached per-session `SpotlightIndexRecord` values whenever a session's fingerprint is
    /// unchanged, avoiding repeated `MemoryTopicExtractor` and `NLTagger` passes across unchanged history.
    public static func buildRecordsIncremental(
        sessions: [MeekerSession],
        actionItems: [ActionItem],
        enabled: Bool = true,
        isReadOnlySnapshot: Bool = false,
        sessionCache: [String: SpotlightSessionCacheEntry],
        entityExtractor: (String, Int) -> [String] = AppleNaturalLanguageEngine.extractNamedEntities
    ) -> SpotlightIncrementalBuildResult {
        guard enabled, !isReadOnlySnapshot else {
            return SpotlightIncrementalBuildResult(records: [], updatedSessionCache: [:])
        }
        var records: [SpotlightIndexRecord] = []
        var nextSessionCache: [String: SpotlightSessionCacheEntry] = [:]
        nextSessionCache.reserveCapacity(min(sessions.count, maxSessions))

        for session in sessions.prefix(maxSessions) {
            let fingerprint = SpotlightSessionFingerprint(session: session)
            if let cached = sessionCache[session.id], cached.fingerprint == fingerprint {
                nextSessionCache[session.id] = cached
                if let record = cached.record {
                    records.append(record)
                }
                continue
            }

            let title = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let body = session.memoryTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            let summary = session.shareableSummary.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty || !body.isEmpty else {
                nextSessionCache[session.id] = SpotlightSessionCacheEntry(fingerprint: fingerprint, record: nil)
                continue
            }
            let snippetSource = !summary.isEmpty ? summary : body
            let snippet = String(snippetSource.prefix(220))
            let topicLabels = MemoryTopicExtractor.extractTopTopics(from: [session], limit: 4).map(\.label)
            let nlEntities = entityExtractor("\(title) \(snippetSource)", 4)
            let keywords = Array(Set(["Meeker", "Memory"] + topicLabels + nlEntities)).sorted()
            let record = SpotlightIndexRecord(
                id: SpotlightIndexRecord.uniqueIdentifier(for: .session, rawId: session.id),
                domain: .session,
                title: title.isEmpty ? "Meeker Conversation" : title,
                snippet: snippet,
                keywords: keywords,
                contentModificationDate: DateFormatting.parseISO(session.updatedAt)
            )
            nextSessionCache[session.id] = SpotlightSessionCacheEntry(fingerprint: fingerprint, record: record)
            records.append(record)
        }

        let visibleActions = actionItems.filter { $0.status != .dismissed && $0.status != .undone }
        for item in visibleActions.prefix(maxActions) {
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else { continue }
            let domain: SpotlightIndexRecord.Domain = (item.kind == .searchQuery) ? .project : .action
            let detail = (item.condensedAnswer ?? item.notes).trimmingCharacters(in: .whitespacesAndNewlines)
            let snippet = detail.isEmpty
                ? (domain == .project ? "Meeker Research Project" : "Meeker \(item.kind.rawValue)")
                : String(detail.prefix(220))
            let keywords = Array(Set(["Meeker", domain == .project ? "Project" : "Task"] + (item.tags ?? []))).sorted()
            records.append(SpotlightIndexRecord(
                id: SpotlightIndexRecord.uniqueIdentifier(for: domain, rawId: item.id),
                domain: domain,
                title: title,
                snippet: snippet,
                keywords: keywords,
                contentModificationDate: DateFormatting.parseISO(item.updatedAt)
            ))
        }

        return SpotlightIncrementalBuildResult(
            records: records,
            updatedSessionCache: nextSessionCache
        )
    }
}

/// Computes minimal incremental CoreSpotlight upserts and deletions between snapshots,
/// preventing full-domain wipe/rebuild churn on iOS, iPadOS, and macOS.
public struct SpotlightIndexDiff: Equatable, Sendable {
    public let upserted: [SpotlightIndexRecord]
    public let removedIDs: [String]

    public var isEmpty: Bool { upserted.isEmpty && removedIDs.isEmpty }

    public static func compute(
        previous: [SpotlightIndexRecord],
        current: [SpotlightIndexRecord]
    ) -> SpotlightIndexDiff {
        var prevByID: [String: SpotlightIndexRecord] = [:]
        prevByID.reserveCapacity(previous.count)
        for rec in previous {
            prevByID[rec.id] = rec
        }

        var currentIDs = Set<String>()
        currentIDs.reserveCapacity(current.count)
        var upserted: [SpotlightIndexRecord] = []
        for rec in current {
            guard currentIDs.insert(rec.id).inserted else { continue }
            if prevByID[rec.id] != rec {
                upserted.append(rec)
            }
        }

        let removed = previous
            .map(\.id)
            .filter { !currentIDs.contains($0) }
        var seenRemoved = Set<String>()
        let uniqueRemoved = removed.filter { seenRemoved.insert($0).inserted }

        return SpotlightIndexDiff(upserted: upserted, removedIDs: uniqueRemoved)
    }
}

/// Home Screen Quick Actions (`UIApplicationShortcutItem`) offered on iPhone and iPad SpringBoard.
public enum AppleHomeQuickAction: String, CaseIterable, Sendable, Equatable {
    case speakThought = "com.meeker.quickaction.speak"
    case talkLive = "com.meeker.quickaction.live"
    case todayAgenda = "com.meeker.quickaction.today"
    case searchMemory = "com.meeker.quickaction.memory"

    public var title: String {
        switch self {
        case .speakThought: "Speak a Thought"
        case .talkLive: "Talk Live"
        case .todayAgenda: "Today’s Agenda"
        case .searchMemory: "Search Memory"
        }
    }

    public var subtitle: String {
        switch self {
        case .speakThought: "Start voice dictation"
        case .talkLive: "Voice & camera companion"
        case .todayAgenda: "Schedule & open tasks"
        case .searchMemory: "Find past notes"
        }
    }

    public var systemImage: String {
        switch self {
        case .speakThought: "mic.fill"
        case .talkLive: "waveform"
        case .todayAgenda: "calendar"
        case .searchMemory: "magnifyingglass"
        }
    }

    public var url: URL {
        switch self {
        case .speakThought: URL(string: "meeker://capture?autostart=true")!
        case .talkLive: AppleCommandRoute.openLiveCompanion.url
        case .todayAgenda: AppleCommandRoute.openToday.url
        case .searchMemory: AppleCommandRoute.searchMemory.url
        }
    }

    public static func resolveURL(shortcutType: String) -> URL? {
        AppleHomeQuickAction(rawValue: shortcutType)?.url
    }
}

/// Active Apple Focus Mode filter configuration written by `SetFocusFilterIntent`
/// and shared across the main app, widgets, and local notification routing via App Group defaults.
public struct AppleFocusFilterConfig: Codable, Equatable, Sendable {
    public static let storageKey = "meeker.apple.focusFilterConfig"

    public let tagFilter: String?
    public let highPriorityOnly: Bool
    public let quietNotifications: Bool
    public let updatedAtISO: String

    public init(
        tagFilter: String? = nil,
        highPriorityOnly: Bool = false,
        quietNotifications: Bool = false,
        updatedAtISO: String = DateFormatting.isoString()
    ) {
        let cleaned = tagFilter?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .lowercased()
        self.tagFilter = (cleaned?.isEmpty == false) ? cleaned : nil
        self.highPriorityOnly = highPriorityOnly
        self.quietNotifications = quietNotifications
        self.updatedAtISO = updatedAtISO
    }

    public var isActive: Bool {
        tagFilter != nil || highPriorityOnly || quietNotifications
    }

    public func matches(_ item: ActionItem) -> Bool {
        if highPriorityOnly, item.effectivePriority < .high {
            return false
        }
        if let requiredTag = tagFilter {
            let itemTags = (item.tags ?? []).map {
                $0.trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
                    .lowercased()
            }
            if !itemTags.contains(requiredTag) {
                return false
            }
        }
        return true
    }

    public static func load(defaults: UserDefaults? = nil) -> AppleFocusFilterConfig? {
        let store = defaults ?? UserDefaults(suiteName: SharedStore.resolvedAppGroupIdentifier()) ?? .standard
        guard let data = store.data(forKey: storageKey) else { return nil }
        return try? JSONDecoder().decode(AppleFocusFilterConfig.self, from: data)
    }

    public static func save(_ config: AppleFocusFilterConfig?, defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: SharedStore.resolvedAppGroupIdentifier()) ?? .standard
        guard let config, config.isActive else {
            store.removeObject(forKey: storageKey)
            return
        }
        if let data = try? JSONEncoder().encode(config) {
            store.set(data, forKey: storageKey)
        }
    }
}

/// Pure entity lookup logic powering App Intents `EntityStringQuery` for Meeker Tasks and Projects.
public enum AppleEntityLookup {
    public static func openTasks(
        from items: [ActionItem],
        matching query: String? = nil,
        focusFilter: AppleFocusFilterConfig? = nil,
        limit: Int = 25
    ) -> [ActionItem] {
        let q = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items.filter { item in
            guard item.kind == .task,
                  item.status != .completed,
                  item.status != .dismissed,
                  item.status != .undone else { return false }
            if let focusFilter, focusFilter.isActive, !focusFilter.matches(item) {
                return false
            }
            guard let q, !q.isEmpty else { return true }
            if item.title.lowercased().contains(q) { return true }
            if (item.tags ?? []).contains(where: { $0.lowercased().contains(q) }) { return true }
            return item.notes.lowercased().contains(q)
        }
        .sorted { a, b in
            if (a.pinned == true) != (b.pinned == true) { return a.pinned == true }
            if a.effectivePriority != b.effectivePriority { return a.effectivePriority > b.effectivePriority }
            return a.updatedAt > b.updatedAt
        }
        .prefix(limit)
        .map { $0 }
    }

    public static func activeProjects(
        from items: [ActionItem],
        matching query: String? = nil,
        limit: Int = 25
    ) -> [ActionItem] {
        let q = query?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return items.filter { item in
            guard item.kind == .searchQuery,
                  item.status != .dismissed,
                  item.status != .undone else { return false }
            guard let q, !q.isEmpty else { return true }
            if item.title.lowercased().contains(q) { return true }
            return (item.condensedAnswer ?? "").lowercased().contains(q)
        }
        .sorted { $0.updatedAt > $1.updatedAt }
        .prefix(limit)
        .map { $0 }
    }
}

public extension Notification.Name {
    static let meekerExternalStoreDidChange = Notification.Name("com.meeker.shared.externalStoreDidChange")
}

/// Lightweight signal-only Apple Darwin Notification Center bridge (`CFNotificationCenterGetDarwinNotifyCenter`)
/// enabling instant cross-process wakeups from Widgets, Control Center, Dynamic Island, and Siri into Meeker.
public final class AppleDarwinNotifier: @unchecked Sendable {
    public static let stateDidChangeName = "com.meeker.shared.stateDidChange"
    private let name: String
    private var isRegistered = false

    public init(name: String = AppleDarwinNotifier.stateDidChangeName) {
        self.name = name
    }

    public static func postStateDidChange(name: String = stateDidChangeName) {
        #if canImport(CoreFoundation) && !os(Linux)
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(center, CFNotificationName(name as CFString), nil, nil, true)
        #endif
    }

    public func startObserving() {
        #if canImport(CoreFoundation) && !os(Linux)
        guard !isRegistered else { return }
        isRegistered = true
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            center,
            observer,
            { _, _, _, _, _ in
                NotificationCenter.default.post(name: .meekerExternalStoreDidChange, object: nil)
            },
            name as CFString,
            nil,
            .deliverImmediately
        )
        #endif
    }

    public func stopObserving() {
        #if canImport(CoreFoundation) && !os(Linux)
        guard isRegistered else { return }
        isRegistered = false
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterRemoveObserver(center, observer, CFNotificationName(name as CFString), nil)
        #endif
    }

    deinit {
        stopObserving()
    }
}
