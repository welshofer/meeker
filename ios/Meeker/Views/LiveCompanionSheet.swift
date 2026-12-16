import MeekerCore
import SwiftUI

/// Full-duplex hands-free Gemini 4 Live Companion sheet.
/// Streams 16kHz PCM voice up, plays 24kHz PCM back with hardware VP-IO AEC + speakerphone echo lock,
/// renders live actions, and toggles upright live camera vision across folded/unfolded iPhone Duo layouts.
struct LiveCompanionSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: MeekerAppModel

    @State private var engine = LiveCompanionEngine()
    @State private var camera = LiveCameraCaptureBridge()
    @State private var textNudge = ""
    @State private var showingTextInput = false
    @State private var connectTask: Task<Void, Never>?

    private var activePulseLevel: Double {
        if engine.isAssistantSpeaking { return max(0.25, engine.assistantAudioLevel) }
        if !engine.isMuted { return max(0.08, engine.userAudioLevel) }
        return 0.04
    }

    private var needsReconnectCTA: Bool {
        switch engine.state {
        case .error, .idle: return true
        case .connecting, .connected: return false
        }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                MeekerTheme.heroGradient.ignoresSafeArea()

                GeometryReader { geo in
                    let w = geo.size.width
                    let h = geo.size.height
                    // Use side-by-side layout on BOTH unfolded Duo (portrait/landscape >= 600pt)
                    // AND folded landscape (>= 500pt wide & landscape) so camera + transcript + dock
                    // never collide or push the transcript off screen.
                    let useSideBySide = (w > h && w >= 500) || w >= 600
                    let isShortHeight = h < 430

                    if useSideBySide {
                        sideBySideLayout(width: w, height: h, compactControls: isShortHeight)
                            .frame(width: w, height: h)
                    } else {
                        portraitLayout(height: h)
                            .frame(width: w, height: h)
                    }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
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
                        HStack(spacing: 5) {
                            Image(systemName: "slider.horizontal.3")
                            Text(model.preferences.voiceName)
                        }
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.white.opacity(0.14), in: Capsule())
                        .foregroundStyle(.white)
                    }
                    .accessibilityLabel("Voice and thinking settings")
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button("End") {
                        endSessionAndDismiss()
                    }
                    .fontWeight(.semibold)
                    .foregroundStyle(.white)
                }
            }
            .toolbarBackground(.hidden, for: .navigationBar)
            .preferredColorScheme(.dark)
            .task {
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
                    let defaultListId = modelRef?.preferences.appleRemindersDefaultListId
                    let result = await EventKitBridge.shared.executeLiveReminderTool(
                        name: tool,
                        args: args,
                        defaultListId: defaultListId
                    )
                    if tool != "list_apple_reminders" {
                        MeekerHaptics.actionApproved()
                        await modelRef?.refreshAppleReminders(promptIfNeeded: false, force: true)
                    }
                    return result
                }
                camera.onJPEGFrame = { [weak engineRef] jpeg in
                    engineRef?.sendVideoFrame(jpeg)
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
                model.handleLiveSessionClosed(liveActions: actionsSnapshot, hadConversation: hadTurns)
            }
        }
    }

    // MARK: - Responsive Form-Factor Layouts (Duo Unfolded + Landscape + Compact Portrait)

    private func sideBySideLayout(width: CGFloat, height: CGFloat, compactControls: Bool) -> some View {
        let spacing: CGFloat = width >= 660 ? 18 : 12
        let horizontalPad: CGFloat = width >= 660 ? 20 : 12
        let verticalPad: CGFloat = compactControls ? 6 : 12
        let leftRatio: CGFloat = width >= 700 ? 0.45 : 0.46
        let leftWidth = max(230, floor((width - horizontalPad * 2 - spacing) * leftRatio))
        let cameraHeight = min(260, max(112, height * (compactControls ? 0.44 : 0.46)))

        return HStack(alignment: .top, spacing: spacing) {
            VStack(spacing: compactControls ? 8 : 12) {
                statusHeader
                liveActionStatusBanner

                if camera.isRunning || camera.isStarting {
                    liveCameraPreviewSection(height: cameraHeight)
                } else {
                    Spacer(minLength: 0)
                    liveOrbSection(compact: compactControls)
                    if !compactControls {
                        duoLiveAudioSignalStrip
                    }
                    Spacer(minLength: 0)
                }

                if let camErr = camera.statusError {
                    cameraErrorPill(camErr)
                }

                Spacer(minLength: 0)
                bottomControlDock(compact: compactControls)
            }
            .frame(width: leftWidth)
            .frame(maxHeight: .infinity)

            VStack(spacing: compactControls ? 8 : 12) {
                HStack {
                    Label("Live Transcript & Actions", systemImage: "text.bubble.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(MeekerTheme.warmGold)
                    Spacer()
                    if !engine.liveActions.isEmpty {
                        Text("\(engine.liveActions.count) action\(engine.liveActions.count == 1 ? "" : "s")")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(.white.opacity(0.12), in: Capsule())
                            .foregroundStyle(.white)
                    }
                }
                transcriptAndActionsFeed
                if showingTextInput {
                    textNudgeBar
                }
            }
            .padding(compactControls ? 12 : 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .stroke(.white.opacity(0.10), lineWidth: 1)
            )
        }
        .padding(.horizontal, horizontalPad)
        .padding(.vertical, verticalPad)
    }

    private func portraitLayout(height: CGFloat) -> some View {
        let cameraHeight = min(216, max(148, height * 0.27))
        return VStack(spacing: 12) {
            statusHeader
            liveActionStatusBanner

            if camera.isRunning || camera.isStarting {
                liveCameraPreviewSection(height: cameraHeight)
            } else {
                liveOrbSection(compact: false)
            }

            if let camErr = camera.statusError {
                cameraErrorPill(camErr)
            }

            transcriptAndActionsFeed
                .frame(maxHeight: .infinity)

            if showingTextInput {
                textNudgeBar
            }
            bottomControlDock(compact: false)
        }
        .padding(.horizontal, 18)
        .padding(.top, 6)
        .padding(.bottom, 16)
    }

    // MARK: - Always-Visible Reconnect / Tool / Interrupt Banner (Works with Camera ON or OFF)

    @ViewBuilder
    private var liveActionStatusBanner: some View {
        if needsReconnectCTA {
            HStack(spacing: 10) {
                Image(systemName: "wifi.exclamationmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.coral)
                Text("Disconnected")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                Button {
                    MeekerHaptics.lightTap()
                    startConnect(preserveTurns: !engine.turns.isEmpty)
                } label: {
                    Label("Reconnect", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.bold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(MeekerTheme.amber, in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(MeekerTheme.coral.opacity(0.18), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(MeekerTheme.coral.opacity(0.4), lineWidth: 1)
            )
        } else if let tool = engine.activeToolLabel {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                    .tint(MeekerTheme.warmGold)
                Text(tool)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MeekerTheme.warmGold)
                    .lineLimit(1)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.white.opacity(0.1), in: Capsule())
        } else if engine.isAssistantSpeaking && engine.isSpeakerphoneRoute {
            Button {
                engine.manualInterrupt()
            } label: {
                Label("Tap to interrupt Meeker", systemImage: "hand.raised.fill")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.white.opacity(0.16), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }

    private func cameraErrorPill(_ message: String) -> some View {
        Label(message, systemImage: "camera.metering.unknown")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(MeekerTheme.warmGold)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.white.opacity(0.1), in: Capsule())
    }

    private var duoLiveAudioSignalStrip: some View {
        let speaking = engine.isAssistantSpeaking
        let level = activePulseLevel
        return HStack(alignment: .center, spacing: 4) {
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
        .background(.white.opacity(0.07), in: Capsule())
        .accessibilityHidden(true)
    }

    private var statusHeader: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 8, height: 8)
            Text(statusSubtitle)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(2)
                .minimumScaleFactor(0.85)
            Spacer(minLength: 4)
            Text(model.preferences.liveThinkingLevel.displayName)
                .font(.caption2.weight(.bold))
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(.white.opacity(0.12), in: Capsule())
                .foregroundStyle(MeekerTheme.warmGold)
                .fixedSize()
        }
    }

    private var statusDotColor: Color {
        switch engine.state {
        case .connected: return engine.isAssistantSpeaking ? MeekerTheme.warmGold : MeekerTheme.sage
        case .connecting: return MeekerTheme.amber
        case .error: return MeekerTheme.coral
        case .idle: return .secondary
        }
    }

    private var statusSubtitle: String {
        switch engine.state {
        case .connecting: return "Connecting to \(engine.activeModel)..."
        case .connected:
            if let tool = engine.activeToolLabel { return tool }
            if engine.isAssistantSpeaking {
                return engine.isSpeakerphoneRoute
                    ? "Meeker is speaking — tap to interrupt"
                    : "Meeker is speaking — interrupt anytime"
            }
            if engine.isMuted { return "Mic muted" }
            return "Listening live · \(engine.activeModel)"
        case .error(let msg): return msg
        case .idle: return "Session paused"
        }
    }

    private func liveCameraPreviewSection(height: CGFloat) -> some View {
        ZStack(alignment: .topLeading) {
            LiveCameraPreviewView(
                session: camera.captureSession,
                device: camera.activeDevice,
                sessionGeneration: camera.sessionGeneration
            ) { angle in
                camera.updateCaptureRotationAngle(angle)
            }
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .stroke(MeekerTheme.warmGold.opacity(0.45), lineWidth: 1.5)
            )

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
                        .fill(engine.state == .connected ? MeekerTheme.amber : .secondary)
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
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                        .padding(8)
                        .background(.black.opacity(0.62), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Flip camera")
            }
            .padding(10)
        }
    }

    private func liveOrbSection(compact: Bool) -> some View {
        let baseOrb: CGFloat = compact ? 74 : 96
        let haloBase: CGFloat = compact ? 86 : 112
        let haloDelta: CGFloat = compact ? 34 : 52
        let frameH: CGFloat = compact ? 116 : 156

        return Button {
            if engine.isAssistantSpeaking {
                engine.manualInterrupt()
            } else if needsReconnectCTA {
                MeekerHaptics.lightTap()
                startConnect(preserveTurns: !engine.turns.isEmpty)
            } else {
                MeekerHaptics.lightTap()
                engine.toggleMute()
            }
        } label: {
            ZStack {
                Circle()
                    .fill((engine.isAssistantSpeaking ? MeekerTheme.warmGold : MeekerTheme.amber).opacity(0.16))
                    .frame(
                        width: haloBase + CGFloat(activePulseLevel * haloDelta),
                        height: haloBase + CGFloat(activePulseLevel * haloDelta)
                    )
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: activePulseLevel)

                Circle()
                    .fill(
                        engine.isAssistantSpeaking
                            ? AnyShapeStyle(LinearGradient(colors: [MeekerTheme.warmGold, MeekerTheme.sage], startPoint: .topLeading, endPoint: .bottomTrailing))
                            : AnyShapeStyle(MeekerTheme.orbGradient)
                    )
                    .frame(width: baseOrb, height: baseOrb)
                    .shadow(color: (engine.isAssistantSpeaking ? MeekerTheme.warmGold : MeekerTheme.amber).opacity(0.45), radius: 20, y: 6)

                if case .connecting = engine.state {
                    ProgressView()
                        .tint(.white)
                        .scaleEffect(compact ? 1.0 : 1.2)
                } else {
                    Image(systemName: engine.isAssistantSpeaking ? "waveform" : (needsReconnectCTA ? "arrow.clockwise" : (engine.isMuted ? "mic.slash.fill" : "mic.fill")))
                        .font(.system(size: compact ? 24 : 32, weight: .semibold))
                        .foregroundStyle(.white)
                }
            }
            .frame(height: frameH)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(engine.isAssistantSpeaking ? "Interrupt Meeker" : (needsReconnectCTA ? "Reconnect Live Companion" : (engine.isMuted ? "Unmute microphone" : "Mute microphone")))
    }

    private var transcriptAndActionsFeed: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !engine.liveActions.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("CONFIRMED ASSIGNMENTS & ACTIONS")
                                .font(.caption2.weight(.bold))
                                .tracking(1.1)
                                .foregroundStyle(MeekerTheme.warmGold)
                            ForEach(engine.liveActions) { item in
                                let isBgRunning = item.isAnyBackgroundJobActive
                                let destinationLabel: String = {
                                    switch item.kind {
                                    case .searchQuery: return "Today → Research"
                                    case .calendarEvent: return "Today → Schedule"
                                    case .task: return "Today → Tasks"
                                    }
                                }()
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack(spacing: 10) {
                                        Image(systemName: item.kind.iconName)
                                            .font(.caption.weight(.bold))
                                            .foregroundStyle(.white)
                                            .frame(width: 26, height: 26)
                                            .background(
                                                (isBgRunning ? MeekerTheme.cobalt : MeekerTheme.amber).opacity(0.42),
                                                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            )
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.title)
                                                .font(.caption.weight(.semibold))
                                                .foregroundStyle(.white)
                                                .lineLimit(2)
                                            if let sched = item.formattedScheduleLabel {
                                                Text(sched)
                                                    .font(.caption2)
                                                    .foregroundStyle(.white.opacity(0.72))
                                            } else if isBgRunning {
                                                Text("Saved in \(destinationLabel) · Safe to leave")
                                                    .font(.caption2)
                                                    .foregroundStyle(.white.opacity(0.76))
                                            } else {
                                                Text("Saved in \(destinationLabel)")
                                                    .font(.caption2)
                                                    .foregroundStyle(.white.opacity(0.68))
                                            }
                                        }
                                        Spacer(minLength: 4)
                                        if isBgRunning {
                                            HStack(spacing: 4) {
                                                ProgressView()
                                                    .controlSize(.mini)
                                                    .tint(MeekerTheme.warmGold)
                                                Text(item.isWhitePaperGenerating ? "Writing" : (item.isGeneratingGoogleSlides ? "Slides" : (item.isGeneratingGoogleSheet ? "Sheet" : "Queued")))
                                            }
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(MeekerTheme.cobalt.opacity(0.32), in: Capsule())
                                            .foregroundStyle(MeekerTheme.warmGold)
                                        } else {
                                            HStack(spacing: 3) {
                                                Image(systemName: "checkmark.circle.fill")
                                                    .font(.system(size: 10, weight: .bold))
                                                Text(item.kind == .searchQuery && item.status == .completed ? "Ready" : item.status.rawValue.capitalized)
                                            }
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 8)
                                            .padding(.vertical, 3)
                                            .background(MeekerTheme.sage.opacity(0.28), in: Capsule())
                                            .foregroundStyle(.white)
                                        }
                                    }

                                    HStack(spacing: 8) {
                                        if isBgRunning {
                                            Text(item.whitePaperStage ?? "Running in cloud — you can close voice or the app")
                                                .font(.caption2)
                                                .foregroundStyle(.white.opacity(0.68))
                                                .lineLimit(1)
                                        }
                                        Spacer(minLength: 4)
                                        Button {
                                            MeekerHaptics.lightTap()
                                            model.navigateToTodayBucket(for: item)
                                            dismiss()
                                        } label: {
                                            HStack(spacing: 3) {
                                                Text(item.kind == .searchQuery ? "Open Research" : "View")
                                                Image(systemName: "arrow.right")
                                                    .font(.system(size: 9, weight: .bold))
                                            }
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .background(.white.opacity(0.14), in: Capsule())
                                            .foregroundStyle(MeekerTheme.warmGold)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(10)
                                .background(.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke((isBgRunning ? MeekerTheme.warmGold : MeekerTheme.sage).opacity(0.32), lineWidth: 1)
                                )
                            }
                        }
                    }

                    if engine.turns.isEmpty && engine.interimUserText.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Just speak naturally—try:")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.white.opacity(0.72))
                            Text("\"What's on my plate today?\"")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.58))
                            Text("\"Schedule a design review with Maya tomorrow at 10:30.\"")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.58))
                            Text("\"Check if the 7-day JR Pass beats point-to-point Shinkansen tickets.\"")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.58))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                        .background(.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    } else {
                        ForEach(engine.turns) { turn in
                            HStack {
                                if turn.role == .user { Spacer(minLength: 32) }
                                Text(turn.text)
                                    .font(.subheadline)
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(
                                        turn.role == .user ? MeekerTheme.amber.opacity(0.35) : .white.opacity(0.11),
                                        in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    )
                                if turn.role == .assistant { Spacer(minLength: 32) }
                            }
                            .id(turn.id)
                        }

                        if !engine.interimUserText.isEmpty {
                            HStack {
                                Spacer(minLength: 32)
                                Text(engine.interimUserText)
                                    .font(.subheadline)
                                    .italic()
                                    .foregroundStyle(.white.opacity(0.75))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 9)
                                    .background(MeekerTheme.amber.opacity(0.2), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }
                            .id("interim-turn")
                        }
                    }
                }
            }
            .onChange(of: engine.turns.count) { _, _ in
                if let last = engine.turns.last {
                    withAnimation(.snappy) { proxy.scrollTo(last.id, anchor: .bottom) }
                }
            }
        }
    }

    private var textNudgeBar: some View {
        HStack(spacing: 8) {
            TextField("Type a quick follow-up...", text: $textNudge)
                .textFieldStyle(.plain)
                .font(.subheadline)
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(.white.opacity(0.12), in: Capsule())
                .onSubmit { submitTextNudge() }

            Button {
                submitTextNudge()
            } label: {
                Image(systemName: "arrow.up.circle.fill")
                    .font(.title2)
                    .foregroundStyle(MeekerTheme.amber)
            }
            .buttonStyle(.plain)
            .disabled(textNudge.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    private func bottomControlDock(compact: Bool) -> some View {
        let btnSize: CGFloat = compact ? 44 : 52
        let gap: CGFloat = compact ? 12 : 18
        let iconFont: Font = compact ? .body : .title3

        return HStack(spacing: gap) {
            Button {
                MeekerHaptics.lightTap()
                engine.toggleMute()
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: engine.isMuted ? "mic.slash.fill" : "mic.fill")
                        .font(iconFont)
                        .frame(width: btnSize, height: btnSize)
                        .background(engine.isMuted ? MeekerTheme.coral : .white.opacity(0.14), in: Circle())
                        .foregroundStyle(.white)
                    Text(engine.isMuted ? "Unmute" : "Mute")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
            .buttonStyle(.plain)

            Button {
                MeekerHaptics.lightTap()
                Task { await toggleCameraMode() }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: camera.isRunning ? "video.fill" : "video.slash.fill")
                        .font(iconFont)
                        .frame(width: btnSize, height: btnSize)
                        .background(camera.isRunning ? MeekerTheme.amber : .white.opacity(0.14), in: Circle())
                        .foregroundStyle(.white)
                    Text(camera.isRunning ? "Cam On" : "Camera")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
            .buttonStyle(.plain)
            .disabled(camera.isStarting)
            .accessibilityLabel(camera.isRunning ? "Turn off live camera vision" : "Turn on live camera vision to show whiteboards or receipts")

            Button {
                MeekerHaptics.lightTap()
                withAnimation(.snappy) { showingTextInput.toggle() }
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "keyboard")
                        .font(iconFont)
                        .frame(width: btnSize, height: btnSize)
                        .background(showingTextInput ? MeekerTheme.amber : .white.opacity(0.14), in: Circle())
                        .foregroundStyle(.white)
                    Text("Type")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
            .buttonStyle(.plain)

            Button {
                MeekerHaptics.lightTap()
                endSessionAndDismiss()
            } label: {
                VStack(spacing: 3) {
                    Image(systemName: "phone.down.fill")
                        .font(iconFont)
                        .frame(width: btnSize, height: btnSize)
                        .background(MeekerTheme.coral, in: Circle())
                        .foregroundStyle(.white)
                    Text("End")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.white.opacity(0.8))
                }
            }
            .buttonStyle(.plain)
        }
        .padding(.top, compact ? 2 : 6)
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
        guard !trimmed.isEmpty else { return }
        guard trimmed.utf16.count <= 50_000 else {
            model.showToast("Please split this message into smaller parts.")
            return
        }
        engine.sendTextNudge(trimmed)
        textNudge = ""
    }

    private func startConnect(preserveTurns: Bool) {
        connectTask?.cancel()
        connectTask = Task { [model, engine, camera] in
            let calSnapshot = await EventKitBridge.shared.fetchUpcomingCalendarSnapshot(daysBack: 1, daysAhead: 14)
            let remSnapshot = await EventKitBridge.shared.fetchRemindersSnapshotForLive(
                defaultListId: model.preferences.appleRemindersDefaultListId,
                promptIfNeeded: model.preferences.syncAppleReminders
            )
            guard !Task.isCancelled else { return }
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
