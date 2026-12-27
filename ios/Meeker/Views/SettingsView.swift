import AVFoundation
import EventKit
import MeekerCore
import PhotosUI
import Speech
import SwiftUI
import UIKit
import UniformTypeIdentifiers
@preconcurrency import UserNotifications

// Serialize only when the user asks the share sheet for the backup.
private struct SettingsBackup: Transferable {
    let sessions: [MeekerSession]
    let actionItems: [ActionItem]
    let preferences: UserPreferences

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .json) { backup in
            try MeekerBackupCodec.encode(
                sessions: backup.sessions,
                actionItems: backup.actionItems,
                preferences: backup.preferences
            )
        }
        .suggestedFileName("Meeker-Backup-\(DateFormatting.ymdString()).json")
    }
}

private enum SettingsPage: String, CaseIterable {
    case appearance = "Appearance"
    case account = "Account & sync"
    case automation = "Automation"
    case apple = "Apple apps"
    case voice = "Voice & recording"
    case studio = "Studio defaults"
    case brand = "Brand kit"
    case notifications = "Notifications"
    case widgets = "Widgets & Siri"
    case privacy = "Privacy"
    case storage = "Sync & storage"
    case advanced = "Advanced"

    var tint: Color {
        switch self {
        case .appearance: .indigo
        case .account, .apple: .blue
        case .automation: .orange
        case .voice, .notifications: .red
        case .studio: .indigo
        case .brand: .purple
        case .widgets: .teal
        case .privacy: .blue
        case .storage, .advanced: .gray
        }
    }

    // Search only the controls we offer, never account details or user content.
    var summary: String {
        switch self {
        case .appearance: "Light and dark mode, accent and typeface"
        case .account: "Google sign-in and account sync"
        case .automation: "Manual, consent and automatic actions"
        case .apple: "Calendar sync and Reminders lists"
        case .voice: "Voice, thinking, speakers and haptics"
        case .studio: "Reports, themes, slides and video"
        case .brand: "Logo, colors and typography"
        case .notifications: "Morning brief and completion alerts"
        case .widgets: "Home Screen, Lock Screen and shortcuts"
        case .privacy: "App Switcher, Live Activities and permissions"
        case .storage: "Retry sync, clear PDF cache and export backup"
        case .advanced: "Cloud connection and pipeline events"
        }
    }

    var keywords: String {
        switch self {
        case .appearance: "theme system color font typography rounded serif amber ocean pine iris rose graphite"
        case .account: "google sign in out identity keychain"
        case .automation: "approval uncertain auto act"
        case .apple: "access default events tasks"
        case .voice: "identify vibration speech speaker"
        case .studio: "research format style editorial voice captions poster orientation aspect documents infographic"
        case .brand: "primary secondary fonts"
        case .notifications: "briefing jobs push schedule reminder test"
        case .widgets: "quick capture control center command"
        case .privacy: "hide previews show transcript in live activities live activity lock screen dynamic island camera microphone speech recognition"
        case .storage: "json data files offline changes"
        case .advanced: "server developer diagnostics google configuration logs"
        }
    }

    func matches(_ search: String) -> Bool {
        let terms = [rawValue, summary, keywords].joined(separator: " ")
        return search.split(whereSeparator: \.isWhitespace).allSatisfy {
            terms.localizedStandardContains(String($0))
        }
    }

    var icon: String {
        switch self {
        case .appearance: "circle.lefthalf.filled"
        case .account: "person.crop.circle"
        case .automation: "bolt"
        case .apple: "square.on.square"
        case .voice: "mic"
        case .studio: "slider.horizontal.3"
        case .brand: "square.3.layers.3d"
        case .notifications: "bell"
        case .widgets: "square.grid.2x2"
        case .privacy: "hand.raised"
        case .storage: "icloud"
        case .advanced: "slider.horizontal.3"
        }
    }
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: MeekerAppModel

