#if canImport(BackgroundTasks) && !targetEnvironment(macCatalyst)
import BackgroundTasks
#endif
import CoreSpotlight
import MeekerCore
import SwiftUI
import UIKit

#if canImport(BackgroundTasks) && !targetEnvironment(macCatalyst)
private final class BackgroundRefreshCompletionGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    private let task: BGAppRefreshTask

    init(task: BGAppRefreshTask) {
        self.task = task
    }

    func finish(success: Bool) {
        let shouldFinish: Bool = lock.withLock {
            guard !completed else { return false }
            completed = true
            return true
        }
        if shouldFinish {
            task.setTaskCompleted(success: success)
        }
    }
}

/// Non-actor registration bridge for `BGTaskScheduler` so Swift 6 never inherits
/// `@MainActor` isolation from `UIApplicationDelegate` into the launch handler
/// invoked on `com.apple.BGTaskScheduler` (which otherwise traps via `_dispatch_assert_queue_fail`).
private enum MorningBriefingBackgroundTask {
    static let identifier = "com.meeker.morning-briefing"

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            scheduleNext()
            let completion = BackgroundRefreshCompletionGuard(task: refreshTask)
            let work = Task.detached(priority: .utility) {
                guard !Task.isCancelled else {
                    completion.finish(success: false)
                    return
                }
                let state = SharedStore.shared.load()
                guard !Task.isCancelled, !state.isReadOnlySnapshot else {
                    completion.finish(success: false)
                    return
                }
                let prefs = state.preferences
                let schedule = await MainActor.run {
                    MeekerNotificationManager.shared.syncMorningBriefingSchedule(
                        enabled: prefs.morningBriefingEnabled,
                        hour: prefs.morningBriefingHour,
                        minute: prefs.morningBriefingMinute
                    )
                }
                let success = await withTaskCancellationHandler {
                    await schedule.value
                } onCancel: {
                    schedule.cancel()
                }
                completion.finish(success: success && !Task.isCancelled)
            }
            refreshTask.expirationHandler = {
                work.cancel()
            }
        }
    }

    static func scheduleNext() {
        let req = BGAppRefreshTaskRequest(identifier: identifier)
        req.earliestBeginDate = Date(timeIntervalSinceNow: 6 * 3600)
        try? BGTaskScheduler.shared.submit(req)
    }
}
#else
private enum MorningBriefingBackgroundTask {
    static let identifier = "com.meeker.morning-briefing"
    static func register() {}
    static func scheduleNext() {}
}
#endif

@MainActor
final class MeekerQuickActionRouter {
    static let shared = MeekerQuickActionRouter()
    private var pendingURL: URL?
    private var handler: (@MainActor (URL) -> Void)?

    func bind(_ handler: @escaping @MainActor (URL) -> Void) {
        self.handler = handler
        if let pending = pendingURL {
            pendingURL = nil
            handler(pending)
        }
    }

    @discardableResult
    func receive(shortcutType: String) -> Bool {
        guard let url = AppleHomeQuickAction.resolveURL(shortcutType: shortcutType) else { return false }
        if let handler {
            handler(url)
        } else {
            pendingURL = url
        }
        return true
    }
}

final class MeekerQuickActionSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        if let item = connectionOptions.shortcutItem {
            _ = MeekerQuickActionRouter.shared.receive(shortcutType: item.type)
        }
    }

    func windowScene(
        _ windowScene: UIWindowScene,
        performActionFor shortcutItem: UIApplicationShortcutItem,
        completionHandler: @escaping (Bool) -> Void
    ) {
        completionHandler(MeekerQuickActionRouter.shared.receive(shortcutType: shortcutItem.type))
    }
}

