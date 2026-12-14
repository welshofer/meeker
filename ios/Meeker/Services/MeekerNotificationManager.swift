import Foundation
import MeekerCore
import UIKit
@preconcurrency import UserNotifications

/// Optional local notification manager for long-running Meeker jobs:
/// White Papers, Research Briefs, and Full White Paper Audio narrations.
/// Supports Lock Screen banners, foreground banners when viewing another screen,
/// and tap-to-open deep links (`meeker://research?id=<itemId>`).
@MainActor
final class MeekerNotificationManager: NSObject {
    static let shared = MeekerNotificationManager()

    /// Tracks which research item sheet is currently visible on screen so we don't fire a redundant
    /// foreground banner while the user is already staring directly at that report.
    var activeVisibleResearchItemId: String?

    private var onDeepLink: (@MainActor (URL) -> Void)?
    private var isConfigured = false

    private override init() {
        super.init()
    }

    func configure(onDeepLink: @escaping @MainActor (URL) -> Void) {
        self.onDeepLink = onDeepLink
        guard !isConfigured else { return }
        isConfigured = true
        UNUserNotificationCenter.current().delegate = self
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
        let voice = report.fullAudioVoiceName ?? "Aoede"
        let body = "\(report.title)\(dur) narrated by \(voice). Tap to listen or download M4A."
        post(
            identifier: "meeker-audio-ready-\(report.id)",
            title: "Full White Paper Audio Ready",
            body: body,
            itemId: report.actionItemId,
            threadId: "meeker-audio"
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
        threadId: String
    ) {
        let appState = UIApplication.shared.applicationState
        // If the app is active in the foreground AND the user is already staring right at this exact report sheet,
        // skip the redundant OS banner (in-app toast + live UI already updates right in front of them!).
        if appState == .active && activeVisibleResearchItemId == itemId {
            return
        }

        Task {
            let status = await authorizationStatus()
            guard status == .authorized || status == .provisional || status == .ephemeral else { return }

            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            content.threadIdentifier = threadId
            content.interruptionLevel = .active
            content.userInfo = [
                "itemId": itemId,
                "deepLink": "meeker://research?id=\(itemId)",
            ]

            let request = UNNotificationRequest(
                identifier: identifier,
                content: content,
                trigger: nil // Deliver immediately
            )
            try? await UNUserNotificationCenter.current().add(request)
        }
    }
}

extension MeekerNotificationManager: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        let itemId = notification.request.content.userInfo["itemId"] as? String
        let isViewingSameItem = await MainActor.run {
            itemId != nil && MeekerNotificationManager.shared.activeVisibleResearchItemId == itemId
        }
        return isViewingSameItem ? [] : [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        if let link = userInfo["deepLink"] as? String, let url = URL(string: link) {
            await MainActor.run {
                MeekerNotificationManager.shared.onDeepLink?(url)
            }
        }
    }
}
