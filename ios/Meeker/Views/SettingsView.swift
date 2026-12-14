import AVFoundation
import EventKit
import MeekerCore
import Speech
import SwiftUI
import UIKit
@preconcurrency import UserNotifications

struct SettingsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var model: MeekerAppModel
    @State private var showTelemetrySheet = false
    @State private var testingConnection = false
    @State private var flushingQueue = false
    @State private var diagnosticsRefreshTick = 0
    @State private var cachedPDFCount = 0
    @State private var showAdvancedBackend = false
    @State private var showWidgetGuide = false
    @State private var notificationStatus: PermissionBadgeState = .notAsked

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Image(systemName: model.cloudReachable ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                            .foregroundStyle(model.cloudReachable ? MeekerTheme.sage : MeekerTheme.amber)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(model.cloudReachable ? "Connected to Meeker Cloud" : "Local Offline Sandbox")
                                .font(.subheadline.weight(.semibold))
                            if let cfg = model.cloudConfig {
                                Text("\(cfg.model) · \(cfg.store.capitalized)\(cfg.agentEngineId != nil ? " · Memory Bank" : "")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("Deploy cloud/ to Google Cloud Run and paste its URL below.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if let ms = model.lastHealthLatencyMs, model.cloudReachable {
                            PillBadge("\(ms) ms", systemImage: "bolt.fill", color: ms < 800 ? MeekerTheme.sage : MeekerTheme.amber)
                        }
                    }

                    if !model.cloudReachable {
                        cloudURLTextField
                    } else {
                        DisclosureGroup("Advanced Backend URL", isExpanded: $showAdvancedBackend) {
                            cloudURLTextField
                        }
                        .font(.subheadline)
                    }

                    Button {
                        testingConnection = true
                        Task {
                            await model.checkCloudHealthAndSync()
                            testingConnection = false
                            model.showToast(model.cloudReachable ? "Connected to Meeker Cloud!" : "Could not reach server — using offline mode.")
                        }
                    } label: {
                        HStack {
                            Text("Test & Sync Cloud Connection")
                            Spacer()
                            if testingConnection { ProgressView() }
                        }
                    }
                } header: {
                    Text("Google Cloud Run Backend")
                }

                Section {
                    if model.cloudSettings.isGoogleConnected {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.cloudSettings.userDisplayName ?? "Google Account")
                                    .font(.subheadline.weight(.semibold))
                                if let email = model.cloudSettings.userEmail {
                                    Text(email).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                            PillBadge("Online", color: MeekerTheme.sage)
                        }
                        Button("Disconnect Google Account", role: .destructive) {
                            model.signOutGoogle()
                        }
                    } else {
                        TextField("Google iOS OAuth Client ID", text: Binding(
                            get: { model.cloudSettings.googleIosClientId },
                            set: { val in
                                model.cloudSettings.googleIosClientId = val
                                SharedStore.shared.mutate { $0.cloudSettings.googleIosClientId = val }
                            }
                        ))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                        TextField("Firebase Web API Key (optional)", text: Binding(
                            get: { model.cloudSettings.firebaseWebApiKey },
                            set: { val in
                                model.cloudSettings.firebaseWebApiKey = val
                                SharedStore.shared.mutate { $0.cloudSettings.firebaseWebApiKey = val }
                            }
                        ))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                        Button {
                            Task { await model.signInWithGoogle() }
                        } label: {
                            Label("Sign in with Google Workspace", systemImage: "person.crop.circle.badge.checkmark")
                        }
                    }
                } header: {
                    Text("Firebase & Google Workspace")
                } footer: {
                    Text("Authorizes Google Calendar, Google Tasks, and Google Drive (drive.file scope). Without signing in, Meeker works in Sandbox mode.")
                }

                Section {
                    Picker("Autonomy Mode", selection: Binding(
                        get: { model.preferences.autonomyMode },
                        set: { mode in model.updatePreferences { $0.autonomyMode = mode } }
                    )) {
                        ForEach(AutonomyMode.allCases) { mode in
                            Text(mode.displayName).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(model.preferences.autonomyMode.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if model.preferences.autonomyMode == .auto {
                        Toggle("Auto-act on uncertain items", isOn: Binding(
                            get: { model.preferences.allowUncertain },
                            set: { val in model.updatePreferences { $0.allowUncertain = val } }
                        ))
                    }

                    Toggle("Sync to Apple Calendar", isOn: Binding(
                        get: { model.preferences.syncAppleCalendar },
                        set: { val in model.updatePreferences { $0.syncAppleCalendar = val } }
                    ))

                    Toggle("Sync to Apple Reminders", isOn: Binding(
                        get: { model.preferences.syncAppleReminders },
                        set: { val in
                            model.updatePreferences { $0.syncAppleReminders = val }
                            if val {
                                Task { await model.refreshAppleReminders(promptIfNeeded: true) }
                            }
                        }
                    ))

                    if model.preferences.syncAppleReminders {
                        if model.appleRemindersAuthorized {
                            Picker("Default Reminders List", selection: Binding(
                                get: { model.preferences.appleRemindersDefaultListId ?? "" },
                                set: { newId in
                                    model.updatePreferences {
                                        $0.appleRemindersDefaultListId = newId.isEmpty ? nil : newId
                                    }
                                }
                            )) {
                                let sysDefault = model.appleReminderLists.first(where: { $0.isDefault })?.title
                                Text(sysDefault.map { "System Default (\($0))" } ?? "System Default").tag("")
                                ForEach(model.appleReminderLists) { list in
                                    Text("\(list.title) (\(list.openCount))").tag(list.id)
                                }
                            }

                            Toggle(isOn: Binding(
                                get: { model.preferences.showAppleRemindersInToday },
                                set: { val in model.updatePreferences { $0.showAppleRemindersInToday = val } }
                            )) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Show Apple Reminders in Today")
                                    Text("Shows Today's reminders by default; switch lists anytime or ask Meeker Live about any list")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            if !model.appleReminderLists.contains(where: { $0.title.caseInsensitiveCompare("Meeker") == .orderedSame }) {
                                Button {
                                    Task { await model.createMeekerReminderList() }
                                } label: {
                                    Label("Create \"Meeker\" List in Apple Reminders", systemImage: "folder.badge.plus")
                                        .font(.subheadline)
                                }
                            }
                        } else {
                            Button {
                                Task {
                                    await model.requestAppleRemindersAccess()
                                    refreshDiagnostics()
                                }
                            } label: {
                                Label("Grant Apple Reminders Access", systemImage: "checklist")
                                    .foregroundStyle(MeekerTheme.amber)
                            }
                        }
                    }

                    Toggle("Haptic Feedback", isOn: Binding(
                        get: { model.preferences.enableHaptics },
                        set: { val in
                            model.updatePreferences { $0.enableHaptics = val }
                            if val { MeekerHaptics.lightTap() }
                        }
                    ))

                    Toggle("Cloud Speaker Diarization", isOn: Binding(
                        get: { model.preferences.enableDiarization },
                        set: { val in model.updatePreferences { $0.enableDiarization = val } }
                    ))

                    if model.preferences.enableDiarization {
                        Stepper("Max Speakers: \(model.preferences.maxSpeakers)", value: Binding(
                            get: { model.preferences.maxSpeakers },
                            set: { val in model.updatePreferences { $0.maxSpeakers = val } }
                        ), in: 1...6)
                    }
                } header: {
                    Text("Autonomy & Native iOS Sync")
                }

                Section {
                    ReportStyleDropdownPicker(selection: Binding(
                        get: { model.preferences.reportStyle },
                        set: { style in model.updatePreferences { $0.reportStyle = style } }
                    ))

                    Toggle(isOn: Binding(
                        get: { model.preferences.enableCompletionNotifications },
                        set: { enabled in
                            model.updatePreferences { $0.enableCompletionNotifications = enabled }
                            if enabled {
                                Task {
                                    let granted = await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
                                    await refreshNotificationStatus()
                                    if !granted {
                                        model.showToast("Enable Notifications for Meeker in iOS Settings to receive alerts.")
                                    }
                                }
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Completion Notifications")
                            Text("Alert when White Papers, Research Briefs, and Full Audio finish")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if model.preferences.enableCompletionNotifications && notificationStatus == .denied {
                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            Label("Notifications Blocked — Open iOS Settings", systemImage: "bell.slash.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(MeekerTheme.coral)
                        }
                    }
                } header: {
                    Text("Research & White Papers")
                } footer: {
                    Text("Sets the default visual palette, PDF layout, and optional alerts when background reports or audiobooks finish.")
                }

                Section {
                    Picker("Meeker Voice", selection: Binding(
                        get: { model.preferences.voiceName },
                        set: { val in model.updatePreferences { $0.voiceName = val } }
                    )) {
                        ForEach(MeekerVoicePreset.curated) { preset in
                            Text("\(preset.name) — \(preset.tagline)").tag(preset.name)
                        }
                    }

                    Picker("Live Thinking Depth", selection: Binding(
                        get: { model.preferences.liveThinkingLevel },
                        set: { val in model.updatePreferences { $0.liveThinkingLevel = val } }
                    )) {
                        ForEach(LiveThinkingLevel.allCases) { level in
                            Text(level.displayName).tag(level)
                        }
                    }

                    Text(model.preferences.liveThinkingLevel.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } header: {
                    Text("Voice & Gemini Live")
                }

                Section {
                    DisclosureGroup("Widget & Siri Setup Guide", isExpanded: $showWidgetGuide) {
                        Label("Today Action Hub (Small / Medium / Large) — check off tasks, approve AI items & switch filters directly on your Home Screen", systemImage: "square.grid.2x2")
                            .font(.caption)
                        Label("Quick Capture & Autonomy Strip — instant mic launch + live Manual/Consent/Auto toggle", systemImage: "mic.badge.plus")
                            .font(.caption)
                        Label("Lock Screen & Control Center — 1-tap voice capture from Lock Screen or Action Button", systemImage: "lock.iphone")
                            .font(.caption)
                        Label("Siri Shortcuts — say \"Capture a thought in Meeker\" or \"Ask Meeker memory\"", systemImage: "waveform.circle")
                            .font(.caption)
                    }
                } header: {
                    Text("Interactive Widgets & Siri")
                }

                Section {
                    permissionRow(title: "Microphone", icon: "mic.fill", status: microphoneStatus)
                    permissionRow(title: "Camera (Live Vision)", icon: "camera.fill", status: cameraStatus)
                    permissionRow(title: "Speech Recognition", icon: "waveform", status: speechStatus)
                    permissionRow(title: "Apple Calendar", icon: "calendar", status: calendarStatus)
                    permissionRow(title: "Apple Reminders", icon: "checklist", status: remindersStatus)
                    permissionRow(title: "Notifications", icon: "bell.badge.fill", status: notificationStatus)

                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label("Open iOS Privacy Settings", systemImage: "gear.badge")
                    }

                    HStack {
                        Label("Offline Sync Queue", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        PillBadge(
                            model.pendingMutations.isEmpty ? "Synced" : "\(model.pendingMutations.count) queued",
                            color: model.pendingMutations.isEmpty ? MeekerTheme.sage : MeekerTheme.amber
                        )
                    }

                    if !model.pendingMutations.isEmpty {
                        Button {
                            flushingQueue = true
                            Task {
                                let count = await model.flushPendingCloudMutations()
                                flushingQueue = false
                                model.showToast(count > 0 ? "Synced \(count) queued change\(count == 1 ? "" : "s")." : "Connect to Meeker Cloud to flush queued changes.")
                            }
                        } label: {
                            HStack {
                                Label("Flush Sync Queue Now", systemImage: "icloud.and.arrow.up")
                                Spacer()
                                if flushingQueue { ProgressView() }
                            }
                        }
                        .disabled(flushingQueue)
                    }

                    HStack {
                        Label("Exported PDF Cache", systemImage: "doc.richtext")
                        Spacer()
                        Text("\(cachedPDFCount) file\(cachedPDFCount == 1 ? "" : "s")")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }

                    Button {
                        model.clearExportedPDFCache()
                        cachedPDFCount = ResearchPDFExporter.cachedExportFileCount()
                    } label: {
                        Label("Clear Exported PDF Cache", systemImage: "trash")
                    }
                    .disabled(cachedPDFCount == 0)

                    if let backupURL = try? MeekerBackupCodec.writeTemporaryBackupFile(
                        sessions: model.sessions,
                        actionItems: model.actionItems,
                        preferences: model.preferences
                    ) {
                        ShareLink(item: backupURL) {
                            HStack {
                                Label("Export Data Backup (JSON)", systemImage: "externaldrive.badge.icloud")
                                Spacer()
                                Text("\(model.sessions.count)s · \(model.actionItems.count)i")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityLabel("Export Meeker data backup as JSON, \(model.sessions.count) sessions and \(model.actionItems.count) items")
                    }
                } header: {
                    Text("Permissions & Diagnostics")
                } footer: {
                    Text("JSON backups include your sessions, actions, and preferences, and strictly exclude OAuth tokens and API keys.")
                }

                Section("Observability") {
                    Button {
                        showTelemetrySheet = true
                        Task { await model.loadAdkEvents() }
                    } label: {
                        Label("Inspect ADK Pipeline Events", systemImage: "waveform.path.ecg")
                    }
                }
            }
            .navigationTitle("Settings")
            .onAppear {
                refreshDiagnostics()
                Task {
                    await refreshNotificationStatus()
                    await model.refreshAppleReminders(promptIfNeeded: false)
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active {
                    refreshDiagnostics()
                    Task {
                        await refreshNotificationStatus()
                        await model.refreshAppleReminders(promptIfNeeded: false)
                    }
                }
            }
            .sheet(isPresented: $showTelemetrySheet) {
                AdkTelemetrySheet(
                    events: model.adkEvents,
                    onRefresh: { Task { await model.loadAdkEvents() } },
                    onClear: { Task { await model.clearAdkEvents() } }
                )
            }
        }
    }

    private enum PermissionBadgeState {
        case granted
        case notAsked
        case denied

        var label: String {
            switch self {
            case .granted: return "Granted"
            case .notAsked: return "Not Asked"
            case .denied: return "Denied"
            }
        }

        var color: Color {
            switch self {
            case .granted: return MeekerTheme.sage
            case .notAsked: return MeekerTheme.amber
            case .denied: return MeekerTheme.coral
            }
        }
    }

    private var microphoneStatus: PermissionBadgeState {
        _ = diagnosticsRefreshTick
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return .granted
        case .denied: return .denied
        case .undetermined: return .notAsked
        @unknown default: return .notAsked
        }
    }

    private var cameraStatus: PermissionBadgeState {
        _ = diagnosticsRefreshTick
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notAsked
        @unknown default: return .notAsked
        }
    }

    private var speechStatus: PermissionBadgeState {
        _ = diagnosticsRefreshTick
        switch SFSpeechRecognizer.authorizationStatus() {
        case .authorized: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notAsked
        @unknown default: return .notAsked
        }
    }

    private var calendarStatus: PermissionBadgeState {
        _ = diagnosticsRefreshTick
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess, .writeOnly: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notAsked
        @unknown default: return .notAsked
        }
    }

    private var remindersStatus: PermissionBadgeState {
        _ = diagnosticsRefreshTick
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess, .writeOnly: return .granted
        case .denied, .restricted: return .denied
        case .notDetermined: return .notAsked
        @unknown default: return .notAsked
        }
    }

    private var cloudURLTextField: some View {
        TextField("Cloud Run URL (https://...run.app)", text: Binding(
            get: { model.cloudSettings.serverURL },
            set: { newVal in
                model.cloudSettings.serverURL = newVal
                SharedStore.shared.mutate { $0.cloudSettings.serverURL = newVal }
            }
        ))
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .keyboardType(.URL)
    }

    private func refreshNotificationStatus() async {
        switch await MeekerNotificationManager.shared.authorizationStatus() {
        case .authorized, .provisional, .ephemeral:
            notificationStatus = .granted
        case .denied:
            notificationStatus = .denied
        case .notDetermined:
            notificationStatus = .notAsked
        @unknown default:
            notificationStatus = .notAsked
        }
    }

    private func permissionRow(title: String, icon: String, status: PermissionBadgeState) -> some View {
        HStack {
            Label(title, systemImage: icon)
            Spacer()
            PillBadge(status.label, color: status.color)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(title) permission: \(status.label)")
    }

    private func refreshDiagnostics() {
        diagnosticsRefreshTick += 1
        cachedPDFCount = ResearchPDFExporter.cachedExportFileCount()
    }
}

private struct AdkTelemetrySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var confirmClear = false
    let events: [AdkEventSummary]
    let onRefresh: () -> Void
    let onClear: () -> Void

    var body: some View {
        NavigationStack {
            List {
                if events.isEmpty {
                    ContentUnavailableView(
                        "No ADK events yet",
                        systemImage: "waveform.path.ecg",
                        description: Text("Connect to Meeker Cloud Run and run a brain dump to inspect agent stages.")
                    )
                } else {
                    ForEach(events) { evt in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(evt.author ?? "orchestrator")
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(MeekerTheme.amber)
                                Spacer()
                                if let code = evt.errorCode {
                                    PillBadge("ERR \(code)", color: MeekerTheme.coral)
                                }
                            }
                            Text(evt.summaryText)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(3)
                        }
                    }
                }
            }
            .navigationTitle("ADK Event Stream")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button(action: onRefresh) {
                        Image(systemName: "arrow.clockwise")
                    }
                    .accessibilityLabel("Refresh ADK events")

                    if !events.isEmpty {
                        Button(role: .destructive) {
                            confirmClear = true
                        } label: {
                            Image(systemName: "trash")
                        }
                        .accessibilityLabel("Clear ADK event log")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog(
                "Clear ADK Event Stream?",
                isPresented: $confirmClear,
                titleVisibility: .visible
            ) {
                Button("Clear Events", role: .destructive, action: onClear)
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This clears your user-scoped ADK observability history on Meeker Cloud.")
            }
        }
    }
}
