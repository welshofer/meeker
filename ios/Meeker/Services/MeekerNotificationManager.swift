import Foundation
import MeekerCore
import UIKit
@preconcurrency import UserNotifications
import WidgetKit

/// Optional local notification manager for long-running Meeker jobs:
/// White Papers, Research Briefs, Infographics, Video Overviews, and Full White Paper Audio narrations.
/// Supports Lock Screen banners, foreground banners when viewing another screen,
/// and tap-to-open deep links (`meeker://research?id=<itemId>`).
@MainActor
final class MeekerNotificationManager: NSObject {
    static let shared = MeekerNotificationManager()
    static let videoCategoryIdentifier = "MEEKER_VIDEO"

    /// Tracks which research item sheet is currently visible on screen so we don't fire a redundant
    /// foreground banner while the user is already staring directly at that report.
    var activeVisibleResearchItemId: String?

    /// Cached APNs device token hex string (registered with Cloud Run `/api/devices/register`).
    private(set) var apnsDeviceTokenHex: String? = UserDefaults.standard.string(forKey: "meeker.apnsDeviceTokenHex")

    private let navigation = NotificationNavigation()
    private var onDeviceTokenUpdated: (@MainActor (String) -> Void)?
    private var isConfigured = false
    private var accountNotificationEpoch: UInt64 = 0
    private let briefingSchedule = BriefingSchedule()
    private let focusSchedule = BriefingSchedule()

    private override init() {
        super.init()
    }

    /// Cancels in-flight notification posts/schedules, clears visible-sheet suppression state,
    /// and removes all pending and delivered notifications at sign-out or account-switch boundaries.
    ///
    /// Uses `BriefingSchedule.replace(committed: true)` with explicit post-drain removals so any
    /// in-flight `center.add(...)` XPC call cannot survive after `removeAllPendingNotificationRequests()`.
    func clearAllAccountNotifications() {
        accountNotificationEpoch &+= 1
        activeVisibleResearchItemId = nil
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
        MeekerAppDelegate.syncMorningBriefingBackgroundRefresh(enabled: false)
        _ = briefingSchedule.replace(committed: true) {
            let currentCenter = UNUserNotificationCenter.current()
            currentCenter.removePendingNotificationRequests(withIdentifiers: ["meeker-morning-briefing-daily"])
            currentCenter.removeDeliveredNotifications(withIdentifiers: ["meeker-morning-briefing-daily"])
            MeekerAppDelegate.syncMorningBriefingBackgroundRefresh(enabled: false)
            return true
        }
        _ = focusSchedule.replace(committed: true) {
            let currentCenter = UNUserNotificationCenter.current()
            currentCenter.removePendingNotificationRequests(withIdentifiers: [FocusFinishAlert.identifier])
            currentCenter.removeDeliveredNotifications(withIdentifiers: [FocusFinishAlert.identifier])
            return true
        }
    }

    func configure(
        onDeepLink: @escaping @MainActor (URL) -> Void,
        onDeviceTokenUpdated: (@MainActor (String) -> Void)? = nil
    ) {
        navigation.bind(onDeepLink)
        if let onDeviceTokenUpdated {
            self.onDeviceTokenUpdated = onDeviceTokenUpdated
        }
    }

