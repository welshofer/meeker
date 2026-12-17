import BackgroundTasks
import MeekerCore
import SwiftUI
import UIKit

final class MeekerAppDelegate: NSObject, UIApplicationDelegate {
    static let morningBriefingTaskId = "com.meeker.morning-briefing"

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        MeekerNotificationManager.shared.registerCategories()
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.morningBriefingTaskId, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            Self.scheduleNextMorningBriefingRefresh()
            let work = Task { @MainActor in
                let state = SharedStore.shared.load()
                guard !state.isReadOnlySnapshot else {
                    refreshTask.setTaskCompleted(success: false)
                    return
                }
                let prefs = state.preferences
                let schedule = MeekerNotificationManager.shared.syncMorningBriefingSchedule(
                    enabled: prefs.morningBriefingEnabled,
                    hour: prefs.morningBriefingHour,
                    minute: prefs.morningBriefingMinute
                )
                let success = await withTaskCancellationHandler {
                    await schedule.value
                } onCancel: {
                    schedule.cancel()
                }
                refreshTask.setTaskCompleted(success: success && !Task.isCancelled)
            }
            refreshTask.expirationHandler = { work.cancel() }
        }
        Self.scheduleNextMorningBriefingRefresh()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in
            MeekerNotificationManager.shared.handleRemoteDeviceToken(deviceToken)
        }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Non-fatal on Simulator or when Push entitlement isn't provisioned
    }

    static func scheduleNextMorningBriefingRefresh() {
        let req = BGAppRefreshTaskRequest(identifier: morningBriefingTaskId)
        req.earliestBeginDate = Date(timeIntervalSinceNow: 6 * 3600)
        try? BGTaskScheduler.shared.submit(req)
    }
}

@main
struct MeekerApp: App {
    @UIApplicationDelegateAdaptor(MeekerAppDelegate.self) private var appDelegate
    @State private var model = MeekerAppModel()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // A tab tap opens the whole day. Deep links set selectedTab directly
    // so their requested reminder, event or schedule stays intact.
    private var tabSelection: Binding<AppTab> {
        Binding(get: { model.selectedTab }, set: { tab in
            if tab == .today { model.requestedTodayBucket = "today" }
            model.selectedTab = tab
        })
    }

    var body: some Scene {
        WindowGroup { workspace }
    }

    @ViewBuilder private var workspace: some View {
        if model.storageUnavailable {
            ContentUnavailableView {
                Label("Can’t open Meeker", systemImage: "externaldrive.badge.exclamationmark")
            } description: {
                Text("Your conversations are unavailable. Unlock your device or check available storage, then try again.")
                    .foregroundStyle(Color.primary.opacity(0.78))
                    .frame(maxWidth: 420)
            } actions: {
                Button { model.openWorkspace() } label: {
                    Label("Try again", systemImage: "arrow.clockwise")
                        .font(.headline)
                        .foregroundStyle(MeekerTheme.onAccent)
                }
                .controlSize(.large)
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("storage.retry")
            }
            .modifier(WorkspaceStyle())
        } else {
            ZStack(alignment: .bottom) {
                TabView(selection: tabSelection) {
                    CaptureView(model: model)
                        .tabItem { Label("Capture", systemImage: "waveform") }
                        .tag(AppTab.capture)

                    TodayInboxView(model: model)
                        .tabItem { Label("Today", systemImage: "calendar") }
                        .tag(AppTab.today)

                    ProjectsView(model: model)
                        .tabItem { Label("Projects", systemImage: "folder") }
                        .tag(AppTab.projects)

                    MemoryView(model: model)
                        .tabItem { Label("Memory", systemImage: "bubble.left.and.bubble.right") }
                        .tag(AppTab.memory)
                }

                if let toast = model.toastMessage {
                    Button {
                        model.dismissToast()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(MeekerTheme.warmGold)
                            Text(toast)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white)
                                .multilineTextAlignment(.leading)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(Color(red: 0.14, green: 0.13, blue: 0.12).opacity(0.95), in: Capsule())
                        .shadow(radius: 10, y: 4)
                    }
                    .buttonStyle(.plain)
                    .padding(.horizontal, 16)
                    .padding(.bottom, model.selectedTab == .capture ? 146 : 78)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    .accessibilityLabel(toast)
                    .accessibilityHint("Tap to dismiss notification")
                }
            }
            .environment(model)
            .observeDuoHingePosture()
            .animation(reduceMotion ? nil : .snappy, value: model.toastMessage)
            .task {
                MeekerNotificationManager.shared.configure(
                    onDeepLink: { url in
                        model.handleDeepLink(url)
                    },
                    onDeviceTokenUpdated: { tokenHex in
                        Task { await model.syncPushDeviceRegistration(apnsToken: tokenHex) }
                    }
                )
                await MeekerNotificationManager.shared.registerForRemoteNotificationsIfAuthorized()
                model.syncMorningBriefingLocally()
                #if DEBUG
                let args = ProcessInfo.processInfo.arguments
                if let idx = args.firstIndex(of: "--open-url"), idx + 1 < args.count,
                   let launchURL = URL(string: args[idx + 1]) {
                    model.handleDeepLink(launchURL)
                }
                #endif
                await model.checkCloudHealthAndSync()
                model.resolveProjectLink()
                model.startLiveSyncStream()
            }
            .onOpenURL { url in
                model.handleDeepLink(url)
            }
            .sheet(isPresented: $model.showSettings) {
                SettingsView(model: model)
                    .environment(model)
                    .modifier(WorkspaceStyle())
            }
            .sheet(item: $model.deepLinkedResearchItem) { item in
                ResearchReportSheet(item: item) { depth in
                    await model.rerunResearch(item, depth: depth)
                }
                .environment(model)
            }
            .modifier(WorkspaceStyle())
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    model.handleAppBecameActive()
                case .inactive, .background:
                    model.stopLiveSyncStream()
                    model.checkpointActiveDraft()
                @unknown default:
                    break
                }
            }
        }
    }
}