    @State private var search = ""

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func destinations(_ pages: [SettingsPage]) -> some View {
        ForEach(pages, id: \.self) { page in
            NavigationLink(value: page) {
                Label {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(page.rawValue)
                        if !query.isEmpty {
                            Text(page.summary)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                } icon: {
                    Image(systemName: page.icon)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(page.tint.gradient, in: RoundedRectangle(cornerRadius: 7))
                        .accessibilityHidden(true)
                }
                .padding(.vertical, 3)
            }
            .accessibilityLabel(Text(page.rawValue))
            .accessibilityHint(Text(page.summary))
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if query.isEmpty {
                    Section {
                        NavigationLink(value: SettingsPage.account) {
                            SettingsProfile(model: model)
                                .padding(.vertical, 8)
                        }
                        .accessibilityIdentifier("settings.profile")
                    }
                    Section("Everyday") {
                        destinations([.appearance, .automation, .apple, .voice, .notifications, .widgets])
                    }
                    Section("Creation") {
                        destinations([.studio, .brand])
                    }
                    Section("Your data") {
                        destinations([.privacy, .storage])
                    }
                } else {
                    let results = SettingsPage.allCases.filter { $0.matches(query) }
                    if results.isEmpty {
                        ContentUnavailableView.search(text: query)
                            .listRowBackground(Color.clear)
                            .accessibilityIdentifier("settings.noResults")
                    } else {
                        destinations(results)
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Settings")
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                        prompt: "Search settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .navigationDestination(for: SettingsPage.self) { page in
                SettingsDetail(model: model, page: page)
            }
        }
        .presentationDragIndicator(.visible)
    }
}

private struct AppearanceSettings: View {
    @AppStorage("meeker.appearance") private var appearance = WorkspaceAppearance.system
    @AppStorage("meeker.accent") private var accent = WorkspaceAccent.amber
    @AppStorage("meeker.type") private var type = WorkspaceType.system
    @Environment(\.dynamicTypeSize) private var textSize

    private var schemePicker: some View {
        Picker("Appearance", selection: $appearance) {
            ForEach(WorkspaceAppearance.allCases, id: \.self) { choice in
                Text(choice.rawValue.capitalized).tag(choice)
            }
        }
    }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 7) {
                Label("Today", systemImage: "calendar")
                    .font(.subheadline.bold())
                    .foregroundStyle(accent.swatch)
                Text("A morning walk").font(.title2.bold())
                Text("Meet at the park before breakfast.").foregroundStyle(.secondary)
            }
            .fontDesign(type.design)
            .padding(.vertical, 10)
            .accessibilityElement(children: .combine)
            .listRowBackground(LinearGradient(
                colors: [Color(uiColor: .secondarySystemGroupedBackground), accent.swatch.opacity(0.12)],
                startPoint: .leading, endPoint: .trailing
            ))
            if textSize.isAccessibilitySize {
                schemePicker.pickerStyle(.menu)
            } else {
                schemePicker.pickerStyle(.segmented)
            }
        }

        Section("Accent") {
            let count = textSize.isAccessibilitySize ? 1 : 3
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: count)) {
                ForEach(WorkspaceAccent.allCases, id: \.self) { choice in
                    Button {
                        MeekerHaptics.lightTap()
                        accent = choice
                    } label: {
                        VStack(spacing: 6) {
                            Circle().fill(choice.swatch.gradient)
                                .frame(width: 36, height: 36)
                                .overlay {
                                    if accent == choice {
                                        Image(systemName: "checkmark").font(.system(size: 17, weight: .bold))
                                            .foregroundStyle(MeekerTheme.onAccent)
                                            .accessibilityHidden(true)
                                    }
                                }
                            Text(choice.rawValue.capitalized).font(.caption).foregroundStyle(.primary)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityIdentifier("accent." + choice.rawValue)
                    .accessibilityAddTraits(accent == choice ? .isSelected : [])
                }
            }
        }

        Section("Typeface") {
            ForEach(WorkspaceType.allCases, id: \.self) { choice in
                Button {
                    MeekerHaptics.lightTap()
                    type = choice
                } label: {
                    HStack(spacing: 14) {
                        if !textSize.isAccessibilitySize {
                            Text("Aa")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(accent.swatch)
                                .accessibilityHidden(true)
                        }
                        Text(choice.rawValue.capitalized)
                        Spacer()
                        if type == choice {
                            Image(systemName: "checkmark")
                                .fontWeight(.semibold)
                                .foregroundStyle(accent.swatch)
                                .accessibilityHidden(true)
                        }
                    }
                    // Override the inherited workspace design for each specimen.
                    .fontDesign(choice.design ?? .default)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityIdentifier("type." + choice.rawValue)
                .accessibilityAddTraits(type == choice ? .isSelected : [])
            }
        }

        Section {
            Button("Reset appearance") {
                MeekerHaptics.lightTap()
                appearance = .system
                accent = .amber
                type = .system
            }
        } footer: {
            Text("These choices apply to Meeker on this device. Studio exports use their own themes.")
        }
    }
}

private struct SettingsProfile: View {
    let model: MeekerAppModel

    private var syncStatus: String {
        if model.cloudSettings.hasSplitBrainAuthMismatch { return "Google linked · Reconnect to sync" }
        guard model.cloudSettings.isCloudAccountSignedIn else { return "Sign in to sync across devices" }
        if !model.cloudReachable { return "Google · Offline" }
        if !model.pendingMutations.isEmpty { return "Google · Changes waiting to sync" }
        return "Google · Synced"
    }

