import Foundation
import Testing
@testable import MeekerCore

struct AppleCommandRouteTests {
    @Test func everyRouteRoundTripsThroughCanonicalMeekerURL() {
        for route in AppleCommandRoute.allCases {
            #expect(route.url.scheme == "meeker")
            #expect(!route.menuTitle.isEmpty)
            #expect(AppleCommandRoute.parse(route.url) == route)
        }
    }

    @Test func itemSpecificOrForeignURLsDoNotHijackCommandRoutes() {
        #expect(AppleCommandRoute.parse(URL(string: "https://example.com/capture")!) == nil)
        #expect(AppleCommandRoute.parse(URL(string: "meeker://today?id=act_123")!) == nil)
        #expect(AppleCommandRoute.parse(URL(string: "meeker://projects?id=proj_1")!) == nil)
        #expect(AppleCommandRoute.parse(URL(string: "meeker://capture?bucket=review")!) == nil)
        #expect(AppleCommandRoute.parse(URL(string: "meeker://capture?autostart=true")!) == .openCapture)
    }

    @Test func toggleFocusTimerPreservesPresentedContextWhileNavigationRoutesClearIt() {
        let preservingRoutes: Set<AppleCommandRoute> = [.toggleFocusTimer, .openQuickSwitcher]
        for route in preservingRoutes {
            #expect(route.clearsPresentedContext == false)
            #expect(AppleCommandRoute.clearsPresentedContext(for: route.url) == false)
        }

        // Negative controls: all navigation/capture/settings routes and item deep links still clear presented context.
        for route in AppleCommandRoute.allCases where !preservingRoutes.contains(route) {
            #expect(route.clearsPresentedContext == true)
            #expect(AppleCommandRoute.clearsPresentedContext(for: route.url) == true)
        }
        #expect(AppleCommandRoute.clearsPresentedContext(for: URL(string: "meeker://projects?id=proj_1")!) == true)
        #expect(AppleCommandRoute.clearsPresentedContext(for: URL(string: "meeker://focus")!) == true)
    }

    @Test func memorySessionURLRoundTripsAndRejectsEmptyIdentifiers() throws {
        let url = try #require(AppleCommandRoute.memorySessionURL(id: "sess_live_42"))
        #expect(url.absoluteString == "meeker://memory?id=sess_live_42")
        #expect(AppleCommandRoute.memorySessionID(from: url) == "sess_live_42")
        #expect(AppleCommandRoute.memorySessionURL(id: "   ") == nil)
        #expect(AppleCommandRoute.memorySessionID(from: URL(string: "meeker://today?id=sess_1")!) == nil)
    }

    @Test func windowChromeStatePrioritizesLiveRecordingAndFocusPrivacySafely() {
        let recording = WindowChromeState(
            tabTitle: "Capture",
            isRecording: true,
            focusRunning: true,
            focusPaused: false,
            openTaskCount: 5,
            pendingSuggestionCount: 2
        )
        #expect(recording.title == "Meeker — Capture")
        #expect(recording.subtitle == "Listening…")

        let focusing = WindowChromeState(
            tabTitle: "Today",
            isRecording: false,
            focusRunning: true,
            focusPaused: false,
            openTaskCount: 3,
            pendingSuggestionCount: 1
        )
        #expect(focusing.title == "Meeker — Today")
        #expect(focusing.subtitle == "Focus active")

        let tasks = WindowChromeState(
            tabTitle: "Projects",
            isRecording: false,
            focusRunning: false,
            focusPaused: false,
            openTaskCount: 1,
            pendingSuggestionCount: 0
        )
        #expect(tasks.title == "Meeker — Projects")
        #expect(tasks.subtitle == "1 open task")

        let clear = WindowChromeState(
            tabTitle: "   ",
            isRecording: false,
            focusRunning: false,
            focusPaused: false,
            openTaskCount: 0,
            pendingSuggestionCount: 0
        )
        #expect(clear.title == "Meeker — Capture")
        #expect(clear.subtitle == "All clear")
    }

