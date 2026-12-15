import AVFoundation
import EventKit
import MeekerCore
import PhotosUI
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
    @State private var showAdvancedOAuth = false
    @State private var showSignOutConfirm = false
    @State private var showWidgetGuide = false
    @State private var notificationStatus: PermissionBadgeState = .notAsked
    @State private var sendingTestBriefing = false
    @State private var selectedLogoItem: PhotosPickerItem?
    @State private var brandPrimaryColor: Color = MeekerTheme.amber
    @State private var brandSecondaryColor: Color = MeekerTheme.sage
    @State private var activeThemeSettingTarget: DefaultThemeTarget?

    private var accountInitials: String {
        let base = (model.cloudSettings.userDisplayName ?? model.cloudSettings.userEmail ?? "M")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = base.split(whereSeparator: { $0 == " " || $0 == "@" || $0 == "." })
        let letters = parts.prefix(2).compactMap { $0.first.map(String.init) }.joined()
        return letters.isEmpty ? "M" : letters.uppercased()
    }

    private var activeTasksCount: Int {
        model.actionItems.filter { $0.status != .dismissed }.count
    }

    private var accountSummaryLine: String {
        var bits = [
            "\(model.sessions.count) session\(model.sessions.count == 1 ? "" : "s")",
            "\(activeTasksCount) action\(activeTasksCount == 1 ? "" : "s")",
        ]
        if !model.whitePaperReports.isEmpty {
            bits.append("\(model.whitePaperReports.count) report\(model.whitePaperReports.count == 1 ? "" : "s")")
        }
        if let tag = model.cloudSettings.shortAccountTag {
            bits.append("ID \(tag)")
        }
        return bits.joined(separator: " · ")
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if model.cloudSettings.isCloudAccountSignedIn {
                        HStack(spacing: 12) {
                            Text(accountInitials)
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 40, height: 40)
                                .background(MeekerTheme.orbGradient, in: Circle())

                            VStack(alignment: .leading, spacing: 2) {
                                Text(model.cloudSettings.userDisplayName ?? "Meeker Account")
                                    .font(.subheadline.weight(.semibold))
                                if let email = model.cloudSettings.userEmail, !email.isEmpty {
                                    Text(email)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Text(accountSummaryLine)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            PillBadge("Synced", systemImage: "checkmark.icloud.fill", color: MeekerTheme.sage)
                        }

                        Label(
                            "Signed in across all your devices with the same Google account (auto-restored via iCloud Keychain on your Apple devices).",
                            systemImage: "iphone.and.ipad"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)

                        Button("Sign Out…", role: .destructive) {
                            showSignOutConfirm = true
                        }
                    } else if model.cloudSettings.hasSplitBrainAuthMismatch {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(MeekerTheme.coral)
                                Text("Cloud Sync Needs Reconnect")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                PillBadge("Local Guest UID", color: MeekerTheme.coral)
                            }
                            Text("Google Workspace is linked locally, but this device's Firebase session is still on a device-only guest ID. Reconnect once to sync with your other devices.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Button {
                            Task { await model.signInWithGoogle() }
                        } label: {
                            HStack {
                                Label("Reconnect Google Account", systemImage: "arrow.triangle.2.circlepath.circle.fill")
                                Spacer()
                                if model.isSigningInWithGoogle { ProgressView() }
                            }
                        }
                        .disabled(model.isSigningInWithGoogle)
                    } else {
                        HStack(spacing: 12) {
                            Image(systemName: "person.crop.circle.badge.exclamationmark")
                                .font(.title2)
                                .foregroundStyle(MeekerTheme.amber)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Guest Mode (This Device Only)")
                                    .font(.subheadline.weight(.semibold))
                                Text("Sign in with Google to share your conversations, memory, tasks, white papers, and preferences across every device.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Button {
                            Task { await model.signInWithGoogle() }
                        } label: {
                            HStack {
                                Label("Sign in with Google to Sync", systemImage: "person.crop.circle.badge.checkmark")
                                    .font(.subheadline.weight(.semibold))
                                Spacer()
                                if model.isSigningInWithGoogle { ProgressView() }
                            }
                        }
                        .tint(MeekerTheme.amber)
                        .disabled(model.isSigningInWithGoogle)

                        let needsManualCreds = model.cloudSettings.googleIosClientId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                            || model.cloudSettings.firebaseWebApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        if needsManualCreds {
                            oauthCredentialFields
                        } else {
                            DisclosureGroup("Advanced OAuth Credentials", isExpanded: $showAdvancedOAuth) {
                                oauthCredentialFields
                            }
                            .font(.subheadline)
                        }
                    }
                } header: {
                    Text("Meeker Cloud Account & Cross-Device Sync")
                } footer: {
                    Text("Your Google sign-in is your unified Meeker identity across iPhone, iPad, and Widgets, and also authorizes Google Calendar, Tasks, Docs, Slides, Sheets, and Drive (`drive.file` scope).")
                }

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

                    if model.cloudReachable, let cfg = model.cloudConfig {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 6) {
                                PillBadge(
                                    model.liveSyncConnected ? "SSE Sync Live" : "Sync Polling",
                                    systemImage: model.liveSyncConnected ? "antenna.radiowaves.left.and.right" : "arrow.triangle.2.circlepath",
                                    color: model.liveSyncConnected ? MeekerTheme.sheetsGreen : .secondary
                                )
                                PillBadge(
                                    cfg.decisionsApiEnabled == true ? "Decisions API" : "Decisions Off",
                                    systemImage: "brain",
                                    color: cfg.decisionsApiEnabled == true ? MeekerTheme.cobalt : .secondary
                                )
                                PillBadge(
                                    cfg.apnsConfigured == true ? "APNs Push Ready" : "Local Alerts",
                                    systemImage: cfg.apnsConfigured == true ? "bell.badge.fill" : "bell",
                                    color: cfg.apnsConfigured == true ? MeekerTheme.sage : MeekerTheme.amber
                                )
                            }
                            .padding(.vertical, 2)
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
                            model.showToast(model.cloudReachable ? "Synced with Meeker Cloud!" : "Could not reach server — using offline mode.")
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

                    VStack(alignment: .leading, spacing: 4) {
                        Picker("Editorial Voice", selection: Binding(
                            get: { model.preferences.editorialVoice },
                            set: { voice in model.updatePreferences { $0.editorialVoice = voice } }
                        )) {
                            ForEach(EditorialVoice.allCases) { voice in
                                Label(voice.displayName, systemImage: voice.iconName).tag(voice)
                            }
                        }
                        Text(model.preferences.editorialVoice.tagline)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    Picker("Infographic Default", selection: Binding(
                        get: { model.preferences.defaultInfographicOrientation },
                        set: { orient in model.updatePreferences { $0.defaultInfographicOrientation = orient } }
                    )) {
                        ForEach(InfographicOrientation.allCases) { orient in
                            Label(orient.displayName, systemImage: orient.iconName).tag(orient)
                        }
                    }

                    defaultThemeRow(for: .infographic)
                    defaultThemeRow(for: .slides)
                    defaultThemeRow(for: .googleDocs)
                    defaultThemeRow(for: .video)

                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("Video Mode", systemImage: (model.preferences.defaultVideoMode ?? .explainer).iconName)
                            Spacer()
                            Picker("Video Mode", selection: Binding(
                                get: { model.preferences.defaultVideoMode ?? .explainer },
                                set: { mode in model.updatePreferences { $0.defaultVideoMode = mode } }
                            )) {
                                ForEach(VideoProductionMode.allCases) { mode in
                                    Text(mode.shortName).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 190)
                        }
                        Text((model.preferences.defaultVideoMode ?? .explainer).tagline)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    HStack {
                        Label("Video Aspect Ratio", systemImage: (model.preferences.defaultVideoAspectRatio ?? .landscape).iconName)
                        Spacer()
                        Picker("Video Aspect Ratio", selection: Binding(
                            get: { model.preferences.defaultVideoAspectRatio ?? .landscape },
                            set: { ratio in model.updatePreferences { $0.defaultVideoAspectRatio = ratio } }
                        )) {
                            ForEach(VideoAspectRatio.allCases) { ratio in
                                Text(ratio.shortName).tag(ratio)
                            }
                        }
                        .pickerStyle(.segmented)
                        .frame(maxWidth: 150)
                    }

                    Toggle(isOn: Binding(
                        get: { model.preferences.defaultVideoBurnCaptions ?? false },
                        set: { burn in model.updatePreferences { $0.defaultVideoBurnCaptions = burn } }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Burn-in Captions")
                            Text("Clean video with toggleable CC track by default")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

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
                            Text("Alert when White Papers, Slides, Sheets, Infographics, Videos, and Audio finish")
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

                    Toggle(isOn: Binding(
                        get: { model.preferences.morningBriefingEnabled },
                        set: { enabled in
                            model.updatePreferences { $0.morningBriefingEnabled = enabled }
                            Task {
                                if enabled {
                                    let granted = await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
                                    await MeekerNotificationManager.shared.registerForRemoteNotificationsIfAuthorized()
                                    await refreshNotificationStatus()
                                    if !granted {
                                        model.showToast("Enable Notifications in iOS Settings for Morning Briefings.")
                                    }
                                }
                                await model.syncPushDeviceRegistration()
                            }
                        }
                    )) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Proactive Morning Briefing")
                            Text("Daily summary of schedule conflicts, overdue tasks & top priorities")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    if model.preferences.morningBriefingEnabled {
                        DatePicker(
                            "Briefing Time",
                            selection: Binding(
                                get: {
                                    var comps = DateComponents()
                                    comps.hour = model.preferences.morningBriefingHour
                                    comps.minute = model.preferences.morningBriefingMinute
                                    return Calendar.current.date(from: comps) ?? Date()
                                },
                                set: { newDate in
                                    let comps = Calendar.current.dateComponents([.hour, .minute], from: newDate)
                                    model.updatePreferences {
                                        $0.morningBriefingHour = comps.hour ?? 7
                                        $0.morningBriefingMinute = comps.minute ?? 30
                                    }
                                    Task { await model.syncPushDeviceRegistration() }
                                }
                            ),
                            displayedComponents: .hourAndMinute
                        )

                        Button {
                            sendingTestBriefing = true
                            Task {
                                await model.sendTestMorningBriefing()
                                sendingTestBriefing = false
                            }
                        } label: {
                            HStack {
                                Label("Send Test Briefing Push", systemImage: "bell.and.waves.left.and.right")
                                Spacer()
                                if sendingTestBriefing { ProgressView() }
                            }
                        }
                        .disabled(sendingTestBriefing)
                    }
                } header: {
                    Text("Research, Briefings & Alerts")
                } footer: {
                    Text("Sets the default visual palette, PDF layout, completion alerts, and daily Proactive Morning Briefing schedule.")
                }

                brandKitSection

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
                syncBrandColorPickersFromPrefs()
                Task {
                    await refreshNotificationStatus()
                    await model.refreshAppleReminders(promptIfNeeded: false)
                }
            }
            .onChange(of: selectedLogoItem) { _, newItem in
                guard let newItem else { return }
                Task { await importBrandLogo(from: newItem) }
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
            .sheet(item: $activeThemeSettingTarget) { target in
                let currentTheme = resolvedDefaultTheme(for: target)
                VisualThemePickerSheet(
                    title: target.sheetTitle,
                    subtitle: target.sheetSubtitle,
                    selectedThemeId: currentTheme.id
                ) { chosen in
                    applyDefaultTheme(chosen, for: target)
                }
            }
            .confirmationDialog(
                "Sign Out of Meeker?",
                isPresented: $showSignOutConfirm,
                titleVisibility: .visible
            ) {
                Button("Sign Out This Device Only", role: .destructive) {
                    model.signOutGoogle(clearICloudSync: false)
                }
                Button("Sign Out All Synced Devices", role: .destructive) {
                    model.signOutGoogle(clearICloudSync: true)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Your conversations, tasks, and memory stay safely stored in your cloud account. Signing out all devices also clears iCloud Keychain auto-sync.")
            }
        }
    }

    private enum DefaultThemeTarget: String, Identifiable {
        case infographic
        case slides
        case googleDocs
        case video

        var id: String { rawValue }

        var rowTitle: String {
            switch self {
            case .infographic: return "Infographic Theme"
            case .slides: return "Google Slides Theme"
            case .googleDocs: return "Google Docs Theme"
            case .video: return "Video Theme"
            }
        }

        var iconName: String {
            switch self {
            case .infographic: return "rectangle.3.group.fill"
            case .slides: return "rectangle.on.rectangle.angled"
            case .googleDocs: return "doc.richtext.fill"
            case .video: return "film.stack"
            }
        }

        var iconColor: Color {
            switch self {
            case .infographic: return MeekerTheme.amber
            case .slides: return MeekerTheme.slidesGold
            case .googleDocs: return MeekerTheme.cobalt
            case .video: return Color(red: 0.78, green: 0.22, blue: 0.44)
            }
        }

        var sheetTitle: String {
            switch self {
            case .infographic: return "Infographic Theme"
            case .slides: return "Google Slides Theme"
            case .googleDocs: return "Google Docs Theme"
            case .video: return "Video Theme"
            }
        }

        var sheetSubtitle: String {
            switch self {
            case .infographic: return "Default curated palette and visual treatment for new research infographics."
            case .slides: return "Default curated theme applied to new Google Slides decks."
            case .googleDocs: return "Default curated palette and typography applied to exported Google Docs."
            case .video: return "Default curated palette and visual treatment for new Video Overviews."
            }
        }
    }

    private func resolvedDefaultTheme(for target: DefaultThemeTarget) -> VisualThemePreset {
        let rawId: String?
        switch target {
        case .infographic: rawId = model.preferences.defaultInfographicThemeId
        case .slides: rawId = model.preferences.defaultSlidesThemeId
        case .googleDocs: rawId = model.preferences.defaultDocThemeId
        case .video: rawId = model.preferences.defaultVideoThemeId
        }
        return VisualThemePreset.resolve(rawId, fallbackStyle: model.preferences.reportStyle)
    }

    private func applyDefaultTheme(_ theme: VisualThemePreset, for target: DefaultThemeTarget) {
        model.updatePreferences { prefs in
            switch target {
            case .infographic:
                prefs.defaultInfographicThemeId = theme.id
            case .slides:
                prefs.defaultSlidesThemeId = theme.id
            case .googleDocs:
                prefs.defaultDocThemeId = theme.id
            case .video:
                prefs.defaultVideoThemeId = theme.id
            }
        }
        MeekerHaptics.lightTap()
    }

    private func defaultThemeRow(for target: DefaultThemeTarget) -> some View {
        let theme = resolvedDefaultTheme(for: target)
        return HStack(spacing: 10) {
            Label {
                Text(target.rowTitle)
                    .lineLimit(1)
            } icon: {
                Image(systemName: target.iconName)
                    .foregroundStyle(target.iconColor)
            }
            Spacer(minLength: 8)
            VisualThemeSwatchChip(theme: theme, compact: true) {
                activeThemeSettingTarget = target
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            MeekerHaptics.lightTap()
            activeThemeSettingTarget = target
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(target.rowTitle): \(theme.name)")
        .accessibilityHint("Opens the visual theme gallery")
        .accessibilityAddTraits(.isButton)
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

    @ViewBuilder
    private var oauthCredentialFields: some View {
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

    // MARK: - Custom Brand Kit & Deck Templates Section

    private var activeBrandKit: BrandKit {
        model.preferences.brandKit ?? BrandKit()
    }

    @ViewBuilder
    private var brandKitSection: some View {
        Section {
            Toggle(isOn: Binding(
                get: { activeBrandKit.enabled },
                set: { enabled in
                    model.updatePreferences { prefs in
                        var kit = prefs.brandKit ?? BrandKit()
                        kit.enabled = enabled
                        prefs.brandKit = kit
                    }
                    syncBrandColorPickersFromPrefs()
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Custom Brand Kit")
                    Text("Apply your colors, logo, brand colophon & default deck mode to Slides, White Papers, and Shared Links")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if activeBrandKit.enabled {
                TextField("Brand / Organization Name", text: Binding(
                    get: { activeBrandKit.brandName },
                    set: { name in
                        model.updatePreferences { prefs in
                            var kit = prefs.brandKit ?? BrandKit(enabled: true)
                            kit.brandName = String(name.prefix(72))
                            prefs.brandKit = kit
                        }
                    }
                ))
                .textInputAutocapitalization(.words)

                Picker("Default Slides Deck Mode", selection: Binding(
                    get: { activeBrandKit.defaultDeckMode ?? .strategy },
                    set: { mode in
                        model.updatePreferences { prefs in
                            var kit = prefs.brandKit ?? BrandKit(enabled: true)
                            kit.defaultDeckMode = mode
                            prefs.brandKit = kit
                        }
                    }
                )) {
                    ForEach(SlideDeckMode.allCases) { mode in
                        Text("\(mode.displayName) (\(mode.slideRangeLabel))").tag(mode)
                    }
                }

                // Quick executive brand palette presets
                VStack(alignment: .leading, spacing: 8) {
                    Text("Palette Presets")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(BrandKit.presets, id: \.name) { preset in
                                let isSelected = activeBrandKit.primaryHex.caseInsensitiveCompare(preset.primary) == .orderedSame
                                Button {
                                    MeekerHaptics.lightTap()
                                    model.updatePreferences { prefs in
                                        var kit = prefs.brandKit ?? BrandKit(enabled: true)
                                        kit.primaryHex = preset.primary
                                        kit.secondaryHex = preset.secondary
                                        kit.fontPreset = preset.fontPreset
                                        prefs.brandKit = kit
                                    }
                                    syncBrandColorPickersFromPrefs()
                                } label: {
                                    HStack(spacing: 5) {
                                        Circle().fill(Self.colorFromHex(preset.primary)).frame(width: 11, height: 11)
                                        Circle().fill(Self.colorFromHex(preset.secondary)).frame(width: 11, height: 11)
                                        Text(preset.name)
                                            .font(.caption2.weight(.semibold))
                                    }
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 5)
                                    .background(
                                        isSelected ? Self.colorFromHex(preset.primary).opacity(0.16) : Color.primary.opacity(0.06),
                                        in: Capsule()
                                    )
                                    .overlay(
                                        Capsule().stroke(isSelected ? Self.colorFromHex(preset.primary) : .clear, lineWidth: 1)
                                    )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                ColorPicker("Primary Accent (\(activeBrandKit.primaryHex))", selection: $brandPrimaryColor, supportsOpacity: false)
                    .onChange(of: brandPrimaryColor) { _, newColor in
                        if let hex = Self.hexFromColor(newColor), hex != activeBrandKit.primaryHex {
                            model.updatePreferences { prefs in
                                var kit = prefs.brandKit ?? BrandKit(enabled: true)
                                kit.primaryHex = hex
                                prefs.brandKit = kit
                            }
                        }
                    }

                ColorPicker("Secondary Accent (\(activeBrandKit.secondaryHex))", selection: $brandSecondaryColor, supportsOpacity: false)
                    .onChange(of: brandSecondaryColor) { _, newColor in
                        if let hex = Self.hexFromColor(newColor), hex != activeBrandKit.secondaryHex {
                            model.updatePreferences { prefs in
                                var kit = prefs.brandKit ?? BrandKit(enabled: true)
                                kit.secondaryHex = hex
                                prefs.brandKit = kit
                            }
                        }
                    }

                let hasBrandLogo = activeBrandKit.logoDataUrl != nil
                let logoButtonTitle = hasBrandLogo ? "Change Brand Logo" : "Upload Brand Logo"
                HStack {
                    PhotosPicker(selection: $selectedLogoItem, matching: .images) {
                        Label(logoButtonTitle, systemImage: "photo.badge.plus")
                    }
                    Spacer()
                    if hasBrandLogo {
                        Button("Remove", role: .destructive) {
                            model.updatePreferences { prefs in
                                var kit = prefs.brandKit ?? BrandKit(enabled: true)
                                kit.logoDataUrl = nil
                                prefs.brandKit = kit
                            }
                        }
                        .font(.caption.weight(.semibold))
                    }
                }

                // Live miniature Branded Slide Preview Card
                brandSlideMiniPreview
            }
        } header: {
            Text("Brand Kit & Deck Templates")
        } footer: {
            Text("Logos are automatically resized to ≤ 256 px and verified before syncing across your devices.")
        }
    }

    private var brandSlideMiniPreview: some View {
        let primary = Self.colorFromHex(activeBrandKit.primaryHex)
        let secondary = Self.colorFromHex(activeBrandKit.secondaryHex)
        let titleText = activeBrandKit.brandName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Meeker Research"
            : activeBrandKit.brandName
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(titleText.uppercased())
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(primary, in: Capsule())
                Spacer()
                Text((activeBrandKit.defaultDeckMode ?? .strategy).shortName)
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(secondary)
            }
            Text("Executive Research Briefing")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2).fill(primary).frame(width: 28, height: 3)
                RoundedRectangle(cornerRadius: 2).fill(secondary).frame(width: 14, height: 3)
            }
            if let logoImg = Self.uiImageFromDataUrl(activeBrandKit.logoDataUrl) {
                Image(uiImage: logoImg)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 72, maxHeight: 22, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            LinearGradient(
                colors: [Color(red: 0.08, green: 0.10, blue: 0.14), primary.opacity(0.65)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
    }

    private func syncBrandColorPickersFromPrefs() {
        brandPrimaryColor = Self.colorFromHex(activeBrandKit.primaryHex)
        brandSecondaryColor = Self.colorFromHex(activeBrandKit.secondaryHex)
    }

    private func importBrandLogo(from item: PhotosPickerItem) async {
        defer { selectedLogoItem = nil }
        guard let rawData = try? await item.loadTransferable(type: Data.self),
              let uiImage = UIImage(data: rawData) else {
            model.showToast("Could not read selected logo image.")
            return
        }
        // Downscale strictly to max 256px and compress to keep payload tiny (< 120 KB)
        let maxDim: CGFloat = 256
        let scale = min(1.0, maxDim / max(1, max(uiImage.size.width, uiImage.size.height)))
        let targetSize = CGSize(width: max(1, uiImage.size.width * scale), height: max(1, uiImage.size.height * scale))
        let renderer = UIGraphicsImageRenderer(size: targetSize)
        let resized = renderer.image { _ in
            uiImage.draw(in: CGRect(origin: .zero, size: targetSize))
        }
        let encoded: (mime: String, data: Data)? = {
            if let png = resized.pngData(), png.count <= 140_000 {
                return ("image/png", png)
            }
            if let jpg = resized.jpegData(compressionQuality: 0.82), jpg.count <= 140_000 {
                return ("image/jpeg", jpg)
            }
            return nil
        }()
        guard let encoded else {
            model.showToast("Logo image is too large — pick a simpler mark.")
            return
        }
        let dataUrl = "data:\(encoded.mime);base64,\(encoded.data.base64EncodedString())"
        model.updatePreferences { prefs in
            var kit = prefs.brandKit ?? BrandKit(enabled: true)
            kit.logoDataUrl = dataUrl
            prefs.brandKit = kit
        }
        MeekerHaptics.actionApproved()
        model.showToast("Brand logo saved!")
    }

    private static func colorFromHex(_ hex: String) -> Color {
        let clean = hex.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        guard clean.count == 6, let val = UInt64(clean, radix: 16) else { return MeekerTheme.amber }
        let r = Double((val >> 16) & 0xFF) / 255.0
        let g = Double((val >> 8) & 0xFF) / 255.0
        let b = Double(val & 0xFF) / 255.0
        return Color(red: r, green: g, blue: b)
    }

    private static func hexFromColor(_ color: Color) -> String? {
        let ui = UIColor(color)
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard ui.getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return String(format: "#%02X%02X%02X", Int(round(r * 255)), Int(round(g * 255)), Int(round(b * 255)))
    }

    private static func uiImageFromDataUrl(_ dataUrl: String?) -> UIImage? {
        guard let dataUrl, let comma = dataUrl.firstIndex(of: ",") else { return nil }
        let b64 = String(dataUrl[dataUrl.index(after: comma)...])
        guard let data = Data(base64Encoded: b64) else { return nil }
        return UIImage(data: data)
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
                        let isDecisions = evt.author == "decisions_api"
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                if isDecisions {
                                    Image(systemName: "brain")
                                        .font(.caption2.weight(.bold))
                                        .foregroundStyle(MeekerTheme.cobalt)
                                }
                                Text(isDecisions ? "Decisions API · gemini-decision-1" : (evt.author ?? "orchestrator"))
                                    .font(.caption.weight(.bold))
                                    .foregroundStyle(isDecisions ? MeekerTheme.cobalt : MeekerTheme.amber)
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
