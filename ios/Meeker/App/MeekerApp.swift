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
    static let identifier = MorningBriefingRefreshPolicy.taskIdentifier

    static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: nil) { task in
            guard let refreshTask = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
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
        req.earliestBeginDate = Date(timeIntervalSinceNow: MorningBriefingRefreshPolicy.refreshInterval)
        try? BGTaskScheduler.shared.submit(req)
    }

    static func cancel() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: identifier)
    }

    static func syncSchedule(enabled: Bool) {
        if enabled {
            scheduleNext()
        } else {
            cancel()
        }
    }
}
#else
private enum MorningBriefingBackgroundTask {
    static let identifier = MorningBriefingRefreshPolicy.taskIdentifier
    static func register() {}
    static func scheduleNext() {}
    static func cancel() {}
    static func syncSchedule(enabled: Bool) {}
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
                     UIScene.willEnterForegroundNotification, UIScene.didActivateNotification,
                     UIScene.didDisconnectNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(updatePreview(_:)), name: name, object: nil)
        }
        BiometricLockManager.shared.setLockStateObserver { locked in
            BiometricLockWindowCoordinator.shared.sync(isLocked: locked)
        }
        MeekerNotificationManager.shared.registerCategories()
        MorningBriefingBackgroundTask.register()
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
        // Quick Action shortcutItem dispatch is handled solely in
        // MeekerQuickActionSceneDelegate.scene(_:willConnectTo:options:) so
        // creating a scene never fires the same Home Screen Quick Action twice.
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
        if notification.name == UIScene.didDisconnectNotification {
            BiometricLockWindowCoordinator.shared.removeScene(scene)
        } else if notification.name == UIScene.didEnterBackgroundNotification {
            let anyForeground = UIApplication.shared.connectedScenes.contains {
                $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
            }
            if !anyForeground {
                BiometricLockManager.shared.noteDidEnterBackground()
            }
        } else if notification.name == UIScene.willEnterForegroundNotification {
            BiometricLockManager.shared.noteWillEnterForeground()
            if BiometricLockManager.shared.isLocked {
                BiometricLockWindowCoordinator.shared.sync(isLocked: true)
            }
        } else if notification.name == UIScene.didActivateNotification {
            BiometricLockManager.shared.noteBecameActive()
            BiometricLockWindowCoordinator.shared.sync(isLocked: BiometricLockManager.shared.isLocked)
        }
        let leaving = notification.name == UIScene.willDeactivateNotification
            || notification.name == UIScene.didEnterBackgroundNotification
        let hidePreference = UserDefaults.standard.object(forKey: Self.switcherKey) as? Bool ?? true
        let hide = leaving && BiometricLockPolicy.shouldHideInAppSwitcher(
            biometricLockEnabled: BiometricLockManager.shared.isEnabled,
            hideInAppSwitcherPreference: hidePreference
        )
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

    nonisolated static func syncMorningBriefingBackgroundRefresh(enabled: Bool) {
        MorningBriefingBackgroundTask.syncSchedule(enabled: enabled)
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

private struct BiometricLockShieldView: View {
    let biometricLock: BiometricLockManager

    var body: some View {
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
                .accessibilityIdentifier("biometricLock.unlock")
            }
            .padding(32)
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityIdentifier("biometricLock.shield")
    }
}

/// Covers every connected `UIWindowScene` above presented sheets and full-screen covers
/// whenever `BiometricLockManager.shared.isLocked` is true.
@MainActor
private final class BiometricLockWindowCoordinator {
    static let shared = BiometricLockWindowCoordinator()

    #if !targetEnvironment(macCatalyst)
    private var lockWindows: [ObjectIdentifier: UIWindow] = [:]
    #else
    private final class CatalystLockContainerView: UIView {
        override var canBecomeFirstResponder: Bool { true }
    }
    @MainActor
    private final class WeakHiddenView {
        weak var view: UIView?
        let wasHidden: Bool
        init(_ view: UIView) {
            self.view = view
            self.wasHidden = view.isHidden
        }
    }
    @MainActor
    private final class CatalystOverlayEntry {
        let container: CatalystLockContainerView
        let controller: UIHostingController<BiometricLockShieldView>
        var hiddenSiblings: [ObjectIdentifier: WeakHiddenView] = [:]

