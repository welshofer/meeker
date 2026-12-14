import MeekerCore
import SwiftUI

@main
struct MeekerApp: App {
    @State private var model = MeekerAppModel()
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .bottom) {
                TabView(selection: $model.selectedTab) {
                    CaptureView(model: model)
                        .tabItem { Label("Capture", systemImage: "mic.fill") }
                        .tag(AppTab.capture)

                    TodayInboxView(model: model)
                        .tabItem { Label("Today", systemImage: "checklist") }
                        .badge(model.pendingCount)
                        .tag(AppTab.today)

                    MemoryView(model: model)
                        .tabItem { Label("Memory", systemImage: "brain.head.profile") }
                        .tag(AppTab.memory)

                    SettingsView(model: model)
                        .tabItem { Label("Settings", systemImage: "slider.horizontal.3") }
                        .tag(AppTab.settings)
                }
                .tint(MeekerTheme.amber)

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
                    .padding(.bottom, 64)
                    .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                    .accessibilityLabel(toast)
                    .accessibilityHint("Tap to dismiss notification")
                }
            }
            .environment(model)
            .observeDuoHingePosture()
            .animation(reduceMotion ? nil : .snappy, value: model.toastMessage)
            .task {
                MeekerNotificationManager.shared.configure { url in
                    model.handleDeepLink(url)
                }
                #if DEBUG
                let args = ProcessInfo.processInfo.arguments
                if let idx = args.firstIndex(of: "--open-url"), idx + 1 < args.count,
                   let launchURL = URL(string: args[idx + 1]) {
                    model.handleDeepLink(launchURL)
                }
                #endif
                await model.checkCloudHealthAndSync()
            }
            .onOpenURL { url in
                model.handleDeepLink(url)
            }
            .sheet(item: $model.deepLinkedResearchItem) { item in
                ResearchReportSheet(item: item) { depth in
                    await model.rerunResearch(item, depth: depth)
                }
                .environment(model)
            }
            .onChange(of: scenePhase) { _, phase in
                switch phase {
                case .active:
                    model.handleAppBecameActive()
                case .inactive, .background:
                    model.checkpointActiveDraft()
                @unknown default:
                    break
                }
            }
        }
    }
}