    func registerCategories() {
        guard !isConfigured else { return }
        isConfigured = true
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let videoCategory = UNNotificationCategory(
            identifier: Self.videoCategoryIdentifier,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        let briefingCategory = UNNotificationCategory(
            identifier: BriefingAction.category,
            actions: BriefingAction.allCases.map { action in
                UNNotificationAction(identifier: action.rawValue, title: action.title, options: .foreground,
                                     icon: UNNotificationActionIcon(systemImageName: action.symbol))
            },
            intentIdentifiers: [],
            hiddenPreviewsBodyPlaceholder: "Morning brief",
            options: []
        )
        let focusActions = [
            UNNotificationAction(
                identifier: AppleNotificationQuickAction.extendFocus5m.rawValue,
                title: AppleNotificationQuickAction.extendFocus5m.title,
                options: [.authenticationRequired],
                icon: UNNotificationActionIcon(systemImageName: AppleNotificationQuickAction.extendFocus5m.symbol)
            )
        ]
        let focusCategory = UNNotificationCategory(
            identifier: FocusFinishAlert.category, actions: focusActions, intentIdentifiers: [],
            hiddenPreviewsBodyPlaceholder: "Focus timer", options: []
        )
        let taskActions = [
            UNNotificationAction(
                identifier: AppleNotificationQuickAction.completeTask.rawValue,
                title: AppleNotificationQuickAction.completeTask.title,
                options: [.authenticationRequired],
                icon: UNNotificationActionIcon(systemImageName: AppleNotificationQuickAction.completeTask.symbol)
            ),
            UNNotificationAction(
                identifier: AppleNotificationQuickAction.snoozeTaskTomorrow.rawValue,
                title: AppleNotificationQuickAction.snoozeTaskTomorrow.title,
                options: [.authenticationRequired],
                icon: UNNotificationActionIcon(systemImageName: AppleNotificationQuickAction.snoozeTaskTomorrow.symbol)
            )
        ]
        let taskCategory = UNNotificationCategory(
            identifier: AppleNotificationQuickAction.taskReminderCategory,
            actions: taskActions,
            intentIdentifiers: [],
            hiddenPreviewsBodyPlaceholder: "Meeker task",
            options: []
        )
        center.setNotificationCategories([videoCategory, briefingCategory, focusCategory, taskCategory])
    }

    func registerForRemoteNotificationsIfAuthorized() async {
        let status = await authorizationStatus()
        guard status == .authorized || status == .provisional || status == .ephemeral else { return }
        UIApplication.shared.registerForRemoteNotifications()
    }

    func handleRemoteDeviceToken(_ deviceToken: Data) {
        let hex = deviceToken.map { String(format: "%02x", $0) }.joined()
        guard hex.count >= 32 else { return }
        apnsDeviceTokenHex = hex
        UserDefaults.standard.set(hex, forKey: "meeker.apnsDeviceTokenHex")
        onDeviceTokenUpdated?(hex)
    }

    /// Schedules (or cancels) a repeating native iOS daily Morning Briefing notification at the user's
    /// chosen local hour/minute so briefings fire reliably even offline or without an APNs server key.
    @discardableResult
    func syncMorningBriefingSchedule(enabled: Bool, hour: Int, minute: Int) -> Task<Bool, Never> {
        briefingSchedule.replace {
            let center = UNUserNotificationCenter.current()
            let identifier = "meeker-morning-briefing-daily"
            guard enabled else {
                center.removePendingNotificationRequests(withIdentifiers: [identifier])
                MeekerAppDelegate.syncMorningBriefingBackgroundRefresh(enabled: false)
                return true
            }
            let status = await self.authorizationStatus()
            guard !Task.isCancelled else { return false }
            let authorized = status == .authorized || status == .provisional || status == .ephemeral
            guard MorningBriefingRefreshPolicy.shouldScheduleBackgroundRefresh(
                morningBriefingEnabled: enabled,
                isReadOnlySnapshot: false,
                notificationsAuthorized: authorized
            ) else {
                center.removePendingNotificationRequests(withIdentifiers: [identifier])
                MeekerAppDelegate.syncMorningBriefingBackgroundRefresh(enabled: false)
                return true
            }

            let content = UNMutableNotificationContent()
            content.title = "Good morning"
            // Repeating notifications can fire days after our last refresh.
            content.body = "Check today’s schedule, priorities and reminders."
            content.sound = .default
            content.categoryIdentifier = BriefingAction.category
            content.threadIdentifier = "meeker-morning-briefing"
            content.interruptionLevel = .active
            content.userInfo = [
                "deepLink": "meeker://today",
            ]

            var comps = DateComponents()
            comps.hour = max(0, min(23, hour))
            comps.minute = max(0, min(59, minute))
            let trigger = UNCalendarNotificationTrigger(dateMatching: comps, repeats: true)
            let req = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
            // Reuse the identifier so an update replaces the prior request.
            do {
                try await center.add(req)
                guard !Task.isCancelled else { return false }
                MeekerAppDelegate.syncMorningBriefingBackgroundRefresh(enabled: true)
                return true
            } catch {
                if !Task.isCancelled {
                    MeekerAppDelegate.syncMorningBriefingBackgroundRefresh(enabled: true)
                }
                return false
            }
        }
    }

    /// Permission is requested only by the bell button. Restoring a timer or
    /// changing its clock must never produce a system permission prompt.
    @discardableResult
    func syncFocusAlert(_ timer: FocusSessionState?, unavailable: @escaping @MainActor (String) -> Void) -> Task<Bool, Never> {
        let alert = FocusFinishAlert(timer)
        let enabled = timer?.alertEnabled == true && timer?.isFinished() == false
        return focusSchedule.replace(committed: true) {
            let center = UNUserNotificationCenter.current()
            let identifier = FocusFinishAlert.identifier
            guard enabled else {
                center.removePendingNotificationRequests(withIdentifiers: [identifier])
                center.removeDeliveredNotifications(withIdentifiers: [identifier])
                return true
            }
            if alert != nil {
                center.removeDeliveredNotifications(withIdentifiers: [identifier])
            } else {
                center.removePendingNotificationRequests(withIdentifiers: [identifier])
            }
            let status = await self.authorizationStatus()
            guard !Task.isCancelled else { return false }
            guard status == .authorized || status == .provisional || status == .ephemeral else {
                center.removePendingNotificationRequests(withIdentifiers: [identifier])
                unavailable("Finish alert unavailable. Allow notifications in Settings.")
                return false
            }
            // A paused session remembers the choice without scheduling anything.
            guard let delay = alert?.delay(at: .now) else {
                center.removePendingNotificationRequests(withIdentifiers: [identifier])
                return true
            }
            let content = UNMutableNotificationContent()
            content.title = FocusFinishAlert.title
            content.body = FocusFinishAlert.body
            content.categoryIdentifier = FocusFinishAlert.category
            content.userInfo = ["deepLink": FocusActivityState.destination.absoluteString]
            content.sound = .default
            let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)
            do {
                // Reusing the fixed identifier atomically replaces any existing pending alert
                // without leaving an unscheduled gap if iOS suspends across authorizationStatus().
                try await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: trigger))
                return true
            } catch {
                if !Task.isCancelled { unavailable("Couldn’t set the finish alert. Turn it off and on to try again.") }
                return false
            }
        }
    }

    func postLocalMorningBriefingNow(title: String, body: String) {
        let epoch = accountNotificationEpoch
        Task {
            let granted = await requestAuthorizationIfNeeded()
            guard granted, self.accountNotificationEpoch == epoch else { return }
            let identifier = "meeker-briefing-test-\(Int(Date().timeIntervalSince1970))"
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.categoryIdentifier = BriefingAction.category
            content.threadIdentifier = "meeker-morning-briefing"
            content.interruptionLevel = .active
            content.userInfo = ["deepLink": "meeker://today"]
            let req = UNNotificationRequest(
                identifier: identifier,
                content: content,
                trigger: nil
            )
            guard self.accountNotificationEpoch == epoch else { return }
            let center = UNUserNotificationCenter.current()
            try? await center.add(req)
            if self.accountNotificationEpoch != epoch {
                center.removePendingNotificationRequests(withIdentifiers: [identifier])
                center.removeDeliveredNotifications(withIdentifiers: [identifier])
            }
        }
    }

    func authorizationStatus() async -> UNAuthorizationStatus {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return settings.authorizationStatus
    }

    func statusLabel() async -> String {
        switch await authorizationStatus() {
        case .authorized: return "Allowed"
        case .provisional: return "Quiet"
        case .ephemeral: return "Temporary"
        case .denied: return "Denied"
        case .notDetermined: return "Not Set"
        @unknown default: return "Unknown"
        }
    }

    /// Requests notification permission only when status is `.notDetermined` (never nags if denied).
    @discardableResult
    func requestAuthorizationIfNeeded() async -> Bool {
        let status = await authorizationStatus()
        switch status {
        case .authorized, .provisional, .ephemeral:
            return true
        case .denied:
            return false
        case .notDetermined:
            return (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])) ?? false
        @unknown default:
            return false
        }
    }

    func notifyWhitePaperReady(report: WhitePaperReport, enabled: Bool) {
        guard enabled else { return }
        let figs = report.figureAssets.count
        let body = "\(report.title) · \(report.wordCount) words, \(figs) visual\(figs == 1 ? "" : "s"). Tap to read & export."
        post(
            identifier: "meeker-wp-ready-\(report.id)",
            title: "White Paper Ready",
            body: body,
            itemId: report.actionItemId,
            threadId: "meeker-whitepapers"
        )
    }

    func notifyFullAudioReady(report: WhitePaperReport, enabled: Bool) {
        guard enabled else { return }
        let dur = report.formattedFullAudioDuration.map { " (\($0))" } ?? ""
        let format = report.fullAudioFormat ?? .audiobook
        let cast = report.fullAudioCastLabel.map { " · \($0)" } ?? ""
        let body = "\(report.title)\(dur)\(cast). Tap to listen or download."
        post(
            identifier: "meeker-audio-ready-\(report.id)",
            title: "\(format.displayName) Ready",
            body: body,
            itemId: report.actionItemId,
            threadId: "meeker-audio"
        )
    }

    func notifyInfographicReady(report: WhitePaperReport, enabled: Bool) {
        guard enabled else { return }
        let orientLabel = (report.infographicOrientation ?? .portrait).displayName
        let body = "\(report.infographicTitle ?? report.title) · \(orientLabel) visual ready to preview, share, or save."
        post(
            identifier: "meeker-infographic-ready-\(report.id)",
            title: "Infographic Ready",
            body: body,
            itemId: report.actionItemId,
            threadId: "meeker-infographics"
        )
    }

    func notifyVideoReady(
        title: String,
        mode: VideoProductionMode,
        durationLabel: String?,
        itemId: String,
        reportId: String
    ) {
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let displayTitle = cleanTitle.isEmpty ? "Video Overview" : cleanTitle
        let cleanDuration = durationLabel?.trimmingCharacters(in: .whitespacesAndNewlines)
        let durSuffix = (cleanDuration?.isEmpty == false) ? " (\(cleanDuration!))" : ""
        let body = "\(displayTitle)\(durSuffix) · \(mode.shortName) video ready to watch, save, or share."
        post(
            identifier: "meeker-video-ready-\(reportId)",
            title: "Video Ready",
            body: body,
            itemId: itemId,
            threadId: "meeker-videos",
            categoryIdentifier: Self.videoCategoryIdentifier,
            reportId: reportId
        )
    }

    func notifyGoogleSlidesReady(report: WhitePaperReport, enabled: Bool) {
        guard enabled else { return }
        let count = report.googleSlidesCount ?? 10
        let visuals = report.googleSlidesVisualCount ?? 0
        let visualNote = visuals > 0 ? ", \(visuals) Nano Banana visuals" : ""
        let body = "\(report.googleSlidesTitle ?? report.title) · \(count) slides\(visualNote) saved to Google Slides."
        post(
            identifier: "meeker-slides-ready-\(report.id)",
            title: "Google Slides Deck Ready",
            body: body,
            itemId: report.actionItemId,
            threadId: "meeker-slides"
        )
    }

    func notifyGoogleSheetReady(report: WhitePaperReport, enabled: Bool) {
        guard enabled else { return }
        let tabs = report.googleSheetTabCount ?? 2
        let rows = report.googleSheetRowCount ?? 0
        let rowNote = rows > 0 ? " · \(rows) data rows" : ""
        let body = "\(report.googleSheetTitle ?? report.title) · \(tabs) tab\(tabs == 1 ? "" : "s")\(rowNote) saved in Meeker Sheets."
        post(
            identifier: "meeker-sheet-ready-\(report.id)",
            title: "Google Sheet Ready",
            body: body,
            itemId: report.actionItemId,
            threadId: "meeker-sheets"
        )
    }

    func notifyResearchReady(item: ActionItem, enabled: Bool) {
        guard enabled else { return }
        let snippet = (item.condensedAnswer ?? "")
            .replacingOccurrences(of: #"[*_`#]"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let preview = snippet.isEmpty
            ? "Tap to read your grounded research report."
            : String(snippet.prefix(140)) + (snippet.count > 140 ? "…" : "")
        post(
            identifier: "meeker-research-ready-\(item.id)",
            title: "Research Complete: \(String(item.title.prefix(54)))",
            body: preview,
            itemId: item.id,
            threadId: "meeker-research"
        )
    }

    func notifyJobFailed(title: String, detail: String, itemId: String, enabled: Bool) {
        guard enabled else { return }
        post(
            identifier: "meeker-job-failed-\(itemId)-\(Int(Date().timeIntervalSince1970))",
            title: title,
            body: String(detail.prefix(160)),
            itemId: itemId,
            threadId: "meeker-alerts"
        )
    }

    private func post(
        identifier: String,
        title: String,
        body: String,
        itemId: String,
        threadId: String,
        categoryIdentifier: String? = nil,
        reportId: String? = nil
    ) {
        let appState = UIApplication.shared.applicationState
        // If an active Apple Focus Filter requests quiet alerts, suppress non-urgent studio completion banners.
        if AppleFocusFilterConfig.load()?.quietNotifications == true && threadId != "meeker-alerts" {
            return
        }
        // If the app is active in the foreground AND the user is already staring right at this exact report sheet,
        // skip the redundant OS banner (in-app toast + live UI already updates right in front of them!).
        if appState == .active && activeVisibleResearchItemId == itemId {
            return
        }

        let epoch = accountNotificationEpoch
        Task {
            let status = await authorizationStatus()
            guard self.accountNotificationEpoch == epoch else { return }
            guard status == .authorized || status == .provisional || status == .ephemeral else { return }

            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.threadIdentifier = threadId
            content.interruptionLevel = .active
            if let categoryIdentifier, !categoryIdentifier.isEmpty {
                content.categoryIdentifier = categoryIdentifier
            }
            var info = ["itemId": itemId]
            info["deepLink"] = BriefingAction.researchDestination(id: itemId)?.absoluteString
            if let reportId, !reportId.isEmpty {
                info["reportId"] = reportId
            }
            content.userInfo = info

            let request = UNNotificationRequest(
                identifier: identifier,
                content: content,
                trigger: nil // Deliver immediately
            )
            guard self.accountNotificationEpoch == epoch else { return }
            let center = UNUserNotificationCenter.current()
            try? await center.add(request)
            if self.accountNotificationEpoch != epoch {
                center.removePendingNotificationRequests(withIdentifiers: [identifier])
                center.removeDeliveredNotifications(withIdentifiers: [identifier])
            }
        }
    }
}

