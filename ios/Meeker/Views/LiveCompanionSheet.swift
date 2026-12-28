import AVFoundation
import MeekerCore
import SwiftUI

/// Full-duplex hands-free Gemini 4 Live Companion sheet.
/// Streams 16kHz PCM voice up, plays 24kHz PCM back with hardware VP-IO AEC + speakerphone echo lock,
/// renders live actions, and toggles upright live camera vision across folded/unfolded iPhone Duo layouts.
struct LiveCompanionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: MeekerAppModel
    var tutorialContext: LiveTutorialContext? = nil
    var initialAutoStartCamera: Bool = false

    @State private var engine = LiveCompanionEngine()
    @State private var camera = LiveCameraCaptureBridge()
    #if DEBUG
    @State private var fixtureWidth: CGFloat?
    #endif
    @State private var textNudge = ""
    @FocusState private var typing: Bool
    @State private var connectedOnce = false
    @State private var reconnected = false
    @State private var preparingConnection = true
    @State private var connectTask: Task<Void, Never>?
    @State private var closedByAccountBoundary = false

    private var needsReconnectCTA: Bool {
        switch engine.state {
        case .error, .idle: return true
        case .connecting, .connected: return false
        }
    }

    private var hasConversation: Bool {
        !engine.turns.isEmpty || !engine.interimUserText.isEmpty || !engine.liveActions.isEmpty
    }

    private var showingCamera: Bool { camera.isRunning || camera.isStarting }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                let size = geometry.size
                if size.width >= 600 || (verticalSizeClass == .compact && size.width >= 500) {
                    sideBySide(height: size.height)
                } else {
                    portrait(height: size.height)
                }
            }
            #if DEBUG
            .frame(maxWidth: fixtureWidth ?? .infinity)
            #endif
            .background(MeekerTheme.canvas.ignoresSafeArea())
            .navigationTitle(tutorialContext != nil ? "Live Socratic Tutor" : (hasConversation ? "Live conversation" : "Talk live"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                #if DEBUG
                // The Duo simulator can change orientation without resizing its window.
                if let fixtureWidth {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Resize preview") {
                            self.fixtureWidth = fixtureWidth.isInfinite ? 390 : .infinity
                        }
                    }
                }
                #endif
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { typing = false }
                }
                ToolbarItem(placement: .topBarLeading) {
                    Button(action: endSessionAndDismiss) {
                        Image(systemName: "chevron.left").foregroundStyle(.primary)
                    }
                    .accessibilityLabel("End live conversation and return")
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .onChange(of: engine.state) { _, state in
                if state == .connected {
                    reconnected = connectedOnce
                    connectedOnce = true
                } else {
                    reconnected = false
                }
            }
            .task(id: reconnected) {
                if reconnected {
                    try? await Task.sleep(for: .seconds(3))
                    if !Task.isCancelled { reconnected = false }
                }
            }
            .task {
                #if DEBUG
                if model.isUITest && (ProcessInfo.processInfo.arguments.contains("--live-camera-fixture")
                    || ProcessInfo.processInfo.arguments.contains("--live-math-fixture")) {
                    // Exercise the real preview hierarchy without a camera, microphone or network.
                    fixtureWidth = 390
                    preparingConnection = false
                    engine.state = .connected
                    engine.cameraEnabled = true
                    camera.isRunning = true
                    camera.preview.isAccessibilityElement = true
                    camera.preview.accessibilityIdentifier = "live.preview"
                    camera.preview.accessibilityValue = UUID().uuidString
                    if ProcessInfo.processInfo.arguments.contains("--live-math-fixture") {
                        engine.turns = [
                            LiveTranscriptTurn(role: .user, text: "Could you solve this quadratic equation step by step?"),
                            LiveTranscriptTurn(
                                role: .assistant,
                                text: "To factor $y = x^2 - 8x + 15$, set $y = 0$ and find two numbers that multiply to 15 and add to -8."
                            ),
                            LiveTranscriptTurn(
                                role: .assistant,
                                text: "",
                                mathExpression: LiveMathExpression(
                                    title: "Solving a Quadratic Equation",
                                    problemLatex: #"y = x^2 - 8x + 15"#,
                                    resultLatex: #"x = 3 \quad \text{or} \quad x = 5"#,
                                    steps: [
                                        LiveMathStep(
                                            explanation: "Set y equal to zero to find the roots.",
                                            latex: #"x^2 - 8x + 15 = 0"#
                                        ),
                                        LiveMathStep(
                                            explanation: "Factor using −3 and −5 (multiply to 15, add to −8).",
                                            latex: #"(x - 3)(x - 5) = 0"#
                                        ),
                                        LiveMathStep(
                                            explanation: "Set each factor equal to zero.",
                                            latex: #"x - 3 = 0 \quad \text{or} \quad x - 5 = 0"#
                                        ),
                                    ],
                                    note: "Roots verified by substituting back into the original quadratic."
                                )
                            ),
                        ]
                    }
                    return
                }
                #endif
                let modelRef = model
                let engineRef = engine
                engine.onActionUpsert = { [weak modelRef] item in
                    modelRef?.applyLiveActionUpsert(item)
                }
                engine.onSessionSaved = { [weak modelRef] session in
                    modelRef?.applyLiveSavedSession(session)
                }
                engine.onSessionSaveFailed = { [weak modelRef] in
                    modelRef?.showToast("Couldn’t save the last part of this conversation to Memory.")
                }
                engine.onDeviceToolRequest = { [weak modelRef] tool, args in
                    guard let modelRef, modelRef.preferences.syncAppleReminders else {
                        return [
                            "ok": false,
                            "status": "error",
                            "error": "Apple Reminders sync is turned off in Meeker Settings.",
                        ]
                    }
                    let defaultListId = modelRef.preferences.appleRemindersDefaultListId
                    let result = await EventKitBridge.shared.executeLiveReminderTool(
                        name: tool,
                        args: args,
                        defaultListId: defaultListId
                    )
                    if tool != "list_apple_reminders" {
                        MeekerHaptics.actionApproved()
                        await modelRef.refreshAppleReminders(promptIfNeeded: false, force: true)
                    }
                    return result
                }
                camera.onJPEGFrame = { [weak engineRef] jpeg in
                    engineRef?.sendVideoFrame(jpeg)
                }
                if (tutorialContext?.autoStartCamera == true || initialAutoStartCamera) && !camera.isRunning {
                    let started = await camera.start()
                    engine.cameraEnabled = started
                }
                startConnect(preserveTurns: false)
            }
            .onDisappear {
                let actionsSnapshot = engine.liveActions
                let hadTurns = !engine.turns.isEmpty || !actionsSnapshot.isEmpty
                connectTask?.cancel()
                connectTask = nil
                camera.stop()
                camera.tearDownObservers()
                engine.stop()
                if !closedByAccountBoundary {
                    model.handleLiveSessionClosed(liveActions: actionsSnapshot, hadConversation: hadTurns)
                }
            }
            .onChange(of: model.accountBoundaryToken) { _, _ in
                closedByAccountBoundary = true
                connectTask?.cancel()
                connectTask = nil
                engine.onActionUpsert = nil
                engine.onSessionSaved = nil
                engine.onSessionSaveFailed = nil
                engine.onDeviceToolRequest = nil
                camera.onJPEGFrame = nil
                camera.stop()
                camera.tearDownObservers()
                engine.stop()
                dismiss()
            }
        }
    }

    private var voiceMenu: some View {
        Menu {
            Section("Voice") {
                ForEach(MeekerVoicePreset.curated) { preset in
                    Button {
                        model.updatePreferences { $0.voiceName = preset.name }
                        startConnect(preserveTurns: true)
                    } label: {
                        Label(
                            "\(preset.name) · \(preset.tagline)",
                            systemImage: model.preferences.voiceName == preset.name ? "checkmark" : "waveform"
                        )
                    }
                }
            }
            Section("Thinking Depth") {
                ForEach(LiveThinkingLevel.allCases) { lvl in
                    Button {
                        model.updatePreferences { $0.liveThinkingLevel = lvl }
                        startConnect(preserveTurns: true)
                    } label: {
                        Label(
                            lvl.displayName,
                            systemImage: model.preferences.liveThinkingLevel == lvl ? "checkmark" : "brain"
                        )
                    }
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text("\(model.preferences.voiceName) · \(model.preferences.liveThinkingLevel.displayName)")
                Image(systemName: "chevron.down")
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(MeekerTheme.field, in: Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Voice and thinking")
        .accessibilityValue("\(model.preferences.voiceName), \(model.preferences.liveThinkingLevel.displayName)")
        .accessibilityHint("Changing a setting reconnects the conversation.")
    }

    @ViewBuilder
    private var tutorialFocusBanner: some View {
        if let ctx = tutorialContext {
            let focus = engine.tutorialFocus
            let label = focus?.numberLabel ?? ctx.problemLabel ?? "Active Tutorial"
            let title = focus?.shortTitle.isEmpty == false ? focus!.shortTitle : (ctx.problemTitle ?? ctx.tutorialTitle)
            let activeStatus = focus?.status ?? .unreviewed
            let activeProblemId = focus?.problemId ?? ctx.problemId
            let activeVariantId = focus?.variantId.isEmpty == false ? focus?.variantId : ctx.variantId

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: "graduationcap.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(TutorialStudioPalette.teal)
                    Text(label)
                        .font(.caption.weight(.heavy))
                        .foregroundStyle(TutorialStudioPalette.teal)
                    Text("· \(title)")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Button {
                        MeekerHaptics.lightTap()
                        engine.sendTextNudge("Let's move to the next problem in this tutorial.")
                    } label: {
                        Text("Next")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3.5)
                            .background(TutorialStudioPalette.teal.opacity(0.14), in: Capsule())
                            .foregroundStyle(TutorialStudioPalette.teal)
                    }
                    .buttonStyle(.plain)
                }

                if let activeProblemId, !activeProblemId.isEmpty {
                    HStack(spacing: 6) {
                        ForEach([TutorialProblemMasteryStatus.mastered, .revisit, .stuck], id: \.self) { st in
                            let selected = activeStatus == st
                            let tint: Color = st == .mastered ? .green : (st == .revisit ? .orange : .red)
                            Button {
                                MeekerHaptics.lightTap()
                                let nextStatus: TutorialProblemMasteryStatus = selected ? .unreviewed : st
                                Task {
                                    _ = try? await model.updateTutorialProblemProgress(
                                        reportId: ctx.reportId,
                                        variantId: activeVariantId,
                                        problemId: activeProblemId,
                                        status: nextStatus
                                    )
                                    engine.tutorialFocus = LiveTutorialFocusUpdate(
                                        reportId: ctx.reportId,
                                        variantId: activeVariantId ?? "",
                                        problemId: activeProblemId,
                                        numberLabel: label,
                                        shortTitle: title,
                                        topicTag: focus?.topicTag ?? "",
                                        status: nextStatus,
                                        note: focus?.note
                                    )
                                }
                            } label: {
                                Label(st.label, systemImage: st.iconName)
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(selected ? tint : tint.opacity(0.12), in: Capsule())
                                    .foregroundStyle(selected ? .white : tint)
                            }
                            .buttonStyle(.plain)
                        }
                        Spacer(minLength: 0)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(TutorialStudioPalette.teal.opacity(0.28), lineWidth: 1)
            )
        }
    }

    private func portrait(height: CGFloat) -> some View {
        VStack(spacing: 10) {
            if height > 310 { voiceMenu }
            connectionStatus
            tutorialFocusBanner
            GeometryReader { available in
                let room = available.size.height
                VStack(spacing: 10) {
                    if room < 54 {
                        Color.clear
                    } else if showingCamera {
                        liveCameraPreviewSection(height: max(1, room * (hasConversation ? 0.55 : 1)))
                    } else if hasConversation {
                        if room > 210 { liveOrb(compact: true) }
                    } else {
                        Spacer(minLength: 0)
                        liveOrb(compact: room < 300)
                        if room > 95 {
                            Text(activity)
                                .font(.title.bold())
                                .multilineTextAlignment(.center)
                                .padding(.top, room > 320 ? 20 : 4)
                                .accessibilityAddTraits(.updatesFrequently)
                        }
                        Spacer(minLength: 0)
                    }
                    if hasConversation && room >= 54 { transcriptAndActionsFeed }
                }
                .frame(width: available.size.width, height: room)
            }
            textNudgeBar
            controlDock(compact: height < 440)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 12)
    }

    // Unfolded Duo and compact landscape keep the camera separate from the transcript.
    private func sideBySide(height: CGFloat) -> some View {
        let compact = height < 430
        return HStack(spacing: 14) {
            VStack(spacing: 8) {
                ScrollView {
                    VStack(spacing: 8) {
                        voiceMenu
                        connectionStatus
                        tutorialFocusBanner
                        if showingCamera {
                            liveCameraPreviewSection(height: max(112, height * (compact ? 0.45 : 0.54)))
                        } else {
                            liveOrb(compact: compact)
                            Text(activity).font(compact ? .headline : .title2.bold())
                            if !compact { duoLiveAudioSignalStrip }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                controlDock(compact: compact)
            }
            .frame(maxWidth: .infinity)
            Divider()
            VStack(spacing: 8) {
                Text("Conversation").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                transcriptAndActionsFeed
                textNudgeBar
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, compact ? 4 : 16)
    }

    private var activity: String {
        if preparingConnection { return "Connecting…" }
        switch engine.state {
        case .connecting: return connectedOnce ? "Reconnecting…" : "Connecting…"
        case .connected:
            if engine.isAssistantSpeaking { return "Speaking" }
            return engine.isMuted ? "Mic muted" : "Listening"
        case .error, .idle: return "Disconnected"
        }
    }

    @ViewBuilder private var connectionStatus: some View {
        if needsReconnectCTA && !preparingConnection {
            VStack(spacing: 6) {
                if case .error(let message) = engine.state {
                    Text(message).font(.subheadline).foregroundStyle(.secondary).lineLimit(4)
                }
                Button {
                    startConnect(preserveTurns: connectedOnce || hasConversation)
                } label: {
                    Label("Reconnect", systemImage: "arrow.clockwise")
                        .foregroundStyle(MeekerTheme.onAccent)
                }
                .buttonStyle(.borderedProminent)
            }
        } else if let tool = engine.activeToolLabel {
            HStack {
                ProgressView().controlSize(.small)
                Text(tool).font(.subheadline.weight(.medium))
            }
        } else if reconnected {
            Label("Reconnected", systemImage: "checkmark.circle.fill")
                .font(.subheadline).foregroundStyle(MeekerTheme.sage)
                .padding(.horizontal, 12).padding(.vertical, 6)
                .background(MeekerTheme.sage.opacity(0.1), in: Capsule())
        } else if hasConversation || showingCamera {
            Text(activity).font(.footnote).foregroundStyle(.secondary)
        }
        if let error = camera.statusError {
            Label(error, systemImage: "video.slash").font(.footnote).foregroundStyle(.secondary)
        }
        if (needsReconnectCTA && AVAudioApplication.shared.recordPermission == .denied)
            || (camera.statusError != nil && AVCaptureDevice.authorizationStatus(for: .video) == .denied) {
            if let url = URL(string: UIApplication.openSettingsURLString) {
                Link(MeekerPlatform.openSettingsTitle, destination: url).frame(minHeight: 44)
            }
        }
    }

    private var duoLiveAudioSignalStrip: some View {
        LiveCompanionAudioSignalStrip(engine: engine, reduceMotion: reduceMotion)
    }

    private func liveCameraPreviewSection(height: CGFloat) -> some View {
        ZStack(alignment: .bottomTrailing) {
            LiveCameraPreviewView(preview: camera.preview)
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background(Color.black)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

            if camera.isStarting || camera.isInterrupted {
                ZStack {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .fill(.black.opacity(0.55))
                    VStack(spacing: 6) {
                        ProgressView().tint(.white)
                        Text(camera.isInterrupted ? "Adjusting camera for display..." : "Starting camera...")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: height)
            }

            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(engine.state == .connected ? MeekerTheme.sage : .secondary)
                        .frame(width: 7, height: 7)
                    Text(engine.state == .connected ? "Meeker can see this" : "Camera preview")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(.white)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(.black.opacity(0.62), in: Capsule())

                Spacer()

                Button {
                    MeekerHaptics.lightTap()
                    Task { await camera.flipCamera() }
                } label: {
                    Image(systemName: "arrow.triangle.2.circlepath.camera.fill")
                        .font(.title3)
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(.black.opacity(0.62), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Flip camera")
            }
            .padding(10)
        }
    }

    private func liveOrb(compact: Bool) -> some View {
        LiveCompanionOrbButton(
            engine: engine,
            compact: compact,
            preparingConnection: preparingConnection,
            needsReconnectCTA: needsReconnectCTA,
            onReconnect: { startConnect(preserveTurns: connectedOnce || hasConversation) }
        )
    }

    private var transcriptAndActionsFeed: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    if !hasConversation {
                        Text("Ask about your day, schedule an event or start a project.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(engine.turns) { turn in
                        if let math = turn.mathExpression {
                            MathExpressionCardView(expression: math)
                        } else if let image = turn.generatedImage {
                            LiveImageCardView(generatedImage: image)
                        } else if turn.role == .assistant && MathMLRenderer.containsRenderableMath(turn.text) {
                            LiveMathProseTurnView(text: turn.text)
                        } else {
                            let user = turn.role == .user
                            Text(user ? "“\(turn.text)”" : turn.text)
                                .font(user ? .headline : .body)
                                .textSelection(.enabled)
                                .accessibilityLabel("\(user ? "You" : "Meeker"), \(turn.text)")
                        }
                    }
                    if !engine.interimUserText.isEmpty {
                        Text(engine.interimUserText).foregroundStyle(.secondary)
                    }
                    ForEach(engine.liveActions) { action in
                        let current = model.actionItems.first { $0.id == action.id } ?? action
                        if current.status != .dismissed { actionRow(current) }
                    }
                    Color.clear.frame(height: 1).id("latest")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 12)
            }
            .scrollDismissesKeyboard(.interactively)
            .onAppear {
                if hasConversation {
                    proxy.scrollTo("latest", anchor: .bottom)
                }
            }
            .onChange(of: engine.turns.count + engine.liveActions.count) { _, _ in
                withAnimation(reduceMotion ? nil : .snappy) {
                    proxy.scrollTo("latest", anchor: .bottom)
                }
            }
        }
    }

    private func actionRow(_ item: ActionItem) -> some View {
        let job = model.activeResearchJobBanner(for: item)
        let active = job != nil || item.isAnyBackgroundJobActive
        let pending = !active && item.status == .pending
        let destination = pending ? "Review in Capture" : (item.kind == .searchQuery ? "View project" : "View in Today")
        return VStack(alignment: .leading, spacing: 12) {
            Divider()
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: item.kind.iconName).font(.title3)
                VStack(alignment: .leading, spacing: 8) {
                    Text(item.title).font(.headline)
                    if active {
                        if let progress = job?.progress {
                            ProgressView(value: Double(min(100, max(0, progress))), total: 100)
                        } else {
                            ProgressView().controlSize(.small)
                        }
                        if let stage = job?.stage ?? item.whitePaperStage {
                            Text(stage).font(.subheadline)
                        }
                        Text("Continues when you leave.").font(.subheadline).foregroundStyle(.secondary)
                    } else {
                        Text(item.formattedScheduleLabel ?? item.status.rawValue.capitalized)
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Button {
                        model.navigateToTodayBucket(for: item)
                        endSessionAndDismiss()
                    } label: {
                        HStack {
                            Text(destination)
                            Image(systemName: "chevron.right").font(.caption)
                        }
                        .font(.subheadline.weight(.semibold))
                        .frame(minHeight: 44)
                    }
                    .accessibilityHint("Ends the live conversation and opens \(item.title).")
                }
            }
        }
    }

    private var textNudgeBar: some View {
        HStack(spacing: 8) {
            TextField("Type a message", text: $textNudge)
                .focused($typing)
                .accessibilityLabel("Message Meeker")
                .submitLabel(.send)
                .onSubmit(submitTextNudge)
                .meekerPaste()
            if !textNudge.isEmpty {
                let canSend = engine.state == .connected && !textNudge.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                Button(action: submitTextNudge) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                        .foregroundStyle(canSend ? MeekerTheme.amber : .secondary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .opacity(canSend ? 1.0 : 0.38)
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .accessibilityLabel("Send message")
                .disabled(!canSend)
            }
        }
        .padding(.leading, 18).padding(.trailing, 6)
        .frame(minHeight: 44)
        .background(MeekerTheme.field, in: Capsule())
    }

    private func controlDock(compact: Bool) -> some View {
        HStack(spacing: 6) {
            control(engine.isMuted ? "Unmute" : "Mute", icon: engine.isMuted ? "mic" : "mic.slash.fill",
                    compact: compact, color: engine.isMuted ? MeekerTheme.amber : nil,
                    foreground: engine.isMuted ? MeekerTheme.onAccent : nil) {
                MeekerHaptics.lightTap()
                engine.toggleMute()
            }
            .disabled(preparingConnection || engine.state != .connected)
            control("Camera", icon: camera.isRunning ? "video.fill" : "video", compact: compact,
                    color: camera.isRunning ? MeekerTheme.amber : nil,
                    foreground: camera.isRunning ? MeekerTheme.onAccent : nil) {
                MeekerHaptics.lightTap()
                Task { await toggleCameraMode() }
            }
            .disabled(camera.isStarting)
            .accessibilityLabel(camera.isRunning ? "Turn off camera" : "Turn on camera and share video")
            control("Interrupt", icon: "pause", compact: compact) { engine.manualInterrupt() }
                .disabled(!engine.isAssistantSpeaking)
            control("End", icon: "phone.down.fill", compact: compact, color: .red, foreground: .white) {
                MeekerHaptics.lightTap()
                endSessionAndDismiss()
            }
        }
        .padding(.top, compact ? 0 : 10)
    }

    private func control(_ label: String, icon: String, compact: Bool, color: Color? = nil, foreground: Color? = nil, action: @escaping () -> Void) -> some View {
        LiveDockControlButton(
            label: label,
            icon: icon,
            compact: compact,
            color: color,
            foreground: foreground,
            action: action
        )
    }

    private func endSessionAndDismiss() {
        connectTask?.cancel()
        connectTask = nil
        camera.stop()
        camera.tearDownObservers()
        engine.stop()
        dismiss()
    }

    private func submitTextNudge() {
        let trimmed = textNudge.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, engine.state == .connected else { return }
        guard trimmed.utf16.count <= 50_000 else {
            model.showToast("Please split this message into smaller parts.")
            return
        }
        typing = false
        engine.sendTextNudge(trimmed)
        textNudge = ""
    }

    private func startConnect(preserveTurns: Bool) {
        connectTask?.cancel()
        preparingConnection = true
        let syncCalendar = model.preferences.syncAppleCalendar
        let syncReminders = model.preferences.syncAppleReminders
        let defaultReminderListId = model.preferences.appleRemindersDefaultListId
        connectTask = Task { [model, engine, camera] in
            struct SnapshotBox<Value>: @unchecked Sendable { let value: Value }
            let calTask = Task { @MainActor () -> SnapshotBox<(events: [[String: Any]], calendarNames: [String])> in
                if syncCalendar {
                    return SnapshotBox(value: await EventKitBridge.shared.fetchUpcomingCalendarSnapshot(daysBack: 1, daysAhead: 14))
                }
                return SnapshotBox(value: (events: [], calendarNames: []))
            }
            let remTask = Task { @MainActor () -> SnapshotBox<(reminders: [[String: Any]], lists: [[String: Any]], defaultListName: String?)> in
                if syncReminders {
                    return SnapshotBox(value: await EventKitBridge.shared.fetchRemindersSnapshotForLive(
                        defaultListId: defaultReminderListId,
                        promptIfNeeded: true
                    ))
                }
                return SnapshotBox(value: (reminders: [], lists: [], defaultListName: nil))
            }
            defer {
                calTask.cancel()
                remTask.cancel()
            }
            let calSnapshot = await calTask.value.value
            let remSnapshot = await remTask.value.value
            guard !Task.isCancelled else { return }
            preparingConnection = false
            await engine.start(
                requestProvider: { forceRefresh in
                    try await model.prepareLiveWebSocketRequest(forceRefresh: forceRefresh)
                },
                voiceName: model.preferences.voiceName,
                thinkingLevel: model.preferences.liveThinkingLevel,
                timeZone: TimeZone.current.identifier,
                cameraEnabled: camera.isRunning,
                deviceCalendarEvents: calSnapshot.events,
                deviceCalendarNames: calSnapshot.calendarNames,
                deviceReminders: remSnapshot.reminders,
                deviceReminderLists: remSnapshot.lists,
                defaultReminderListName: remSnapshot.defaultListName,
                tutorialContext: tutorialContext,
                preserveTurns: preserveTurns
            )
        }
    }

    private func toggleCameraMode() async {
        if camera.isRunning {
            camera.stop()
            engine.setCameraEnabled(false)
        } else {
            let started = await camera.start()
            engine.setCameraEnabled(started)
        }
    }
}

/// Isolated leaf view that observes 15Hz `assistantAudioLevel` / `userAudioLevel` updates
/// without invalidating `LiveCompanionSheet.body` or re-rendering `transcriptAndActionsFeed`.
private struct LiveCompanionOrbButton: View {
    let engine: LiveCompanionEngine
    let compact: Bool
    let preparingConnection: Bool
    let needsReconnectCTA: Bool
    let onReconnect: () -> Void

    private var activePulseLevel: Double {
        if engine.isAssistantSpeaking { return max(0.25, engine.assistantAudioLevel) }
        if !engine.isMuted { return max(0.08, engine.userAudioLevel) }
        return 0.04
    }

    var body: some View {
        Button {
            if engine.isAssistantSpeaking {
                engine.manualInterrupt()
            } else if needsReconnectCTA {
                onReconnect()
            } else {
                engine.toggleMute()
            }
        } label: {
            if compact {
                VoiceOrb(diameter: 48, level: activePulseLevel, animated: true)
            } else {
                VoiceOrb(diameter: 170, level: activePulseLevel)
            }
        }
        .buttonStyle(.plain)
        .disabled(preparingConnection || engine.state == .connecting)
        .accessibilityLabel(engine.isAssistantSpeaking ? "Interrupt Meeker" : (needsReconnectCTA ? "Reconnect" : (engine.isMuted ? "Unmute" : "Mute")))
    }
}

/// Isolated leaf view for the live audio level equalizer bars so meter ticks never trigger feed re-renders.
private struct LiveCompanionAudioSignalStrip: View {
    let engine: LiveCompanionEngine
    let reduceMotion: Bool

    private var activePulseLevel: Double {
        if engine.isAssistantSpeaking { return max(0.25, engine.assistantAudioLevel) }
        if !engine.isMuted { return max(0.08, engine.userAudioLevel) }
        return 0.04
    }

    var body: some View {
        let speaking = engine.isAssistantSpeaking
        let level = activePulseLevel
        HStack(alignment: .center, spacing: 4) {
            ForEach(0..<18, id: \.self) { idx in
                let centerDist = abs(Double(idx) - 8.5) / 8.5
                let envelope = max(0.22, 1.0 - centerDist * 0.72)
                let barHeight = max(6, CGFloat(level * envelope * 38))
                Capsule()
                    .fill(speaking ? MeekerTheme.warmGold : MeekerTheme.amber)
                    .frame(width: 4, height: barHeight)
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: level)
            }
        }
        .frame(height: 40)
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(MeekerTheme.field, in: Capsule())
        .accessibilityHidden(true)
    }
}

private struct LiveDockControlButton: View {
    @Environment(\.isEnabled) private var isEnabled
    let label: String
    let icon: String
    let compact: Bool
    let color: Color?
    let foreground: Color?
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.title3)
                    .frame(width: compact ? 44 : 50, height: compact ? 44 : 50)
                    .foregroundStyle(foreground ?? (color == nil ? Color.primary : MeekerTheme.onAccent))
                    .background(color ?? MeekerTheme.field, in: Circle())
                if !compact {
                    Text(label)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .opacity(isEnabled ? 1.0 : 0.38)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(label)
    }
}