final class MeekerAppDelegate: NSObject, UIApplicationDelegate {
    static let switcherKey = "meeker.hideInAppSwitcher"
    static let morningBriefingTaskId = MorningBriefingBackgroundTask.identifier

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        for name in [UIScene.willDeactivateNotification, UIScene.didEnterBackgroundNotification,
                     UIScene.didActivateNotification, UIScene.didDisconnectNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(updatePreview(_:)), name: name, object: nil)
        }
        MeekerNotificationManager.shared.registerCategories()
        MorningBriefingBackgroundTask.register()
        MorningBriefingBackgroundTask.scheduleNext()
        #if !targetEnvironment(macCatalyst)
        application.shortcutItems = AppleHomeQuickAction.allCases.map { action in
            UIApplicationShortcutItem(
                type: action.rawValue,
                localizedTitle: action.title,
                localizedSubtitle: action.subtitle,
                icon: UIApplicationShortcutIcon(systemImageName: action.systemImage),
                userInfo: nil
            )
        }
        #endif
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        if let item = options.shortcutItem {
            _ = MeekerQuickActionRouter.shared.receive(shortcutType: item.type)
        }
        let config = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        config.delegateClass = MeekerQuickActionSceneDelegate.self
        return config
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { @MainActor in
            MeekerNotificationManager.shared.handleRemoteDeviceToken(deviceToken)
        }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // Non-fatal on Simulator or when Push entitlement isn't provisioned
    }

    // UIKit can snapshot a scene as soon as it backgrounds. Cover its windows
    // synchronously so a presented sheet cannot appear above the privacy view.
    @objc private func updatePreview(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene else { return }
        let leaving = notification.name == UIScene.willDeactivateNotification
            || notification.name == UIScene.didEnterBackgroundNotification
        let hide = leaving && (UserDefaults.standard.object(forKey: Self.switcherKey) as? Bool ?? true)
        UIView.performWithoutAnimation {
            for window in scene.windows {
                let existing = window.subviews.first { $0 is SwitcherCover }
                guard hide, window.windowLevel == .normal else {
                    existing?.removeFromSuperview()
                    continue
                }
                let cover = existing ?? SwitcherCover(frame: window.bounds)
                if existing == nil { window.addSubview(cover) }
                window.bringSubviewToFront(cover)
                cover.frame = window.bounds
                cover.layoutIfNeeded()
            }
        }
    }

    nonisolated static func scheduleNextMorningBriefingRefresh() {
        MorningBriefingBackgroundTask.scheduleNext()
    }
}

private final class SwitcherCover: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backgroundColor = UIColor(red: 17 / 255, green: 29 / 255, blue: 53 / 255, alpha: 1)
        isUserInteractionEnabled = false
        accessibilityElementsHidden = true

        let style = UIImage.SymbolConfiguration(pointSize: 46, weight: .medium)
        let waveform = UIImageView(image: UIImage(systemName: "waveform", withConfiguration: style))
        waveform.tintColor = UIColor(red: 1, green: 0.65, blue: 0.33, alpha: 1)
        let name = UILabel()
        name.text = "Meeker"
        name.font = .preferredFont(forTextStyle: .title1)
        name.adjustsFontForContentSizeCategory = true
        name.textColor = .white
        let mark = UIStackView(arrangedSubviews: [waveform, name])
        mark.axis = .vertical
        mark.alignment = .center
        mark.spacing = 12
        mark.translatesAutoresizingMaskIntoConstraints = false
        addSubview(mark)
        NSLayoutConstraint.activate([
            mark.centerXAnchor.constraint(equalTo: centerXAnchor),
            mark.centerYAnchor.constraint(equalTo: centerYAnchor),
            mark.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor)
        ])
    }

    required init?(coder: NSCoder) { nil }
}

@main
struct MeekerApp: App {
    @UIApplicationDelegateAdaptor(MeekerAppDelegate.self) private var appDelegate
    @State private var model = MeekerAppModel()
    @State private var darwinNotifier = AppleDarwinNotifier()
    @State private var biometricLock = BiometricLockManager.shared
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    // A tab tap opens the whole day. Deep links set selectedTab directly
    // so their requested reminder, event or schedule stays intact.
    private var tabSelection: Binding<AppTab> {
        Binding(get: { model.selectedTab }, set: { tab in
            if tab == .today { model.requestedTodayBucket = "today" }
            model.selectedTab = tab
        })
    }