extension MeekerNotificationManager: UNUserNotificationCenterDelegate {
    // UIKit may update its snapshot from the response completion. The async
    // delegate thunk can resume off-main even if navigation ran on MainActor.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping @Sendable (UNNotificationPresentationOptions) -> Void
    ) {
        let itemId = notification.request.content.userInfo["itemId"] as? String
        Task { @MainActor in
            let visible = itemId != nil && self.activeVisibleResearchItemId == itemId
            completionHandler(visible ? [] : [.banner, .list, .sound])
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping @Sendable () -> Void
    ) {
        let content = response.notification.request.content
        let action = response.actionIdentifier
        let itemId = content.userInfo["itemId"] as? String
        let notificationAccountKey = (content.userInfo["accountKey"] as? String)
            .flatMap { $0.isEmpty ? nil : $0 }
        if let command = AppleNotificationQuickAction.backgroundCommand(actionIdentifier: action, itemId: itemId) {
            Task.detached(priority: .userInitiated) {
                let allowed = await MainActor.run {
                    BiometricLockManager.shared.shouldAllowBackgroundMutation()
                }
                guard allowed else {
                    await MainActor.run { completionHandler() }
                    return
                }
                var extendedFocus: FocusSessionState?
                var clearedFocus = false
                var reloadTarget: WidgetReloadTarget?
                switch command {
                case .extendFocus(let minutes):
                    extendedFocus = SharedStore.shared.extendActiveFocusTimer(minutes: minutes)
                    if extendedFocus != nil {
                        reloadTarget = .focusOnly
                    }
                case .completeTask(let id):
                    if let outcome = SharedStore.shared.completeOrReopenTaskFromBackground(
                        itemId: id,
                        allowReopen: false,
                        expectedAccountKey: notificationAccountKey
                    ) {
                        if let appleId = outcome.item.appleEventId, !appleId.isEmpty {
                            _ = await WidgetEventKitBridge.shared.setReminderCompleted(
                                identifier: appleId,
                                completed: outcome.item.status == .completed
                            )
                        }
                        let affectsPending = outcome.previousStatus == .pending || outcome.item.status == .pending
                        clearedFocus = outcome.clearedFocus
                        reloadTarget = .forActionMutation(
                            affectsPendingSuggestions: affectsPending,
                            affectsFocusSession: clearedFocus
                        )
                    }
                case .snoozeTask(let id):
                    let now = Date()
                    if let outcome = SharedStore.shared.snoozeTaskFromBackground(
                        itemId: id,
                        referenceDate: now,
                        expectedAccountKey: notificationAccountKey
                    ) {
                        if let appleId = outcome.item.appleEventId, !appleId.isEmpty {
                            _ = await WidgetEventKitBridge.shared.syncLinkedReminderDueDate(
                                identifier: appleId,
                                rawDueDate: outcome.item.dueDate,
                                at: now
                            )
                        }
                        reloadTarget = .actionsAndBriefing
                    }
                }
                if let extendedFocus {
                    await syncFocusLiveActivities(extendedFocus)
                    let alertTask = await MainActor.run { () -> Task<Bool, Never> in
                        FocusLiveActivityManager.shared.reconcile(extendedFocus, allowStart: false)
                        return MeekerNotificationManager.shared.syncFocusAlert(extendedFocus) { _ in }
                    }
                    #if !targetEnvironment(macCatalyst)
                    ControlCenter.shared.reloadControls(ofKind: FocusWidgetTimeline.controlKind)
                    #endif
                    _ = await alertTask.value
                } else if clearedFocus {
                    await syncFocusLiveActivities(nil)
                    let alertTask = await MainActor.run { () -> Task<Bool, Never> in
                        FocusLiveActivityManager.shared.reconcile(nil, allowStart: false)
                        return MeekerNotificationManager.shared.syncFocusAlert(nil) { _ in }
                    }
                    #if !targetEnvironment(macCatalyst)
                    ControlCenter.shared.reloadControls(ofKind: FocusWidgetTimeline.controlKind)
                    #endif
                    _ = await alertTask.value
                }
                if let reloadTarget {
                    for kind in reloadTarget.widgetKinds {
                        WidgetCenter.shared.reloadTimelines(ofKind: kind)
                    }
                    AppleDarwinNotifier.postStateDidChange()
                }
                await MainActor.run { completionHandler() }
            }
            return
        }
        let url = BriefingAction.destination(
            category: content.categoryIdentifier,
            action: action == UNNotificationDefaultActionIdentifier ? nil : action,
            defaultLink: content.userInfo["deepLink"] as? String
        )
        Task { @MainActor in
            defer { completionHandler() }
            if let url { self.navigation.receive(url) }
        }
    }
}