        init(controller: UIHostingController<BiometricLockShieldView>) {
            self.controller = controller
            let container = CatalystLockContainerView(frame: .zero)
            container.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            container.isUserInteractionEnabled = true
            container.accessibilityViewIsModal = true
            controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            controller.view.frame = container.bounds
            container.addSubview(controller.view)
            self.container = container
        }

        func hideSiblings(in window: UIWindow) {
            for subview in window.subviews where subview !== container && !(subview is SwitcherCover) {
                let id = ObjectIdentifier(subview)
                if hiddenSiblings[id] == nil {
                    hiddenSiblings[id] = WeakHiddenView(subview)
                }
                subview.isHidden = true
            }
        }

        func restoreSiblings() {
            for record in hiddenSiblings.values {
                record.view?.isHidden = record.wasHidden
            }
            hiddenSiblings.removeAll()
        }
    }
    private var catalystOverlays: [ObjectIdentifier: CatalystOverlayEntry] = [:]
    #endif

    func sync(isLocked: Bool) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        #if !targetEnvironment(macCatalyst)
        if isLocked {
            let activeIds = Set(scenes.map(ObjectIdentifier.init))
            for (sceneId, window) in lockWindows where !activeIds.contains(sceneId) {
                window.isHidden = true
                window.rootViewController = nil
                window.windowScene = nil
                lockWindows.removeValue(forKey: sceneId)
            }
            for scene in scenes {
                let sceneId = ObjectIdentifier(scene)
                let lockWindow: UIWindow
                if let existing = lockWindows[sceneId] {
                    lockWindow = existing
                } else {
                    let window = UIWindow(windowScene: scene)
                    window.windowLevel = UIWindow.Level.normal + 10
                    window.backgroundColor = .clear
                    window.accessibilityViewIsModal = true
                    let host = UIHostingController(rootView: BiometricLockShieldView(biometricLock: BiometricLockManager.shared))
                    host.view.backgroundColor = .clear
                    window.rootViewController = host
                    lockWindows[sceneId] = window
                    lockWindow = window
                }
                for existingWindow in scene.windows where existingWindow !== lockWindow && existingWindow.windowLevel == .normal {
                    existingWindow.endEditing(true)
                }
                lockWindow.frame = scene.coordinateSpace.bounds
                if lockWindow.isHidden || !lockWindow.isKeyWindow {
                    lockWindow.makeKeyAndVisible()
                }
            }
        } else {
            for (_, window) in lockWindows {
                let scene = window.windowScene
                window.isHidden = true
                window.rootViewController = nil
                window.windowScene = nil
                if let primary = scene?.windows.first(where: { $0 !== window && $0.windowLevel == .normal && !$0.isHidden }) {
                    primary.makeKey()
                }
            }
            lockWindows.removeAll()
        }
        #else
        if isLocked {
            var activeWindowIds: Set<ObjectIdentifier> = []
            for scene in scenes {
                for window in scene.windows where window.windowLevel == .normal {
                    let winId = ObjectIdentifier(window)
                    activeWindowIds.insert(winId)
                    let entry: CatalystOverlayEntry
                    if let existing = catalystOverlays[winId] {
                        entry = existing
                    } else {
                        let host = UIHostingController(rootView: BiometricLockShieldView(biometricLock: BiometricLockManager.shared))
                        entry = CatalystOverlayEntry(controller: host)
                        catalystOverlays[winId] = entry
                    }
                    window.endEditing(true)
                    if entry.container.superview !== window {
                        window.addSubview(entry.container)
                    }
                    entry.container.frame = window.bounds
                    entry.controller.view.frame = entry.container.bounds
                    entry.hideSiblings(in: window)
                    window.bringSubviewToFront(entry.container)
                    entry.container.becomeFirstResponder()
                }
            }
            for (winId, entry) in catalystOverlays where !activeWindowIds.contains(winId) {
                entry.restoreSiblings()
                entry.container.removeFromSuperview()
                catalystOverlays.removeValue(forKey: winId)
            }
        } else {
            for (_, entry) in catalystOverlays {
                entry.restoreSiblings()
                entry.container.removeFromSuperview()
            }
            catalystOverlays.removeAll()
        }
        #endif
    }

    func removeScene(_ scene: UIWindowScene) {
        #if !targetEnvironment(macCatalyst)
        let sceneId = ObjectIdentifier(scene)
        if let window = lockWindows.removeValue(forKey: sceneId) {
            window.isHidden = true
            window.rootViewController = nil
            window.windowScene = nil
        }
        #else
        for window in scene.windows {
            let winId = ObjectIdentifier(window)
            if let entry = catalystOverlays.removeValue(forKey: winId) {
                entry.restoreSiblings()
                entry.container.removeFromSuperview()
            }
        }
        #endif
    }
}