    private var windowChrome: WindowChromeState {
        let tabTitle: String = switch model.selectedTab {
        case .capture: "Capture"
        case .today: "Today"
        case .projects: "Projects"
        case .memory: "Memory"
        }
        let openTasks = model.actionItems.filter { $0.kind == .task && $0.status == .created }.count
        let pending = model.actionItems.filter { $0.status == .pending }.count
        let focusRunning = model.activeFocusSession.map { !$0.isPaused && !$0.isFinished() } ?? false
        let focusPaused = model.activeFocusSession?.isPaused == true
        return WindowChromeState(
            tabTitle: tabTitle,
            isRecording: model.speech.isRecording,
            focusRunning: focusRunning,
            focusPaused: focusPaused,
            openTaskCount: openTasks,
            pendingSuggestionCount: pending
        )
    }

    private var activeHandoff: (kind: AppleHandoffActivity, targetId: String?) {
        if let project = model.deepLinkedResearchItem {
            return (.project, project.id)
        }
        switch model.selectedTab {
        case .capture: return (.capture, nil)
        case .today: return (.today, nil)
        case .projects: return (.project, model.activeHandoffProjectId)
        case .memory: return (.memory, model.requestedMemorySessionId)
        }
    }

    var body: some Scene {
        WindowGroup { workspace }
            .commands {
                MeekerMenuCommands(model: model)
            }

        WindowGroup("Conversation", id: AppleWindowSceneID.memoryConversation, for: String.self) { $sessionId in
            Group {
                if biometricLock.isLocked {
                    ContentUnavailableView(
                        "Meeker is Locked",
                        systemImage: biometricLock.biometrySymbol,
                        description: Text("Unlock Meeker to view this conversation.")
                    )
                } else if let validId = AppleWindowSceneID.validatedSessionID(sessionId) {
                    MemoryConversationWindowView(model: model, sessionId: validId)
                } else {
                    ContentUnavailableView(
                        "Conversation unavailable",
                        systemImage: "bubble.left"
                    )
                }
            }
            .environment(model)
            .modifier(WorkspaceStyle())
        }
    }

    private func handleHandoff(_ activity: NSUserActivity) {
        if let url = AppleHandoffActivity.resolveURL(
            activityType: activity.activityType,
            userInfo: activity.userInfo
        ) {
            model.handleDeepLink(url)
        }
    }