    var body: some View {
        let linked = model.cloudSettings.isCloudAccountSignedIn || model.cloudSettings.hasSplitBrainAuthMismatch
        HStack(spacing: 14) {
            AccountAvatar(model: model, size: 56)
            VStack(alignment: .leading, spacing: 4) {
                Text(linked ? model.cloudSettings.userDisplayName ?? model.cloudSettings.userEmail ?? "Google account" : "Guest")
                    .font(.headline)
                Text(syncStatus)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct SettingsDetail: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var model: MeekerAppModel
    let page: SettingsPage
    @AppStorage(MeekerAppDelegate.switcherKey) private var hideInSwitcher = true
    @AppStorage(LiveActivityManager.previewKey) private var showRecordingPreview = false
    @AppStorage(SpotlightIndexer.preferenceKey) private var indexInSpotlight = true
    @AppStorage(SpeechCaptureEngine.preferOnDeviceSpeechKey) private var preferOnDeviceSpeech = false
    @AppStorage(EventKitBridge.preferredCalendarKey) private var preferredCalendarId = ""
    @State private var writableAppleCalendars: [AppleCalendarCandidate] = []
    @State private var brandDraft = BrandKit()
    @State private var loadedBrand = false
    @State private var showClearLog = false
    @State private var testingConnection = false
    @State private var flushingQueue = false
    @State private var diagnosticsRefreshTick = 0
    @State private var cachedPDFCount = 0
    @State private var clearingPDFCache = false
    @State private var showSignOutConfirm = false
    @State private var signOutFailed = false
    @State private var notificationStatus: PermissionBadgeState = .notAsked
    @State private var sendingTestBriefing = false
    @State private var selectedLogoItem: PhotosPickerItem?
    @State private var decodedBrandLogo: UIImage?
    @State private var brandPrimaryColor: Color = MeekerTheme.amber
    @State private var brandSecondaryColor: Color = MeekerTheme.sage
    @State private var activeThemeSettingTarget: DefaultThemeTarget?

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
        List {
            switch page {
            case .appearance: AppearanceSettings()
            case .account: account
            case .automation: automation
            case .apple: apple
            case .voice: voice
            case .studio: studio
            case .brand: brandKitSection
            case .notifications: notifications
            case .widgets: widgets
            case .privacy: privacy
            case .storage: storage
            case .advanced: advanced
            }
        }
        .listStyle(.insetGrouped)
        .environment(\.defaultMinListRowHeight, 52)
        .navigationTitle(page.rawValue)
        .navigationBarTitleDisplayMode(.inline)
        .safeAreaInset(edge: .bottom) {
            if page == .brand {
                Button {
                    model.updatePreferences { $0.brandKit = brandDraft }
                    dismiss()
                } label: {
                    Text("Save").font(.headline).frame(maxWidth: .infinity, minHeight: 34)
                        .foregroundStyle(MeekerTheme.onAccent)
                }
                .buttonStyle(.borderedProminent)
                .disabled(selectedLogoItem != nil)
                .padding()
                .background(.bar)
            }
        }
        .task(id: brandDraft.logoDataUrl) {
            guard page == .brand, let raw = brandDraft.logoDataUrl, !raw.isEmpty else {
                decodedBrandLogo = nil
                return
            }
            let image = await Task.detached(priority: .userInitiated) {
                Self.uiImageFromDataUrl(raw)
            }.value
            guard !Task.isCancelled else { return }
            decodedBrandLogo = image
        }
        .task {
            switch page {
            case .brand:
                guard !loadedBrand else { return }
                loadedBrand = true
                brandDraft = model.preferences.brandKit ?? BrandKit()
                syncBrandColorPickers()
            case .advanced:
                await model.loadAdkEvents()
            case .apple:
                await model.refreshAppleReminders(promptIfNeeded: false)
            case .storage:
                refreshDiagnostics()
            case .privacy, .notifications:
                await refreshNotificationStatus()
            default:
                break
            }
        }
        .task(id: diagnosticsRefreshTick) {
            guard page == .storage else { return }
            let count = await ResearchPDFExporter.cachedExportFileCountAsync()
            guard !Task.isCancelled else { return }
            cachedPDFCount = count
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
        .onDisappear {
            model.flushPendingCredentialSettingsSave()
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
            "Sign out of Meeker?",
            isPresented: $showSignOutConfirm,
            titleVisibility: .visible
        ) {
            Button("This device only", role: .destructive) {
                signOutFailed = !model.signOutGoogle(clearICloudSync: false)
            }
            Button("All synced devices", role: .destructive) {
                signOutFailed = !model.signOutGoogle(clearICloudSync: true)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your conversations, tasks, and memory stay safely stored in your cloud account. Signing out all devices also clears iCloud Keychain auto-sync.")
        }
        .alert("Couldn’t sign out", isPresented: $signOutFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Meeker couldn’t save the change. You’re still signed in. Try again when storage is available.")
        }
        .confirmationDialog("Clear pipeline events?", isPresented: $showClearLog, titleVisibility: .visible) {
            Button("Clear log", role: .destructive) { Task { await model.clearAdkEvents() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This deletes the event log for your cloud account.")
        }
    }

    @ViewBuilder private var account: some View {
        let signedIn = model.cloudSettings.isCloudAccountSignedIn
        let reconnect = model.cloudSettings.hasSplitBrainAuthMismatch
        SettingsProfile(model: model).padding(.vertical, 12)
        if signedIn || reconnect {
            VStack(alignment: .leading, spacing: 5) {
                if let email = model.cloudSettings.userEmail { Text(email) }
                Text(accountSummaryLine).font(.footnote).foregroundStyle(.secondary)
            }
        }
        if !signedIn || reconnect {
            Button {
                Task { await model.signInWithGoogle() }
            } label: {
                HStack {
                    Text(reconnect ? "Reconnect account" : "Sign in with Google")
                    if model.isSigningInWithGoogle { ProgressView() }
                }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 34)
                .foregroundStyle(MeekerTheme.onAccent)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.isSigningInWithGoogle)
            Text("Google connects your conversations, actions and preferences across devices. Meeker also uses Google Calendar, Tasks, Docs, Slides, Sheets and Drive for actions you request.")
                .font(.footnote)
                .foregroundStyle(.secondary)
            if model.cloudSettings.googleIosClientId.isEmpty || model.cloudSettings.firebaseWebApiKey.isEmpty {
                NavigationLink("Configure Google sign-in", value: SettingsPage.advanced)
            }
        }
        if signedIn || reconnect {
            Button(role: .destructive) {
                showSignOutConfirm = true
            } label: {
                Label("Sign out", systemImage: "rectangle.portrait.and.arrow.right")
            }
            Text("Signing out keeps your cloud records.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var automation: some View {
        ForEach(AutonomyMode.allCases) { mode in
            let selected = model.preferences.autonomyMode == mode
            Button {
                model.updatePreferences { $0.autonomyMode = mode }
            } label: {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(mode.displayName).font(.headline)
                        Text(mode.subtitle).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if selected { Image(systemName: "checkmark").foregroundStyle(MeekerTheme.amber) }
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
        if model.preferences.autonomyMode == .auto {
            Toggle("Auto-act on uncertain items", isOn: Binding(
                get: { model.preferences.allowUncertain },
                set: { val in model.updatePreferences { $0.allowUncertain = val } }
            ))
        }
    }

    @ViewBuilder private var apple: some View {
        permissionRow(title: "Calendar access", icon: "calendar", status: calendarStatus)
        Toggle("Calendar sync", isOn: Binding(
            get: { model.preferences.syncAppleCalendar },
            set: { val in
                model.updatePreferences { $0.syncAppleCalendar = val }
                if val && (calendarStatus == .notAsked || calendarStatus == .writeOnly) {
                    requestCalendarAccess()
                }
            }
        ))
        if model.preferences.syncAppleCalendar && calendarStatus != .granted {
            Button {
                if calendarStatus == .denied { openSettings() }
                else { requestCalendarAccess() }
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    Text(calendarStatus == .denied ? MeekerPlatform.openSettingsTitle : "Allow full calendar access")
                    Text("Full access lets Meeker show your events in Today and Schedule.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } else if model.preferences.syncAppleCalendar && calendarStatus == .granted {
            Picker("Save new events to", selection: $preferredCalendarId) {
                Text("System Default").tag("")
                ForEach(writableAppleCalendars) { cal in
                    Text(cal.sourceTitle.isEmpty ? cal.title : "\(cal.title) (\(cal.sourceTitle))")
                        .tag(cal.id)
                }
            }
            .task(id: calendarStatus) {
                writableAppleCalendars = await EventKitBridge.shared.fetchWritableCalendars()
            }
        }

        permissionRow(title: "Reminders access", icon: "checklist", status: remindersStatus)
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
                Picker("Default list", selection: Binding(
                    get: { model.defaultReminderScope },
                    set: { newId in
                        model.updatePreferences {
                            $0.appleRemindersDefaultListId = newId == ReminderDay.todayScope ? nil : newId
                        }
                    }
                )) {
                    Label("Today", systemImage: "calendar").tag(ReminderDay.todayScope)
                    ForEach(model.appleReminderLists) { list in
                        Text("\(list.title) (\(list.openCount))").tag(list.id)
                    }
                }
                if model.defaultReminderScope == ReminderDay.todayScope {
                    let destination = model.defaultAppleReminderList?.title ?? "your default Apple list"
                    Text("Today shows overdue reminders and those due today across all lists. New reminders save to \(destination).")
                        .font(.footnote).foregroundStyle(.secondary)
                }

                Toggle(isOn: Binding(
                    get: { model.preferences.showAppleRemindersInToday },
                    set: { val in model.updatePreferences { $0.showAppleRemindersInToday = val } }
                )) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Show in Today")
                        Text("Include reminders from Apple Reminders.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if !model.appleReminderLists.contains(where: { $0.title.caseInsensitiveCompare("Meeker") == .orderedSame }) {
                    Button {
                        Task { await model.createMeekerReminderList() }
                    } label: {
                        Label("Create Meeker list", systemImage: "folder.badge.plus")
                            .font(.subheadline)
                    }
                }
            } else {
                Button {
                    if remindersStatus == .denied {
                        openSettings()
                    } else {
                        Task {
                            await model.requestAppleRemindersAccess()
                            refreshDiagnostics()
                        }
                    }
                } label: {
                    Label(remindersStatus == .denied ? MeekerPlatform.openSettingsTitle : "Allow Reminders access", systemImage: "checklist")
                        .foregroundStyle(MeekerTheme.amber)
                }
            }
        }
        NavigationLink("Manage permissions", value: SettingsPage.privacy)
    }

    private func requestCalendarAccess() {
        Task {
            _ = await EventKitBridge.shared.ensureCalendarAccess()
            diagnosticsRefreshTick += 1
        }
    }

    @ViewBuilder private var voice: some View {
        Picker("Voice", selection: Binding(
            get: { model.preferences.voiceName },
            set: { val in model.updatePreferences { $0.voiceName = val } }
        )) {
            ForEach(MeekerVoicePreset.curated) { preset in
                Text("\(preset.name) — \(preset.tagline)").tag(preset.name)
            }
        }

        Picker("Thinking", selection: Binding(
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
        Toggle("Identify speakers", isOn: Binding(
            get: { model.preferences.enableDiarization },
            set: { val in model.updatePreferences { $0.enableDiarization = val } }
        ))

        if model.preferences.enableDiarization {
            Stepper("Maximum speakers · \(model.preferences.maxSpeakers)", value: Binding(
                get: { model.preferences.maxSpeakers },
                set: { val in model.updatePreferences { $0.maxSpeakers = val } }
            ), in: 1...6)
        }
        Toggle("Haptics", isOn: Binding(
            get: { model.preferences.enableHaptics },
            set: { val in
                model.updatePreferences { $0.enableHaptics = val }
                if val { MeekerHaptics.lightTap() }
            }
        ))
    }

    @ViewBuilder private var studio: some View {
        ReportStyleDropdownPicker(selection: Binding(
            get: { model.preferences.reportStyle },
            set: { style in model.updatePreferences { $0.reportStyle = style } }
        ))

        VStack(alignment: .leading, spacing: 4) {
            Picker("Editorial voice", selection: Binding(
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

        defaultThemeRow(for: .infographic)
        defaultThemeRow(for: .slides)
        defaultThemeRow(for: .googleDocs)
        defaultThemeRow(for: .video)

        Picker("Poster orientation", selection: Binding(
            get: { model.preferences.defaultInfographicOrientation },
            set: { orient in model.updatePreferences { $0.defaultInfographicOrientation = orient } }
        )) {
            ForEach(InfographicOrientation.allCases) { orient in
                Label(orient.displayName, systemImage: orient.iconName).tag(orient)
            }
        }

        Picker("Video mode", selection: Binding(
            get: { model.preferences.defaultVideoMode ?? .explainer },
            set: { mode in model.updatePreferences { $0.defaultVideoMode = mode } }
        )) {
            ForEach(VideoProductionMode.allCases) { mode in
                Text(mode.shortName).tag(mode)
            }
        }
        Text((model.preferences.defaultVideoMode ?? .explainer).tagline)
            .font(.caption)
            .foregroundStyle(.secondary)
        Picker("Video aspect", selection: Binding(
            get: { model.preferences.defaultVideoAspectRatio ?? .landscape },
            set: { ratio in model.updatePreferences { $0.defaultVideoAspectRatio = ratio } }
        )) {
            ForEach(VideoAspectRatio.allCases) { ratio in
                Text(ratio.shortName).tag(ratio)
            }
        }
        Toggle(isOn: Binding(
            get: { model.preferences.defaultVideoBurnCaptions ?? false },
            set: { burn in model.updatePreferences { $0.defaultVideoBurnCaptions = burn } }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Burn captions")
                Text("Clean video with toggleable CC track by default")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        HStack {
            Text("Tutorial student")
            Spacer(minLength: 12)
            TextField("e.g. Alexander", text: Binding(
                get: { model.preferences.defaultTutorialLearnerName ?? "" },
                set: { raw in
                    let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                    model.updatePreferences { $0.defaultTutorialLearnerName = trimmed.isEmpty ? nil : trimmed }
                }
            ))
            .multilineTextAlignment(.trailing)
            .foregroundStyle(.secondary)
        }
        Picker("Tutorial mode", selection: Binding(
            get: { model.preferences.defaultTutorialCoachingMode ?? .tutor },
            set: { mode in model.updatePreferences { $0.defaultTutorialCoachingMode = mode } }
        )) {
            ForEach(TutorialCoachingMode.allCases) { mode in
                Text(mode.displayName).tag(mode)
            }
        }
    }

    @ViewBuilder private var notifications: some View {
        Toggle(isOn: Binding(
            get: { model.preferences.enableCompletionNotifications },
            set: { enabled in
                model.updatePreferences { $0.enableCompletionNotifications = enabled }
                if enabled {
                    Task {
                        let granted = await MeekerNotificationManager.shared.requestAuthorizationIfNeeded()
                        await refreshNotificationStatus()
                        if !granted {
                            model.showToast("Enable Notifications for Meeker in \(MeekerPlatform.settingsAppName) to receive alerts.")
                        }
                    }
                }
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Job updates")
                Text("When research or an artifact finishes.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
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
                            model.showToast("Enable Notifications in \(MeekerPlatform.settingsAppName) for Morning Briefings.")
                        }
                    }
                    await model.syncPushDeviceRegistration()
                }
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Morning brief")
                Text("Daily summary of schedule conflicts, overdue tasks & top priorities")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }

        if model.preferences.morningBriefingEnabled {
            DatePicker(
                "Time",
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
                    Label("Send test", systemImage: "bell.and.waves.left.and.right")
                    Spacer()
                    if sendingTestBriefing { ProgressView() }
                }
            }
            .disabled(sendingTestBriefing)
        }
        permissionRow(title: "System permission", icon: "bell", status: notificationStatus)
    }

    @ViewBuilder private var widgets: some View {
        ForEach(AppleSurfaceGuideCatalog.entries(isMac: MeekerPlatform.isMac)) { entry in
            widgetGuide(entry.title, entry.icon, entry.instructions)
        }
    }

    private func widgetGuide(_ title: String, _ icon: String, _ instructions: String) -> some View {
        DisclosureGroup {
            Text(instructions).font(.subheadline).foregroundStyle(.secondary)
        } label: {
            Label(title, systemImage: icon)
        }
    }

    @ViewBuilder private var privacy: some View {
        Toggle("Hide in App Switcher", isOn: $hideInSwitcher)
            .accessibilityIdentifier("privacy.switcher")
        Text("Hide your work when Meeker becomes inactive. Anyone using your unlocked device can still open Meeker.")
            .font(.footnote).foregroundStyle(.secondary)

        Toggle(
            "Lock with \(BiometricLockManager.shared.biometryLabel)",
            isOn: Binding(
                get: { BiometricLockManager.shared.isEnabled },
                set: { enabled in
                    Task {
                        await BiometricLockManager.shared.setEnabledWithAuthentication(enabled)
                    }
                }
            )
        )
        .disabled(BiometricLockManager.shared.isAuthenticating)
        .accessibilityIdentifier("privacy.biometric")
        Text("Require \(BiometricLockManager.shared.biometryLabel) or device passcode when returning to Meeker.")
            .font(.footnote).foregroundStyle(.secondary)
        if let lockError = BiometricLockManager.shared.lastError, BiometricLockManager.shared.isEnabled {
            Text(lockError)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }

        Toggle("Show transcript in Live Activities", isOn: $showRecordingPreview)
            .onChange(of: showRecordingPreview) { _, enabled in
                if !enabled { LiveActivityManager.shared.clearPreview() }
            }
        Text("Show recent words on this device’s Lock Screen and Dynamic Island. Paused meetings always hide the transcript.")
            .font(.footnote).foregroundStyle(.secondary)

        Toggle("Search in Apple Spotlight", isOn: $indexInSpotlight)
            .accessibilityIdentifier("privacy.spotlight")
            .onChange(of: indexInSpotlight) { _, enabled in
                if enabled {
                    SpotlightIndexer.shared.scheduleSync(sessions: model.sessions, actionItems: model.actionItems)
                } else {
                    SpotlightIndexer.shared.purgeAll()
                }
            }
        Text("Index saved conversations, projects, and open tasks on this device so Spotlight (⌘Space) can jump straight into Meeker.")
            .font(.footnote).foregroundStyle(.secondary)

        Toggle("Prefer on-device Apple Speech", isOn: $preferOnDeviceSpeech)
            .accessibilityIdentifier("privacy.onDeviceSpeech")
        Text("Keep live dictation on this device’s Apple Neural Engine when your device language supports offline Speech recognition, using your project names and tags as hints.")
            .font(.footnote).foregroundStyle(.secondary)

        permissionRow(title: "Microphone", icon: "mic.fill", status: microphoneStatus)
        permissionRow(title: "Speech recognition", icon: "waveform", status: speechStatus)
        permissionRow(title: "Camera", icon: "camera.fill", status: cameraStatus)
        permissionRow(title: "Calendar", icon: "calendar", status: calendarStatus)
        permissionRow(title: "Reminders", icon: "checklist", status: remindersStatus)
        permissionRow(title: "Notifications", icon: "bell.badge.fill", status: notificationStatus)

        Button(action: openSettings) {
            Text(MeekerPlatform.openSettingsTitle).font(.headline).frame(maxWidth: .infinity, minHeight: 34)
                .foregroundStyle(MeekerTheme.onAccent)
        }
        .buttonStyle(.borderedProminent)
    }

    private func openSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
    }

    @ViewBuilder private var storage: some View {
        let count = model.pendingMutations.count
        HStack {
            Text(count == 0 ? "No changes waiting" : "\(count) change\(count == 1 ? "" : "s") waiting to sync")
                .font(.headline)
            Spacer()
            PillBadge(model.cloudReachable ? "Online" : "Offline", color: model.cloudReachable ? MeekerTheme.sage : .secondary)
        }
        ForEach(model.pendingMutations) { mutation in
            let item = model.actionItems.first { $0.id == mutation.itemId }
            Label(item?.title ?? mutation.kind.rawValue.capitalized, systemImage: item?.kind.iconName ?? "icloud.and.arrow.up")
        }
        if count > 0 || !model.cloudReachable {
            Button {
                flushingQueue = true
                Task {
                    if model.cloudReachable {
                        _ = await model.flushPendingCloudMutations()
                    } else {
                        await model.checkCloudHealthAndSync()
                    }
                    flushingQueue = false
                }
            } label: {
                HStack {
                    Text("Retry sync")
                    if flushingQueue { ProgressView() }
                }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 34)
                .foregroundStyle(MeekerTheme.onAccent)
            }
            .buttonStyle(.borderedProminent)
            .disabled(flushingQueue)
        }
        Button {
            guard !clearingPDFCache else { return }
            clearingPDFCache = true
            Task {
                defer { clearingPDFCache = false }
                _ = await model.clearExportedPDFCache()
                cachedPDFCount = await ResearchPDFExporter.cachedExportFileCountAsync()
            }
        } label: {
            HStack {
                Label("Clear PDF cache", systemImage: "trash")
                Spacer()
                Text("\(cachedPDFCount) file\(cachedPDFCount == 1 ? "" : "s")").foregroundStyle(.secondary)
            }
        }
        .disabled(cachedPDFCount == 0 || clearingPDFCache)
        let backup = SettingsBackup(sessions: model.sessions, actionItems: model.actionItems, preferences: model.preferences)
        ShareLink(item: backup, preview: SharePreview("Meeker backup")) {
            Label("Export backup · JSON", systemImage: "square.and.arrow.up")
        }
        NavigationLink(value: SettingsPage.advanced) {
            Label(SettingsPage.advanced.rawValue, systemImage: SettingsPage.advanced.icon)
        }
        Text("Backups include conversations, actions and preferences. Unsent drafts, cached answers, access tokens and API keys are excluded.")
            .font(.footnote).foregroundStyle(.secondary)
    }

    @ViewBuilder private var advanced: some View {
        DisclosureGroup("Cloud address") { cloudURLTextField }
        Button {
            model.flushPendingCredentialSettingsSave()
            testingConnection = true
            Task {
                await model.checkCloudHealthAndSync()
                testingConnection = false
                model.showToast(model.cloudReachable ? "Synced with Meeker Cloud!" : "Could not reach server — using offline mode.")
            }
        } label: {
            HStack {
                Text("Test & sync")
                Spacer()
                if testingConnection { ProgressView() }
            }
        }
        .disabled(testingConnection)
        DisclosureGroup("OAuth client & Firebase key") { oauthCredentialFields }
        HStack {
            Image(systemName: model.cloudReachable ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(model.cloudReachable ? MeekerTheme.sage : MeekerTheme.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.cloudReachable ? "Connected to Meeker Cloud" : "Offline")
                    .font(.subheadline.weight(.semibold))
                if let cfg = model.cloudConfig {
                    Text("\(cfg.model) · \(cfg.store.capitalized)\(cfg.agentEngineId != nil ? " · Memory Bank" : "")")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Check your cloud address and connection.")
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
                        model.liveSyncConnected ? "Live sync connected" : "Sync Polling",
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
        Section("Pipeline events") {
            if model.adkEvents.isEmpty {
                Text("No events available.").foregroundStyle(.secondary)
            }
            ForEach(model.adkEvents) { event in
                DisclosureGroup {
                    Text(event.summaryText).font(.subheadline).textSelection(.enabled)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(event.author ?? "Orchestrator").font(.headline)
                        if let timestamp = event.timestamp {
                            Text(Date(timeIntervalSince1970: timestamp).formatted())
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        if let error = event.errorCode { Text(error).foregroundStyle(.red) }
                    }
                }
            }
            Button("Refresh") { Task { await model.loadAdkEvents() } }
            Button("Clear log", role: .destructive) { showClearLog = true }
                .disabled(model.adkEvents.isEmpty)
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
            case .infographic: return "Poster theme"
            case .slides: return "Slides theme"
            case .googleDocs: return "Docs theme"
            case .video: return "Video theme"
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
            case .infographic: return "Poster theme"
            case .slides: return "Slides theme"
            case .googleDocs: return "Docs theme"
            case .video: return "Video theme"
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
        return Button {
            MeekerHaptics.lightTap()
            activeThemeSettingTarget = target
        } label: {
            HStack(spacing: 10) {
                Label {
                    Text(target.rowTitle)
                        .lineLimit(1)
                } icon: {
                    Image(systemName: target.iconName)
                        .foregroundStyle(target.iconColor)
                }
                Spacer(minLength: 8)
                VisualThemeSwatchChip(theme: theme, compact: true) {}
                    .fixedSize(horizontal: true, vertical: false)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel("\(target.rowTitle): \(theme.name)")
        .accessibilityHint("Opens the visual theme gallery")
    }

    private enum PermissionBadgeState {
        case granted
        case writeOnly
        case notAsked
        case denied

        var label: String {
            switch self {
            case .granted: return "Allowed"
            case .writeOnly: return "Write only"
            case .notAsked: return "Not asked"
            case .denied: return "Off"
            }
        }

        var color: Color {
            switch self {
            case .granted: return MeekerTheme.sage
            case .notAsked, .writeOnly: return MeekerTheme.amber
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
        case .fullAccess: return .granted
        case .writeOnly: return .writeOnly
        case .denied, .restricted: return .denied
        case .notDetermined: return .notAsked
        @unknown default: return .notAsked
        }
    }

    private var remindersStatus: PermissionBadgeState {
        _ = diagnosticsRefreshTick
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: return .granted
        case .writeOnly: return .writeOnly
        case .denied, .restricted: return .denied
        case .notDetermined: return .notAsked
        @unknown default: return .notAsked
        }
    }

    private var cloudURLTextField: some View {
        TextField("Cloud Run URL (https://...run.app)", text: Binding(
            get: { model.cloudSettings.serverURL },
            set: { newVal in
                model.updateCloudCredentialSetting { $0.serverURL = newVal }
            }
        ))
        .meekerPaste()
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .keyboardType(.URL)
        .onSubmit { model.flushPendingCredentialSettingsSave() }
    }

    @ViewBuilder
    private var oauthCredentialFields: some View {
        SecureField("Google iOS OAuth Client ID", text: Binding(
            get: { model.cloudSettings.googleIosClientId },
            set: { val in
                model.updateCloudCredentialSetting { $0.googleIosClientId = val }
            }
        ))
        .meekerPaste()
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onSubmit { model.flushPendingCredentialSettingsSave() }

        SecureField("Firebase Web API Key (optional)", text: Binding(
            get: { model.cloudSettings.firebaseWebApiKey },
            set: { val in
                model.updateCloudCredentialSetting { $0.firebaseWebApiKey = val }
            }
        ))
        .meekerPaste()
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onSubmit { model.flushPendingCredentialSettingsSave() }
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
        Button(action: openSettings) {
            HStack {
                Label(title, systemImage: icon)
                Spacer()
                PillBadge(status.label, color: status.color)
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title) permission, \(status.label)")
        .accessibilityHint(MeekerPlatform.openSettingsHint)
    }

    private func refreshDiagnostics() {
        diagnosticsRefreshTick += 1
    }

    // MARK: - Custom Brand Kit & Deck Templates Section

    @ViewBuilder private var brandKitSection: some View {
        Toggle("Brand kit", isOn: $brandDraft.enabled)
        if brandDraft.enabled {
            LabeledContent("Name") {
                TextField("Organization", text: $brandDraft.brandName)
                    .meekerPaste()
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.words)
                    .onChange(of: brandDraft.brandName) { _, name in
                        brandDraft.brandName = String(name.prefix(72))
                    }
            }
            HStack {
                if let logo = decodedBrandLogo {
                    Image(uiImage: logo).resizable().scaledToFit().frame(width: 52, height: 52)
                }
                let logoTitle = brandDraft.logoDataUrl == nil ? "Choose logo" : "Change logo"
                PhotosPicker(selection: $selectedLogoItem, matching: .images) {
                    Text(logoTitle)
                }
                if selectedLogoItem != nil { ProgressView() }
                Spacer()
                if brandDraft.logoDataUrl != nil {
                    Button("Remove", role: .destructive) { brandDraft.logoDataUrl = nil }
                }
            }
            .buttonStyle(.borderless)
            ColorPicker("Primary", selection: $brandPrimaryColor, supportsOpacity: false)
                .onChange(of: brandPrimaryColor) { _, value in
                    if let hex = Self.hexFromColor(value) { brandDraft.primaryHex = hex }
                }
            ColorPicker("Secondary", selection: $brandSecondaryColor, supportsOpacity: false)
                .onChange(of: brandSecondaryColor) { _, value in
                    if let hex = Self.hexFromColor(value) { brandDraft.secondaryHex = hex }
                }
            Picker("Deck mode", selection: Binding(
                get: { brandDraft.defaultDeckMode ?? .strategy },
                set: { brandDraft.defaultDeckMode = $0 }
            )) {
                ForEach(SlideDeckMode.allCases) { mode in
                    Text("\(mode.displayName) (\(mode.slideRangeLabel))").tag(mode)
                }
            }
            Menu {
                ForEach(BrandKit.presets, id: \.name) { preset in
                    Button(preset.name) {
                        brandDraft.primaryHex = preset.primary
                        brandDraft.secondaryHex = preset.secondary
                        brandDraft.fontPreset = preset.fontPreset
                        syncBrandColorPickers()
                    }
                }
            } label: {
                Label("Palette presets", systemImage: "paintpalette")
            }
            brandSlideMiniPreview
        } else {
            Text("Use your own logo, colors and deck style in papers, slides and shared links.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var brandSlideMiniPreview: some View {
        let primary = Self.colorFromHex(brandDraft.primaryHex)
        let secondary = Self.colorFromHex(brandDraft.secondaryHex)
        let titleText = brandDraft.brandName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "Meeker Research"
            : brandDraft.brandName
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(titleText.uppercased())
                    .font(.caption2.weight(.bold).monospaced())
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(primary, in: Capsule())
                Spacer()
                Text((brandDraft.defaultDeckMode ?? .strategy).shortName)
                    .font(.caption2.weight(.bold).monospaced())
                    .foregroundStyle(secondary)
            }
            Text("Executive Research Briefing")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
            HStack(spacing: 6) {
                RoundedRectangle(cornerRadius: 2).fill(primary).frame(width: 28, height: 3)
                RoundedRectangle(cornerRadius: 2).fill(secondary).frame(width: 14, height: 3)
            }
            if let logoImg = decodedBrandLogo {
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

    private func syncBrandColorPickers() {
        brandPrimaryColor = Self.colorFromHex(brandDraft.primaryHex)
        brandSecondaryColor = Self.colorFromHex(brandDraft.secondaryHex)
    }

    private func importBrandLogo(from item: PhotosPickerItem) async {
        defer { selectedLogoItem = nil }
        guard let rawData = try? await item.loadTransferable(type: Data.self),
              let uiImage = UIImage(data: rawData) else {
            model.showToast("Could not read selected logo image.")
            return
        }
        // Store at most 256 pixels on either side regardless of display scale.
        let maxDim: CGFloat = 256
        let scale = min(1.0, maxDim / max(1, max(uiImage.size.width, uiImage.size.height)))
        let targetSize = CGSize(width: max(1, uiImage.size.width * scale), height: max(1, uiImage.size.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let renderer = UIGraphicsImageRenderer(size: targetSize, format: format)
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
        brandDraft.logoDataUrl = dataUrl
        MeekerHaptics.lightTap()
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

    nonisolated private static func uiImageFromDataUrl(_ dataUrl: String?) -> UIImage? {
        guard let dataUrl, let comma = dataUrl.firstIndex(of: ",") else { return nil }
        let b64 = String(dataUrl[dataUrl.index(after: comma)...])
        guard let data = Data(base64Encoded: b64) else { return nil }
        return UIImage(data: data)
    }
}