    @Test func appleDropPayloadSanitizesMergesAndBoundsOversizedDrops() {
        #expect(AppleDropPayload.sanitize(["   ", "\n"]) == nil)
        #expect(AppleDropPayload.sanitize(["  Call Maya\u{0000} ", "Tomorrow 10am"]) == "Call Maya\n\nTomorrow 10am")
        #expect(AppleDropPayload.merge(existingDraft: "Intro", droppedStrings: ["Second line"]) == "Intro\n\nSecond line")
        let huge = String(repeating: "a", count: AppleDropPayload.maxDroppedCharacters + 500)
        #expect(AppleDropPayload.sanitize([huge])?.count == AppleDropPayload.maxDroppedCharacters)
    }

    @Test func applePrintJobDescriptorSanitizesControlCharsAndPaths() {
        #expect(ApplePrintJobDescriptor(rawTitle: "   \n\t ").jobName == "Meeker Note")
        #expect(ApplePrintJobDescriptor(rawTitle: "Q4/Plan: \u{0007}Roadmap\nDraft").jobName == "Q4 Plan Roadmap Draft")
        let long = String(repeating: "X", count: 120)
        #expect(ApplePrintJobDescriptor(rawTitle: long).jobName.count == 80)
    }

    @Test func appleHandoffActivityEncodesAndResolvesAcrossDevicesSafely() throws {
        for activity in AppleHandoffActivity.allCases {
            let info = activity.userInfo(targetId: "item_42")
            let url = try #require(AppleHandoffActivity.resolveURL(activityType: activity.rawValue, userInfo: info))
            #expect(url.scheme == "meeker")
        }
        let projectURL = try #require(AppleHandoffActivity.resolveURL(
            activityType: AppleHandoffActivity.project.rawValue,
            userInfo: [AppleHandoffActivity.targetIDKey: "proj_99"]
        ))
        #expect(projectURL.absoluteString == "meeker://projects?id=proj_99")
        // Foreign schemes in userInfo must be rejected in favor of canonical fallback.
        let safeFallback = try #require(AppleHandoffActivity.resolveURL(
            activityType: AppleHandoffActivity.memory.rawValue,
            userInfo: [AppleHandoffActivity.deepLinkKey: "javascript:alert(1)"]
        ))
        #expect(safeFallback.absoluteString == "meeker://memory")
        #expect(AppleHandoffActivity.resolveURL(activityType: "com.other.unknown", userInfo: nil) == nil)

        // Reserved characters (&, =, #, spaces, %) must percent-encode into a single `id` parameter
        // without injecting extra query parameters or returning nil.
        let trickyId = "item&autostart=true#frag 100% +alpha"
        for (activity, expectedHost) in [
            (AppleHandoffActivity.today, "today"),
            (AppleHandoffActivity.project, "projects"),
            (AppleHandoffActivity.memory, "memory"),
        ] {
            let info = activity.userInfo(targetId: trickyId)
            let resolved = try #require(AppleHandoffActivity.resolveURL(activityType: activity.rawValue, userInfo: info))
            let comps = try #require(URLComponents(url: resolved, resolvingAgainstBaseURL: false))
            #expect(comps.scheme == "meeker")
            #expect(comps.host == expectedHost)
            #expect(comps.fragment == nil)
            #expect(comps.queryItems == [URLQueryItem(name: "id", value: trickyId)])
        }

        // Negative control: whitespace-only targetId produces bare host URL with no query item.
        let bareToday = try #require(AppleHandoffActivity.resolveURL(
            activityType: AppleHandoffActivity.today.rawValue,
            userInfo: AppleHandoffActivity.today.userInfo(targetId: "   \n\t ")
        ))
        #expect(bareToday.absoluteString == "meeker://today")
    }

    @Test func morningBriefingRefreshPolicyGatesBackgroundScheduling() {
        #expect(MorningBriefingRefreshPolicy.taskIdentifier == "com.meeker.morning-briefing")
        #expect(MorningBriefingRefreshPolicy.refreshInterval == 6 * 3600)
        #expect(MorningBriefingRefreshPolicy.shouldScheduleBackgroundRefresh(
            morningBriefingEnabled: true,
            isReadOnlySnapshot: false,
            notificationsAuthorized: true
        ))
        // Negative controls: disabled, read-only snapshot, or unauthorized notifications block scheduling.
        #expect(!MorningBriefingRefreshPolicy.shouldScheduleBackgroundRefresh(
            morningBriefingEnabled: false,
            isReadOnlySnapshot: false,
            notificationsAuthorized: true
        ))
        #expect(!MorningBriefingRefreshPolicy.shouldScheduleBackgroundRefresh(
            morningBriefingEnabled: true,
            isReadOnlySnapshot: true,
            notificationsAuthorized: true
        ))
        #expect(!MorningBriefingRefreshPolicy.shouldScheduleBackgroundRefresh(
            morningBriefingEnabled: true,
            isReadOnlySnapshot: false,
            notificationsAuthorized: false
        ))
    }

    @Test func spotlightIndexBuilderExcludesDismissedAndResolvesDeepLinks() throws {
        let session = MeekerSession(id: "s1", title: "Garden Plan", rawText: "Buy compost tomorrow")
        let project = ActionItem(id: "p1", kind: .searchQuery, title: "Battery Storage", status: .completed, condensedAnswer: "LFP trends")
        let openTask = ActionItem(id: "t1", kind: .task, title: "Call Maya", status: .created, tags: ["family"])
        let dismissed = ActionItem(id: "t2", kind: .task, title: "Hidden", status: .dismissed)

        let records = SpotlightIndexBuilder.buildRecords(sessions: [session], actionItems: [project, openTask, dismissed])
        #expect(records.count == 3)
        #expect(records.contains { $0.id == "session:s1" && $0.deepLinkURL?.absoluteString == "meeker://memory?id=s1" })
        #expect(records.contains { $0.id == "project:p1" && $0.deepLinkURL?.absoluteString == "meeker://projects?id=p1" })
        #expect(records.contains { $0.id == "action:t1" && $0.deepLinkURL?.absoluteString == "meeker://today?id=t1" })
        #expect(!records.contains { $0.id.contains("t2") })

        #expect(SpotlightIndexBuilder.buildRecords(sessions: [session], actionItems: [openTask], enabled: false).isEmpty)
        #expect(SpotlightIndexBuilder.buildRecords(sessions: [session], actionItems: [openTask], enabled: true, isReadOnlySnapshot: true).isEmpty)
        #expect(SpotlightIndexRecord.resolveURL(fromUniqueIdentifier: "unknown:123") == nil)
    }

    @Test func appleHomeQuickActionsExposeDistinctTitlesSymbolsAndMeekerURLs() {
        let types = Set(AppleHomeQuickAction.allCases.map(\.rawValue))
        #expect(types.count == AppleHomeQuickAction.allCases.count)
        for action in AppleHomeQuickAction.allCases {
            #expect(!action.title.isEmpty)
            #expect(!action.systemImage.isEmpty)
            #expect(AppleHomeQuickAction.resolveURL(shortcutType: action.rawValue) == action.url)
            #expect(action.url.scheme == "meeker")
        }
        #expect(AppleHomeQuickAction.resolveURL(shortcutType: "com.meeker.unknown") == nil)
    }

    @Test func appleFocusFilterMatchesTagsAndPrioritiesAndPersistsCleanly() throws {
        let suiteName = "com.meeker.tests.focusfilter.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let config = AppleFocusFilterConfig(tagFilter: " #Work ", highPriorityOnly: true, quietNotifications: true)
        #expect(config.tagFilter == "work")
        #expect(config.isActive)

        let workHigh = ActionItem(kind: .task, title: "Ship release", status: .created, priority: .high, tags: ["work"])
        let workNormal = ActionItem(kind: .task, title: "Read memo", status: .created, priority: .normal, tags: ["work"])
        let homeUrgent = ActionItem(kind: .task, title: "Fix leak", status: .created, priority: .urgent, tags: ["home"])

        #expect(config.matches(workHigh))
        #expect(!config.matches(workNormal))
        #expect(!config.matches(homeUrgent))

        AppleFocusFilterConfig.save(config, defaults: defaults)
        #expect(AppleFocusFilterConfig.load(defaults: defaults) == config)

        AppleFocusFilterConfig.save(AppleFocusFilterConfig(), defaults: defaults)
        #expect(AppleFocusFilterConfig.load(defaults: defaults) == nil)
    }

    @Test func appleEntityLookupOrdersOpenTasksAndFiltersProjects() {
        let items = [
            ActionItem(id: "t1", kind: .task, title: "Buy soil", status: .created, priority: .normal, tags: ["garden"]),
            ActionItem(id: "t2", kind: .task, title: "Ship Mac build", status: .created, pinned: true, priority: .high, tags: ["work"]),
            ActionItem(id: "t3", kind: .task, title: "Done item", status: .completed, priority: .urgent),
            ActionItem(id: "p1", kind: .searchQuery, title: "Apple Silicon ML", status: .completed, condensedAnswer: "Neural Engine notes"),
            ActionItem(id: "p2", kind: .searchQuery, title: "Deleted project", status: .dismissed)
        ]

        let open = AppleEntityLookup.openTasks(from: items)
        #expect(open.map(\.id) == ["t2", "t1"])
        #expect(AppleEntityLookup.openTasks(from: items, matching: "garden").map(\.id) == ["t1"])
        #expect(AppleEntityLookup.openTasks(from: items, focusFilter: AppleFocusFilterConfig(tagFilter: "work")).map(\.id) == ["t2"])

        let projects = AppleEntityLookup.activeProjects(from: items)
        #expect(projects.map(\.id) == ["p1"])
        #expect(AppleEntityLookup.activeProjects(from: items, matching: "neural").map(\.id) == ["p1"])
    }

    @Test func appleDarwinNotifierDeliversCrossProcessSignal() async {
        let uniqueName = "com.meeker.tests.darwin.\(UUID().uuidString)"
        let notifier = AppleDarwinNotifier(name: uniqueName)
        notifier.startObserving()
        defer { notifier.stopObserving() }

        let received: Bool = await withCheckedContinuation { continuation in
            final class Box: @unchecked Sendable {
                var token: NSObjectProtocol?
                var resumed = false
            }
            let box = Box()
            box.token = NotificationCenter.default.addObserver(
                forName: .meekerExternalStoreDidChange,
                object: nil,
                queue: nil
            ) { _ in
                guard !box.resumed else { return }
                box.resumed = true
                if let token = box.token { NotificationCenter.default.removeObserver(token) }
                continuation.resume(returning: true)
            }
            AppleDarwinNotifier.postStateDidChange(name: uniqueName)
            Task {
                try? await Task.sleep(for: .seconds(2))
                guard !box.resumed else { return }
                box.resumed = true
                if let token = box.token { NotificationCenter.default.removeObserver(token) }
                continuation.resume(returning: false)
            }
        }
        #expect(received)
    }

    @Test func appleWindowSceneIDValidatesSessionPayloadsSafely() {
        #expect(AppleWindowSceneID.memoryConversation == "meeker.window.memory")
        #expect(AppleWindowSceneID.validatedSessionID("  sess_42  ") == "sess_42")
        #expect(AppleWindowSceneID.validatedSessionID(nil) == nil)
        #expect(AppleWindowSceneID.validatedSessionID("   ") == nil)
        #expect(AppleWindowSceneID.validatedSessionID("sess_1\nmalformed") == nil)
        #expect(AppleWindowSceneID.validatedSessionID(String(repeating: "a", count: 200)) == nil)
    }

    @Test func spotlightIndexDiffEmitsOnlyChangedUpsertsAndRemovedIDs() {
        let r1 = SpotlightIndexRecord(id: "session:1", domain: .session, title: "Standup", snippet: "Ship build", keywords: ["Meeker"], contentModificationDate: nil)
        let r2 = SpotlightIndexRecord(id: "action:2", domain: .action, title: "Upload", snippet: "TestFlight", keywords: ["Meeker"], contentModificationDate: nil)
        let r2Updated = SpotlightIndexRecord(id: "action:2", domain: .action, title: "Upload Build 38", snippet: "TestFlight", keywords: ["Meeker"], contentModificationDate: nil)
        let r3 = SpotlightIndexRecord(id: "project:3", domain: .project, title: "Catalyst", snippet: "Mac native", keywords: ["Meeker"], contentModificationDate: nil)

        // Identical snapshot -> empty diff (zero Spotlight writes).
        let noop = SpotlightIndexDiff.compute(previous: [r1, r2], current: [r1, r2])
        #expect(noop.isEmpty)

        // r1 deleted, r2 modified, r3 added -> minimal diff without touching unchanged items.
        let diff = SpotlightIndexDiff.compute(previous: [r1, r2], current: [r2Updated, r3])
        #expect(diff.removedIDs == ["session:1"])
        #expect(diff.upserted == [r2Updated, r3])
    }
}