    @ViewBuilder private var workspace: some View {
        if model.storageUnavailable {
            ContentUnavailableView {
                Label("Can’t open Meeker", systemImage: "externaldrive.badge.exclamationmark")
            } description: {
                Text(
                    model.storageCorrupt
                        ? "Local data on this device could not be read. A backup copy was preserved; you can reset local storage and re-sync from your account."
                        : "Your conversations are unavailable. Unlock your device or check available storage, then try again."
                )
                    .foregroundStyle(Color.primary.opacity(0.78))
                    .frame(maxWidth: 420)
            } actions: {
                VStack(spacing: 12) {
                    Button { model.openWorkspace() } label: {
                        Label("Try again", systemImage: "arrow.clockwise")
                            .font(.headline)
                            .foregroundStyle(MeekerTheme.onAccent)
                    }
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("storage.retry")

                    if model.storageCorrupt {
                        Button(role: .destructive) {
                            model.recoverFromCorruptStorage()
                        } label: {
                            Label("Reset local cache & recover", systemImage: "arrow.counterclockwise")
                                .font(.subheadline.weight(.semibold))
                        }
                        .controlSize(.large)
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("storage.recover")
                    }
                }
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
                    let supportsGlass: Bool = {
                        #if compiler(>=6.2)
                        if #available(iOS 26.0, macCatalyst 26.0, *) { return true }
                        #endif
                        return false
                    }()
                    let surfaceStyle = AppleSurfaceStyle.resolve(
                        reduceTransparency: reduceTransparency,
                        highContrast: colorSchemeContrast == .increased,
                        supportsLiquidGlass: supportsGlass
                    )
                    Button {
                        model.dismissToast()
                    } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "sparkles")
                                .foregroundStyle(surfaceStyle == .highContrastOpaque ? MeekerTheme.warmGold : MeekerTheme.amber)
                            Text(toast)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(surfaceStyle == .highContrastOpaque ? .white : .primary)
                                .multilineTextAlignment(.leading)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .modifier(AdaptiveToastCapsuleChrome(style: surfaceStyle))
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
            .background(
                WindowSceneChromeBridge(title: windowChrome.title, subtitle: windowChrome.subtitle)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            )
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
                MeekerQuickActionRouter.shared.bind { url in
                    model.handleDeepLink(url)
                }
                LiveActivityManager.shared.reconcileOrphanedActivities()
                darwinNotifier.startObserving()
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
            .onReceive(NotificationCenter.default.publisher(for: .meekerExternalStoreDidChange)) { _ in
                model.reloadExternalAppGroupUpdatesIfNeeded()
            }
            .userActivity(activeHandoff.kind.rawValue, isActive: !model.storageUnavailable) { activity in
                let spec = activeHandoff
                activity.title = spec.kind.defaultTitle
                activity.isEligibleForHandoff = true
                activity.isEligibleForSearch = false
                activity.addUserInfoEntries(from: spec.kind.userInfo(targetId: spec.targetId))
            }
            .onContinueUserActivity(AppleHandoffActivity.capture.rawValue) { handleHandoff($0) }
            .onContinueUserActivity(AppleHandoffActivity.today.rawValue) { handleHandoff($0) }
            .onContinueUserActivity(AppleHandoffActivity.project.rawValue) { handleHandoff($0) }
            .onContinueUserActivity(AppleHandoffActivity.memory.rawValue) { handleHandoff($0) }
            .onContinueUserActivity(CSSearchableItemActionType) { activity in
                if let identifier = activity.userInfo?[CSSearchableItemActivityIdentifier] as? String,
                   let url = SpotlightIndexRecord.resolveURL(fromUniqueIdentifier: identifier) {
                    model.handleDeepLink(url)
                }
            }
            .sheet(isPresented: $model.showSettings) {
                SettingsView(model: model)
                    .environment(model)
                    .modifier(WorkspaceStyle())
            }
            .projectWorkspacePresentation(item: $model.deepLinkedResearchItem) { item in
                ResearchReportSheet(item: item) { depth in
                    await model.rerunResearch(item, depth: depth)
                }
                .environment(model)
            }
            .modifier(WorkspaceStyle())
            .overlay {
                if biometricLock.isLocked {
                    ZStack {
                        MeekerTheme.canvas.ignoresSafeArea()
                        VStack(spacing: 18) {
                            Image(systemName: biometricLock.biometrySymbol)
                                .font(.system(size: 46, weight: .medium))
                                .foregroundStyle(MeekerTheme.amber)
                                .accessibilityHidden(true)
                            Text("Meeker is Locked")
                                .font(.title2.bold())
                            Text("Authenticate with \(biometricLock.biometryLabel) to continue.")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .frame(maxWidth: 300)
                            if let error = biometricLock.lastError {
                                Text(error)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                            Button {
                                Task { await biometricLock.authenticate() }
                            } label: {
                                Label("Unlock with \(biometricLock.biometryLabel)", systemImage: biometricLock.biometrySymbol)
                                    .font(.headline)
                                    .foregroundStyle(MeekerTheme.onAccent)
                            }
                            .controlSize(.large)
                            .buttonStyle(.borderedProminent)
                            .disabled(biometricLock.isAuthenticating)
                        }
                        .padding(32)
                    }
                    .transition(.opacity)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    biometricLock.noteBecameActive()
                    model.handleAppBecameActive()
                case .inactive:
                    break
                case .background:
                    biometricLock.noteDidEnterBackground()
                    model.stopLiveSyncStream()
                    model.checkpointActiveDraft()
                @unknown default:
                    break
                }
            }
        }
    }
}

private struct WindowSceneChromeBridge: UIViewRepresentable {
    let title: String
    let subtitle: String