@main
struct MeekerApp: App {
    @UIApplicationDelegateAdaptor(MeekerAppDelegate.self) private var appDelegate
    @State private var model = MeekerAppModel()
    @State private var darwinNotifier = AppleDarwinNotifier()
    @State private var biometricLock = BiometricLockManager.shared
    @State private var hasStartedUnlockedSession = false
    @State private var quickSwitcherPresenter: QuickSwitcherPresenter?
    @State private var pendingQuickSwitcherPlan = PendingModalTransition<QuickSwitcherPresentationPlan>()
    @State private var pendingSettingsDismissFollowUp = PendingModalTransition<QuickSwitcherDestination>()
    @State private var pendingProjectDismissFollowUp = PendingModalTransition<QuickSwitcherDestination>()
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
        var openTasks = 0
        var pending = 0
        for item in model.actionItems {
            if item.status == .pending {
                pending += 1
            } else if item.kind == .task && item.status == .created {
                openTasks += 1
            }
        }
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
                MeekerMenuCommands(model: model, biometricLock: biometricLock)
            }

        WindowGroup("Conversation", id: AppleWindowSceneID.memoryConversation, for: String.self) { $sessionId in
            let validId = AppleWindowSceneID.validatedSessionID(sessionId)
            let chromeTitle: String = {
                if biometricLock.isLocked { return "Meeker — Locked" }
                guard let validId,
                      let title = model.sessions.first(where: { $0.id == validId })?.title
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                      !title.isEmpty else {
                    return "Conversation"
                }
                return title
            }()
            let chromeSubtitle = biometricLock.isLocked ? "" : "Meeker"
            Group {
                if biometricLock.isLocked {
                    BiometricLockShieldView(biometricLock: biometricLock)
                        .transition(.opacity)
                } else if let validId {
                    MemoryConversationWindowView(model: model, sessionId: validId)
                } else {
                    ContentUnavailableView(
                        "Conversation unavailable",
                        systemImage: "bubble.left"
                    )
                }
            }
            .background {
                WindowSceneChromeBridge(title: chromeTitle, subtitle: chromeSubtitle)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .environment(model)
            .modifier(WorkspaceStyle())
        }
    }

    private func routeDeepLink(_ url: URL) {
        biometricLock.dispatchOrQueueDeepLink(url) { allowedURL in
            model.handleDeepLink(allowedURL)
        }
    }

    private func handleHandoff(_ activity: NSUserActivity) {
        if let url = AppleHandoffActivity.resolveURL(
            activityType: activity.activityType,
            userInfo: activity.userInfo
        ) {
            routeDeepLink(url)
        }
    }

    private func quickSwitcherBinding(for presenter: QuickSwitcherPresenter) -> Binding<Bool> {
        Binding(
            get: { quickSwitcherPresenter == presenter },
            set: { isPresented in
                if !isPresented, quickSwitcherPresenter == presenter {
                    quickSwitcherPresenter = nil
                    model.showQuickSwitcher = false
                }
            }
        )
    }

    @ViewBuilder
    private func quickSwitcherContent(presenter: QuickSwitcherPresenter) -> some View {
        QuickSwitcherSheet(
            model: model,
            presenter: presenter,
            onSelectPlan: { plan in
                if plan == .dismissOnly {
                    pendingQuickSwitcherPlan.cancel()
                } else {
                    pendingQuickSwitcherPlan.schedule(plan)
                }
            },
            onCancelPending: {
                pendingQuickSwitcherPlan.cancel()
            }
        )
        .environment(model)
        .modifier(WorkspaceStyle())
    }

    private func handleQuickSwitcherDismiss(from presenter: QuickSwitcherPresenter) {
        if quickSwitcherPresenter == presenter {
            quickSwitcherPresenter = nil
            model.showQuickSwitcher = false
        }
        guard let plan = pendingQuickSwitcherPlan.consume() else { return }
        switch plan {
        case .dismissOnly:
            break
        case .deferUntilDismiss(let destination):
            executeQuickSwitcherDestination(destination)
        case .dismissPresenterThenRun(let destination):
            switch presenter {
            case .root:
                executeQuickSwitcherDestination(destination)
            case .settings:
                if model.showSettings {
                    pendingSettingsDismissFollowUp.schedule(destination)
                    model.showSettings = false
                } else if model.deepLinkedResearchItem == nil {
                    executeQuickSwitcherDestination(destination)
                }
            case .project:
                if model.deepLinkedResearchItem != nil {
                    pendingProjectDismissFollowUp.schedule(destination)
                    model.deepLinkedResearchItem = nil
                } else if !model.showSettings {
                    executeQuickSwitcherDestination(destination)
                }
            }
        }
    }

    private func handleSettingsDismiss() {
        if quickSwitcherPresenter == .settings {
            quickSwitcherPresenter = nil
            model.showQuickSwitcher = false
            pendingQuickSwitcherPlan.cancel()
        }
        guard let destination = pendingSettingsDismissFollowUp.consume() else { return }
        executeQuickSwitcherDestination(destination)
    }

    private func handleProjectDismiss() {
        if case .project = quickSwitcherPresenter {
            quickSwitcherPresenter = nil
            model.showQuickSwitcher = false
            pendingQuickSwitcherPlan.cancel()
        }
        guard let destination = pendingProjectDismissFollowUp.consume() else { return }
        executeQuickSwitcherDestination(destination)
    }

    private func cancelAllPendingQuickSwitcherTransitions() {
        pendingQuickSwitcherPlan.cancel()
        pendingSettingsDismissFollowUp.cancel()
        pendingProjectDismissFollowUp.cancel()
        quickSwitcherPresenter = nil
        model.showQuickSwitcher = false
    }

    private func executeQuickSwitcherDestination(_ destination: QuickSwitcherDestination) {
        switch destination {
        case .command(let route):
            model.handleDeepLink(route.url)
        case .syncNow:
            Task { await model.checkCloudHealthAndSync() }
        case .project(let itemId, let openArtifactsTab):
            if let item = model.actionItems.first(where: { $0.id == itemId }) {
                model.openProject(item, initialLaunch: openArtifactsTab ? .tab(.artifacts) : .defaultTab)
            }
        case .session(let sessionId):
            if let url = AppleCommandRoute.memorySessionURL(id: sessionId) {
                model.handleDeepLink(url)
            }
        }
    }

    @ViewBuilder private var workspace: some View {
        Group {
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
                biometricLock.bindDeepLinkDispatcher { url in
                    model.handleDeepLink(url)
                }
                BiometricLockWindowCoordinator.shared.sync(isLocked: biometricLock.isLocked)
                MeekerNotificationManager.shared.configure(
                    onDeepLink: { url in
                        routeDeepLink(url)
                    },
                    onDeviceTokenUpdated: { tokenHex in
                        Task { await model.syncPushDeviceRegistration(apnsToken: tokenHex) }
                    }
                )
                MeekerQuickActionRouter.shared.bind { url in
                    routeDeepLink(url)
                }
                LiveActivityManager.shared.reconcileOrphanedActivities()
                darwinNotifier.startObserving()
                #if DEBUG
                let args = ProcessInfo.processInfo.arguments
                if let idx = args.firstIndex(of: "--open-url"), idx + 1 < args.count,
                   let launchURL = URL(string: args[idx + 1]) {
                    routeDeepLink(launchURL)
                }
                #endif
            }
            .task(id: biometricLock.isLocked) {
                guard !biometricLock.isLocked else { return }
                if !hasStartedUnlockedSession {
                    hasStartedUnlockedSession = true
                    await MeekerNotificationManager.shared.registerForRemoteNotificationsIfAuthorized()
                    model.syncMorningBriefingLocally()
                    await model.checkCloudHealthAndSync()
                    model.resolveProjectLink()
                    model.startLiveSyncStream()
                } else {
                    model.handleAppBecameActive()
                }
            }
            .onOpenURL { url in
                routeDeepLink(url)
            }
            .onReceive(NotificationCenter.default.publisher(for: .meekerExternalStoreDidChange)) { _ in
                model.reloadExternalAppGroupUpdatesIfNeeded()
            }
            .userActivity(activeHandoff.kind.rawValue, isActive: !model.storageUnavailable && !biometricLock.isLocked) { activity in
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
                    routeDeepLink(url)
                }
            }
            .sheet(isPresented: $model.showSettings, onDismiss: handleSettingsDismiss) {
                SettingsView(model: model)
                    .environment(model)
                    .modifier(WorkspaceStyle())
                    .sheet(
                        isPresented: quickSwitcherBinding(for: .settings),
                        onDismiss: { handleQuickSwitcherDismiss(from: .settings) }
                    ) {
                        quickSwitcherContent(presenter: .settings)
                    }
            }
            .sheet(
                isPresented: quickSwitcherBinding(for: .root),
                onDismiss: { handleQuickSwitcherDismiss(from: .root) }
            ) {
                quickSwitcherContent(presenter: .root)
            }
            .projectWorkspacePresentation(
                item: $model.deepLinkedResearchItem,
                onDismiss: handleProjectDismiss
            ) { item in
                let projectPresenter = QuickSwitcherPresenter.project(itemId: item.id)
                ResearchReportSheet(item: item, initialLaunch: model.deepLinkedResearchLaunch) { depth in
                    await model.rerunResearch(item, depth: depth)
                }
                .environment(model)
                .sheet(
                    isPresented: quickSwitcherBinding(for: projectPresenter),
                    onDismiss: { handleQuickSwitcherDismiss(from: projectPresenter) }
                ) {
                    quickSwitcherContent(presenter: projectPresenter)
                }
            }
            .modifier(WorkspaceStyle())
            .onChange(of: model.showQuickSwitcher, initial: true) { _, isShown in
                if isShown {
                    if quickSwitcherPresenter == nil {
                        pendingQuickSwitcherPlan.cancel()
                        quickSwitcherPresenter = QuickSwitcherPresenter.active(
                            showingSettings: model.showSettings,
                            presentedProjectId: model.deepLinkedResearchItem?.id
                        )
                    }
                } else {
                    quickSwitcherPresenter = nil
                }
            }
            .onChange(of: model.showSettings) { _, isShowing in
                if !isShowing, quickSwitcherPresenter == .settings {
                    pendingQuickSwitcherPlan.cancel()
                    quickSwitcherPresenter = nil
                    model.showQuickSwitcher = false
                }
            }
            .onChange(of: model.deepLinkedResearchItem?.id) { _, projectId in
                if case .project(let ownerId) = quickSwitcherPresenter, ownerId != projectId {
                    pendingQuickSwitcherPlan.cancel()
                    quickSwitcherPresenter = nil
                    model.showQuickSwitcher = false
                }
            }
            .onChange(of: model.accountBoundaryToken) { _, _ in
                cancelAllPendingQuickSwitcherTransitions()
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    biometricLock.noteBecameActive()
                    BiometricLockWindowCoordinator.shared.sync(isLocked: biometricLock.isLocked)
                    if !biometricLock.isLocked && hasStartedUnlockedSession {
                        model.handleAppBecameActive()
                    }
                case .inactive:
                    break
                case .background:
                    model.checkpointActiveDraft()
                    let anyForeground = UIApplication.shared.connectedScenes.contains {
                        $0.activationState == .foregroundActive || $0.activationState == .foregroundInactive
                    }
                    if !anyForeground {
                        biometricLock.noteDidEnterBackground()
                        model.stopLiveSyncStream()
                    }
                @unknown default:
                    break
                }
            }
        }
        }
        .overlay {
            if biometricLock.isLocked {
                BiometricLockShieldView(biometricLock: biometricLock)
                    .transition(.opacity)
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
    let biometricLock: BiometricLockManager

    private func trigger(_ route: AppleCommandRoute) {
        guard biometricLock.shouldAllowCommands else { return }
        biometricLock.dispatchOrQueueDeepLink(route.url) { allowedURL in
            model.handleDeepLink(allowedURL)
        }
    }

    var body: some Commands {
        let locked = !biometricLock.shouldAllowCommands

        CommandGroup(replacing: .newItem) {
            Button(AppleCommandRoute.newCaptureSession.menuTitle) {
                trigger(.newCaptureSession)
            }
            .keyboardShortcut("n", modifiers: .command)
            .disabled(locked)
        }

        CommandGroup(replacing: .appSettings) {
            Button(AppleCommandRoute.openSettings.menuTitle) {
                trigger(.openSettings)
            }
            .keyboardShortcut(",", modifiers: .command)
            .disabled(locked)
        }

        CommandMenu("Capture") {
            Button(model.speech.isRecording ? "Stop Dictation" : "Start Dictation") {
                trigger(.toggleVoiceCapture)
            }
            .keyboardShortcut("r", modifiers: [.command, .shift])
            .disabled(locked)

            Button(AppleCommandRoute.openLiveCompanion.menuTitle) {
                trigger(.openLiveCompanion)
            }
            .keyboardShortcut("l", modifiers: [.command, .shift])
            .disabled(locked)

            Button(AppleCommandRoute.openMeetingMode.menuTitle) {
                trigger(.openMeetingMode)
            }
            .keyboardShortcut("m", modifiers: [.command, .shift])
            .disabled(locked)

            Divider()

            Button(AppleCommandRoute.toggleFocusTimer.menuTitle) {
                trigger(.toggleFocusTimer)
            }
            .keyboardShortcut("f", modifiers: [.command, .shift])
            .disabled(locked || model.activeFocusSession == nil)
        }

        CommandMenu("Navigate") {
            Button(AppleCommandRoute.openCapture.menuTitle) {
                trigger(.openCapture)
            }
            .keyboardShortcut("1", modifiers: .command)
            .disabled(locked)

            Button(AppleCommandRoute.openToday.menuTitle) {
                trigger(.openToday)
            }
            .keyboardShortcut("2", modifiers: .command)
            .disabled(locked)

            Button(AppleCommandRoute.openProjects.menuTitle) {
                trigger(.openProjects)
            }
            .keyboardShortcut("3", modifiers: .command)
            .disabled(locked)

            Button(AppleCommandRoute.openMemory.menuTitle) {
                trigger(.openMemory)
            }
            .keyboardShortcut("4", modifiers: .command)
            .disabled(locked)

            Divider()

            Button(AppleCommandRoute.openQuickSwitcher.menuTitle) {
                trigger(.openQuickSwitcher)
            }
            .keyboardShortcut("k", modifiers: .command)
            .disabled(locked)

            Button(AppleCommandRoute.searchMemory.menuTitle) {
                trigger(.searchMemory)
            }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(locked)
        }
    }
}

/// ⌘K Global Quick Switcher / Command Palette for instant keyboard navigation across
/// Projects, Studio artifacts, Capture sessions, and quick actions.
private struct QuickSwitcherSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    let model: MeekerAppModel
    let presenter: QuickSwitcherPresenter
    let onSelectPlan: (QuickSwitcherPresentationPlan) -> Void
    let onCancelPending: () -> Void

    @State private var query = ""
    @State private var selectedIndex = 0
    @FocusState private var searchFocused: Bool

    private var results: [QuickSwitcherItem] {
        QuickSwitcherEngine.search(
            query: query,
            actionItems: model.actionItems,
            reportsById: model.whitePaperReports,
            sessions: model.sessions,
            hasActiveFocus: model.activeFocusSession != nil,
            limit: 24
        )
    }

    var body: some View {
        let items = results
        let activeIndex = QuickSwitcherEngine.clampedIndex(selectedIndex, count: items.count)
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(MeekerTheme.amber)
                TextField("Jump to project, studio artifact, or command…", text: $query)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .focused($searchFocused)
                    .onSubmit {
                        activateSelected(in: items)
                    }
                    .accessibilityIdentifier("quickSwitcher.search")
                if !query.isEmpty {
                    Button {
                        query = ""
                        selectedIndex = 0
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
                Button("Esc") {
                    onCancelPending()
                    dismiss()
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(MeekerTheme.field, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 14)

            Divider()

            if items.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "sparkle.magnifyingglass")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("No matches for “\(query)”")
                        .font(.subheadline.weight(.semibold))
                    Text("Try a project title, “slides”, “exam”, “study deck”, or a command like “live”.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(28)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(items.enumerated()), id: \.element.id) { idx, entry in
                                let isSelected = idx == activeIndex
                                Button {
                                    activate(entry)
                                } label: {
                                    HStack(spacing: 12) {
                                        Image(systemName: entry.iconName)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(isSelected ? MeekerTheme.amber : .secondary)
                                            .frame(width: 28, height: 28)
                                            .background(
                                                (isSelected ? MeekerTheme.amber.opacity(0.16) : MeekerTheme.field),
                                                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            )

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.title)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                                .lineLimit(1)
                                            Text(entry.subtitle)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }

                                        Spacer(minLength: 8)

                                        if let badge = entry.badge {
                                            Text(badge)
                                                .font(.caption2.weight(.semibold))
                                                .padding(.horizontal, 8)
                                                .padding(.vertical, 3)
                                                .background(MeekerTheme.amber.opacity(0.14), in: Capsule())
                                                .foregroundStyle(MeekerTheme.amber)
                                        }

                                        if let hint = entry.shortcutHint {
                                            Text(hint)
                                                .font(.caption2.monospaced().weight(.semibold))
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 3)
                                                .background(MeekerTheme.field, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                                                .foregroundStyle(.secondary)
                                        } else {
                                            Text(entry.category.sectionTitle)
                                                .font(.caption2)
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(
                                        isSelected ? MeekerTheme.amber.opacity(0.10) : Color.clear,
                                        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .id(entry.id)
                            }
                        }
                        .padding(10)
                    }
                    .onChange(of: selectedIndex) { _, newIdx in
                        guard !items.isEmpty else { return }
                        let clamped = QuickSwitcherEngine.clampedIndex(newIdx, count: items.count)
                        proxy.scrollTo(items[clamped].id, anchor: .center)
                    }
                }
            }

            Divider()

            HStack(spacing: 14) {
                Label("↑↓ Navigate", systemImage: "arrow.up.arrow.down")
                Label("⏎ Open", systemImage: "return")
                Spacer()
                Text("⌘K")
                    .font(.caption2.monospaced().weight(.semibold))
            }
            .font(.caption2)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        .modifier(QuickSwitcherFrameModifier(isCompactWidth: horizontalSizeClass == .compact))
        .background {
            Group {
                Button("Move Down") {
                    guard !items.isEmpty else { return }
                    selectedIndex = QuickSwitcherEngine.steppedIndex(
                        current: selectedIndex,
                        delta: 1,
                        count: items.count
                    )
                }
                .keyboardShortcut(.downArrow, modifiers: [])

                Button("Move Up") {
                    guard !items.isEmpty else { return }
                    selectedIndex = QuickSwitcherEngine.steppedIndex(
                        current: selectedIndex,
                        delta: -1,
                        count: items.count
                    )
                }
                .keyboardShortcut(.upArrow, modifiers: [])
            }
            .frame(width: 0, height: 0)
            .opacity(0.001)
            .accessibilityHidden(true)
        }
        .onChange(of: query) { _, _ in
            selectedIndex = 0
        }
        .onChange(of: items.count) { _, newCount in
            let clamped = QuickSwitcherEngine.clampedIndex(selectedIndex, count: newCount)
            if selectedIndex != clamped {
                selectedIndex = clamped
            }
        }
        .onChange(of: model.accountBoundaryToken) { _, _ in
            onCancelPending()
            dismiss()
        }
        .onAppear {
            searchFocused = true
        }
    }

    private func activateSelected(in items: [QuickSwitcherItem]) {
        guard !items.isEmpty else { return }
        let clamped = QuickSwitcherEngine.clampedIndex(selectedIndex, count: items.count)
        activate(items[clamped])
    }

    private func activate(_ entry: QuickSwitcherItem) {
        MeekerHaptics.lightTap()
        let plan = QuickSwitcherPresentationPlan.resolve(
            destination: entry.destination,
            activePresenter: presenter
        )
        onSelectPlan(plan)
        dismiss()
    }
}

private struct QuickSwitcherFrameModifier: ViewModifier {
    let isCompactWidth: Bool

    func body(content: Content) -> some View {
        if isCompactWidth {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            content
                .frame(minWidth: 460, idealWidth: 580, minHeight: 380, idealHeight: 460)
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