    func makeUIView(context: Context) -> ChromeObserverView {
        ChromeObserverView()
    }

    func updateUIView(_ uiView: ChromeObserverView, context: Context) {
        uiView.apply(title: title, subtitle: subtitle)
    }

    final class ChromeObserverView: UIView {
        private var pendingTitle = ""
        private var pendingSubtitle = ""

        override func didMoveToWindow() {
            super.didMoveToWindow()
            syncScene()
        }

        func apply(title: String, subtitle: String) {
            pendingTitle = title
            pendingSubtitle = subtitle
            syncScene()
        }

        private func syncScene() {
            guard let windowScene = window?.windowScene else { return }
            if windowScene.title != pendingTitle {
                windowScene.title = pendingTitle
            }
            if windowScene.subtitle != pendingSubtitle {
                windowScene.subtitle = pendingSubtitle
            }
        }
    }
}

private struct MeekerMenuCommands: Commands {
    let model: MeekerAppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button(AppleCommandRoute.newCaptureSession.menuTitle) {
                model.handleDeepLink(AppleCommandRoute.newCaptureSession.url)
            }
            .keyboardShortcut("n", modifiers: .command)
        }

        CommandGroup(replacing: .appSettings) {
            Button(AppleCommandRoute.openSettings.menuTitle) {
                model.handleDeepLink(AppleCommandRoute.openSettings.url)
            }
            .keyboardShortcut(",", modifiers: .command)
        }

        CommandMenu("Capture") {
            Button(model.speech.isRecording ? "Stop Dictation" : "Start Dictation") {
                model.handleDeepLink(AppleCommandRoute.toggleVoiceCapture.url)
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])

            Button(AppleCommandRoute.openLiveCompanion.menuTitle) {
                model.handleDeepLink(AppleCommandRoute.openLiveCompanion.url)
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])

            Button(AppleCommandRoute.openMeetingMode.menuTitle) {
                model.handleDeepLink(AppleCommandRoute.openMeetingMode.url)
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])

            Divider()

            Button(AppleCommandRoute.toggleFocusTimer.menuTitle) {
                model.handleDeepLink(AppleCommandRoute.toggleFocusTimer.url)
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(model.activeFocusSession == nil)
        }

        CommandMenu("Navigate") {
            Button(AppleCommandRoute.openCapture.menuTitle) {
                model.handleDeepLink(AppleCommandRoute.openCapture.url)
            }
            .keyboardShortcut("1", modifiers: .command)

            Button(AppleCommandRoute.openToday.menuTitle) {
                model.handleDeepLink(AppleCommandRoute.openToday.url)
            }
            .keyboardShortcut("2", modifiers: .command)

            Button(AppleCommandRoute.openProjects.menuTitle) {
                model.handleDeepLink(AppleCommandRoute.openProjects.url)
            }
            .keyboardShortcut("3", modifiers: .command)

            Button(AppleCommandRoute.openMemory.menuTitle) {
                model.handleDeepLink(AppleCommandRoute.openMemory.url)
            }
            .keyboardShortcut("4", modifiers: .command)

            Divider()

            Button(AppleCommandRoute.searchMemory.menuTitle) {
                model.handleDeepLink(AppleCommandRoute.searchMemory.url)
            }
            .keyboardShortcut("f", modifiers: .command)
        }
    }
}

private struct AdaptiveToastCapsuleChrome: ViewModifier {
    let style: AppleSurfaceStyle

    func body(content: Content) -> some View {
        switch style {
        case .liquidGlass:
            #if compiler(>=6.2)
            if #available(iOS 26.0, macCatalyst 26.0, *) {
                content
                    .glassEffect(.regular, in: .capsule)
            } else {
                content
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
            }
            #else
            content
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
            #endif
        case .translucentMaterial:
            content
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.75))
        case .highContrastOpaque:
            content
                .background(Color(red: 0.14, green: 0.13, blue: 0.12).opacity(0.96), in: Capsule())
        }
    }
}
