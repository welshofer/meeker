import MeekerCore
import QuickLook
import SwiftUI
import UIKit

struct CaptureView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: MeekerAppModel
    @State private var editingItem: ActionItem?
    @State private var showFlaggedWordSheet = false
    @State private var showProofreadDiffs = false
    @State private var isApprovingSessionItems = false
    @State private var exportedPDFURL: URL?
    @State private var showingLiveCompanion = false
    @State private var showingMeetingMode = false
    @FocusState private var editorFocused: Bool

    private let samplePrompts = [
        "Remind me to renew my passport by Friday, schedule dentist tomorrow at 3pm, and look up best matcha in Kyoto",
        "Add team roadmap review Thursday from 2pm to 3pm on my calendar and remind me to email Sarah the deck before noon",
        "I need to water the plants today, book flights for next weekend, and find out how long the ferry to Bainbridge takes",
    ]

    private var flaggedTokens: [WordToken] {
        (model.proofResult?.words ?? []).filter(\.isFlagged)
    }

    private var appliedCorrections: [TranscriptCorrection] {
        model.proofResult?.meaningfulCorrections ?? []
    }

    var body: some View {
        NavigationStack {
            DuoSplitContainer(
                primaryRatio: 0.43,
                minSplitWidth: 620,
                supportsTabletopFlip: true,
                spacing: 14
            ) {
                duoAudioStudioPane
            } secondary: {
                duoTranscriptAndActionsPane
            } compact: {
                compactCaptureScroll
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle("Meeker")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        ForEach(AutonomyMode.allCases) { mode in
                            Button {
                                model.updatePreferences { $0.autonomyMode = mode }
                            } label: {
                                Label(mode.displayName, systemImage: mode.iconName)
                            }
                        }
                    } label: {
                        PillBadge(
                            model.preferences.autonomyMode.displayName,
                            systemImage: model.preferences.autonomyMode.iconName,
                            color: MeekerTheme.amber
                        )
                    }
                }

                ToolbarItemGroup(placement: .topBarTrailing) {
                    if !model.transcript.isEmpty {
                        Button {
                            model.archiveAndStartNewSession()
                        } label: {
                            Label("New", systemImage: "plus")
                                .labelStyle(.titleAndIcon)
                                .font(.subheadline.weight(.semibold))
                        }
                        .accessibilityLabel("Archive and start new session")

                        Menu {
                            Button {
                                let title = model.sessions.first(where: { $0.id == model.activeSessionId })?.title ?? "Voice Capture"
                                if let url = try? ResearchPDFExporter.exportSessionPDF(
                                    title: title,
                                    transcript: model.transcript,
                                    liveSummary: model.liveSummary,
                                    ideasSummary: model.ideasSummary,
                                    actionItems: model.activeSessionItems,
                                    compaction: model.compaction,
                                    style: model.preferences.reportStyle
                                ) {
                                    MeekerHaptics.actionApproved()
                                    exportedPDFURL = url
                                }
                            } label: {
                                Label("Export Session PDF", systemImage: "doc.richtext")
                            }

                            ShareLink(item: model.activeSessionMarkdown) {
                                Label("Share Markdown", systemImage: "square.and.arrow.up")
                            }

                            Button {
                                Task { await model.saveNotesToDrive() }
                            } label: {
                                Label(
                                    model.isSavingDrive ? "Saving to Google Drive..." : "Save to Google Drive",
                                    systemImage: model.isSavingDrive ? "icloud.and.arrow.up.fill" : "icloud.and.arrow.up"
                                )
                            }
                            .disabled(model.isSavingDrive)

                            Divider()

                            Button(role: .destructive) {
                                model.clearCurrentCapture()
                            } label: {
                                Label("Clear Capture", systemImage: "trash")
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle")
                        }
                        .accessibilityLabel("Session actions")
                    }
                }

                ToolbarItemGroup(placement: .keyboard) {
                    if !model.transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Button {
                            editorFocused = false
                            Task { await model.runPipelineNow(forcePlan: true) }
                        } label: {
                            Label("Analyze", systemImage: "sparkles")
                                .font(.caption.weight(.semibold))
                        }
                        .tint(MeekerTheme.amber)
                    }
                    Spacer()
                    Button("Done") {
                        editorFocused = false
                    }
                    .fontWeight(.semibold)
                }
            }
            .sheet(item: $editingItem) { item in
                EditActionSheet(item: item, onSave: { edited in
                    model.saveEditedAction(edited)
                }, onDelete: {
                    model.dismissAction(item)
                })
            }
            .fullScreenCover(isPresented: $showingLiveCompanion) {
                LiveCompanionSheet(model: model)
            }
            .sheet(isPresented: $showingMeetingMode) {
                MeetingModeSheet(model: model)
            }
            .quickLookPreview($exportedPDFURL)
        }
    }

    private var compactCaptureScroll: some View {
        ScrollView {
            VStack(spacing: 16) {
                if !model.speech.isRecording && model.transcript.isEmpty {
                    GuestSyncBanner(model: model)
                }
                voiceOrbHero
                if let undoSnap = model.undoableCapture {
                    undoClearBanner(undoSnap)
                }
                transcriptCard
                if !appliedCorrections.isEmpty {
                    proofreadCorrectionsBar
                }
                if !flaggedTokens.isEmpty {
                    flaggedWordsBar
                }
                if !model.liveSummary.isEmpty || model.busySummary {
                    notesCard
                }
                if !model.ideasSummary.isEmpty {
                    mainIdeasCard
                }
                extractedActionsSection
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
    }

    // MARK: - iPhone Duo Wide / Landscape Two-Pane Studio

    /// Left pane on unfolded iPhone Duo: Voice Capture Orb, dedicated live stereo audio signal meter,
    /// ADK status badges, Live Companion launch pill, and compact structured takeaways below.
    private var duoAudioStudioPane: some View {
        ScrollView {
            VStack(spacing: 14) {
                duoVoiceStudioCard
                if !model.ideasSummary.isEmpty {
                    mainIdeasCard
                }
                if !model.liveSummary.isEmpty || model.busySummary {
                    notesCard
                }
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.top, 8)
            .padding(.bottom, 28)
        }
    }

    /// Right pane on unfolded iPhone Duo: Full-height Stream of Thoughts editor + AI proofread diffs
    /// + Extracted Actions live underneath so you speak, verify text, and approve without scrolling away.
    private var duoTranscriptAndActionsPane: some View {
        ScrollView {
            VStack(spacing: 14) {
                if !model.speech.isRecording && model.transcript.isEmpty {
                    GuestSyncBanner(model: model)
                }
                if let undoSnap = model.undoableCapture {
                    undoClearBanner(undoSnap)
                }
                transcriptCard(minEditorHeight: 156)
                if !appliedCorrections.isEmpty {
                    proofreadCorrectionsBar
                }
                if !flaggedTokens.isEmpty {
                    flaggedWordsBar
                }
                extractedActionsSection
            }
            .padding(.leading, 8)
            .padding(.trailing, 16)
            .padding(.top, 8)
            .padding(.bottom, 32)
        }
    }

    private var duoVoiceStudioCard: some View {
        VStack(spacing: 14) {
            statusStrip

            ZStack {
                if model.speech.isRecording {
                    Circle()
                        .fill(MeekerTheme.amber.opacity(0.16))
                        .frame(
                            width: 128 + (reduceMotion ? 10 : CGFloat(model.speech.audioLevel * 48)),
                            height: 128 + (reduceMotion ? 10 : CGFloat(model.speech.audioLevel * 48))
                        )
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: model.speech.audioLevel)
                    Circle()
                        .stroke(MeekerTheme.amber.opacity(0.38), lineWidth: 2)
                        .frame(
                            width: 114 + (reduceMotion ? 6 : CGFloat(model.speech.audioLevel * 24)),
                            height: 114 + (reduceMotion ? 6 : CGFloat(model.speech.audioLevel * 24))
                        )
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: model.speech.audioLevel)
                } else {
                    Circle()
                        .stroke(MeekerTheme.amber.opacity(0.14), lineWidth: 1.5)
                        .frame(width: 116, height: 116)
                }

                Button {
                    editorFocused = false
                    Task { await model.toggleRecording() }
                } label: {
                    ZStack {
                        Circle()
                            .fill(model.speech.isRecording ? AnyShapeStyle(MeekerTheme.coral) : AnyShapeStyle(MeekerTheme.orbGradient))
                            .frame(width: 94, height: 94)
                            .shadow(color: (model.speech.isRecording ? MeekerTheme.coral : MeekerTheme.amber).opacity(0.38), radius: 16, y: 7)

                        Image(systemName: model.speech.isRecording ? "stop.fill" : "mic.fill")
                            .font(.system(size: 34, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.speech.isRecording ? "Stop voice recording" : "Start voice capture")
                .accessibilityHint(model.speech.isRecording ? "Stops listening and analyzes your captured thoughts." : "Starts microphone capture to transcribe and extract tasks, events, and research.")
            }
            .frame(height: 138)

            VStack(spacing: 4) {
                Text(
                    model.busyTranscribingAudio ? "Transcribing with Gemini..."
                        : model.speech.isRecording ? "Listening — tap Stop when done"
                        : "Tap to speak your brain dump"
                )
                .font(.headline)
                .multilineTextAlignment(.center)
                Text(model.speech.statusMessage ?? "Meeker transcribes, summarizes, and turns ideas into events, tasks & answers.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
            }

            DuoAudioSignalMeter(
                isRecording: model.speech.isRecording,
                isBusyTranscribing: model.busyTranscribingAudio,
                audioLevel: model.speech.audioLevel,
                waveformSamples: model.speech.waveformSamples,
                sampleRateHz: model.speech.sampleRateHz,
                receivedBuffers: model.speech.receivedAudioBuffers,
                recordingStartDate: model.speech.recordingStartDate
            )

            if model.pendingRetryAudioURL != nil && !model.busyTranscribingAudio {
                HStack(spacing: 10) {
                    Button {
                        Task { await model.retryPendingAudioTranscription() }
                    } label: {
                        Label("Retry Cloud Transcription", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(MeekerTheme.amber, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)

                    Button("Discard") {
                        model.discardPendingRetryAudio()
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                }
            }

            if !model.speech.isRecording && !model.busyTranscribingAudio {
                VStack(spacing: 8) {
                    Button {
                        editorFocused = false
                        MeekerHaptics.lightTap()
                        showingLiveCompanion = true
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "waveform.and.mic")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(MeekerTheme.warmGold)
                            Text("Talk Live with Meeker")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                            Text("Live")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.white.opacity(0.16), in: Capsule())
                                .foregroundStyle(MeekerTheme.warmGold)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(MeekerTheme.heroGradient, in: Capsule())
                        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Start hands-free Gemini 4 Live Companion conversation")

                    Button {
                        editorFocused = false
                        MeekerHaptics.lightTap()
                        showingMeetingMode = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "person.2.wave.2.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(MeekerTheme.cobalt)
                            Text("Live Meeting Mode")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text("Diarized")
                                .font(.system(size: 9.5, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(MeekerTheme.cobalt.opacity(0.12), in: Capsule())
                                .foregroundStyle(MeekerTheme.cobalt)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Color.primary.opacity(0.05), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Start diarized Live Meeting Mode")
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var statusStrip: some View {
        HStack(spacing: 8) {
            PillBadge(
                model.cloudReachable ? "Cloud ADK Live" : "Local Offline Engine",
                systemImage: model.cloudReachable ? "cloud.fill" : "iphone",
                color: model.cloudReachable ? MeekerTheme.sage : .secondary
            )
            if let comp = model.compaction, comp.ratioPercent > 0 {
                PillBadge("-\(Int(comp.ratioPercent))% tokens", systemImage: "arrow.down.right.and.arrow.up.left", color: MeekerTheme.cobalt)
            }
            Spacer()
            if model.busyTranscribingAudio || model.busyProof || model.busySummary || model.busyPlan {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text(
                        model.busyTranscribingAudio ? "Transcribing"
                            : model.busyProof ? "Proofing"
                            : model.busyPlan ? "Planning"
                            : "Summarizing"
                    )
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var voiceOrbHero: some View {
        VStack(spacing: 12) {
            statusStrip

            ZStack {
                if model.speech.isRecording {
                    Circle()
                        .fill(MeekerTheme.amber.opacity(0.16))
                        .frame(
                            width: 112 + (reduceMotion ? 10 : CGFloat(model.speech.audioLevel * 44)),
                            height: 112 + (reduceMotion ? 10 : CGFloat(model.speech.audioLevel * 44))
                        )
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: model.speech.audioLevel)
                    Circle()
                        .stroke(MeekerTheme.amber.opacity(0.35), lineWidth: 2)
                        .frame(
                            width: 102 + (reduceMotion ? 6 : CGFloat(model.speech.audioLevel * 22)),
                            height: 102 + (reduceMotion ? 6 : CGFloat(model.speech.audioLevel * 22))
                        )
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: model.speech.audioLevel)
                }

                Button {
                    editorFocused = false
                    Task { await model.toggleRecording() }
                } label: {
                    ZStack {
                        Circle()
                            .fill(model.speech.isRecording ? AnyShapeStyle(MeekerTheme.coral) : AnyShapeStyle(MeekerTheme.orbGradient))
                            .frame(width: 84, height: 84)
                            .shadow(color: (model.speech.isRecording ? MeekerTheme.coral : MeekerTheme.amber).opacity(0.35), radius: 14, y: 6)

                        Image(systemName: model.speech.isRecording ? "stop.fill" : "mic.fill")
                            .font(.system(size: 30, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(model.speech.isRecording ? "Stop voice recording" : "Start voice capture")
                .accessibilityHint(model.speech.isRecording ? "Stops listening and analyzes your captured thoughts." : "Starts microphone capture to transcribe and extract tasks, events, and research.")
            }
            .frame(height: 124)

            if model.speech.isRecording {
                VStack(spacing: 8) {
                    HStack(alignment: .center, spacing: 4) {
                        ForEach(Array(model.speech.waveformSamples.enumerated()), id: \.offset) { _, level in
                            Capsule()
                                .fill(MeekerTheme.amber)
                                .frame(width: 4, height: max(6, CGFloat(level) * 34))
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: level)
                        }
                    }
                    .frame(height: 36)
                    .accessibilityHidden(true)

                    if let start = model.speech.recordingStartDate {
                        TimelineView(.periodic(from: start, by: 1)) { ctx in
                            let elapsed = max(0, Int(ctx.date.timeIntervalSince(start)))
                            HStack(spacing: 10) {
                                Text(String(format: "%02d:%02d", elapsed / 60, elapsed % 60))
                                    .font(.caption.monospacedDigit().weight(.bold))
                                    .foregroundStyle(MeekerTheme.coral)
                                if model.speech.receivedAudioBuffers > 0 {
                                    PillBadge(
                                        "Mic Active · \(max(16, model.speech.sampleRateHz / 1000))kHz",
                                        systemImage: "waveform",
                                        color: MeekerTheme.sage
                                    )
                                }
                            }
                        }
                    }
                }
            }

            if model.pendingRetryAudioURL != nil && !model.busyTranscribingAudio {
                HStack(spacing: 10) {
                    Button {
                        Task { await model.retryPendingAudioTranscription() }
                    } label: {
                        Label("Retry Cloud Transcription", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(MeekerTheme.amber, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)

                    Button("Discard") {
                        model.discardPendingRetryAudio()
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                }
            }

            VStack(spacing: 4) {
                Text(
                    model.busyTranscribingAudio ? "Transcribing with Gemini..."
                        : model.speech.isRecording ? "Listening — tap Stop when done"
                        : "Tap to speak your brain dump"
                )
                    .font(.headline)
                Text(model.speech.statusMessage ?? "Meeker transcribes, summarizes, and turns ideas into events, tasks & answers.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 12)
            }

            if !model.speech.isRecording && !model.busyTranscribingAudio {
                HStack(spacing: 8) {
                    Button {
                        editorFocused = false
                        MeekerHaptics.lightTap()
                        showingLiveCompanion = true
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "waveform.and.mic")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(MeekerTheme.warmGold)
                            Text("Talk Live with Meeker")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                            Text("Live")
                                .font(.system(size: 10, weight: .bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.white.opacity(0.16), in: Capsule())
                                .foregroundStyle(MeekerTheme.warmGold)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(MeekerTheme.heroGradient, in: Capsule())
                        .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Start hands-free Gemini 4 Live Companion conversation")

                    Button {
                        editorFocused = false
                        MeekerHaptics.lightTap()
                        showingMeetingMode = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "person.2.wave.2.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(MeekerTheme.cobalt)
                            Text("Meeting")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Start diarized Live Meeting Mode")
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(16)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private var transcriptCard: some View {
        transcriptCard(minEditorHeight: 88)
    }

    private func transcriptCard(minEditorHeight: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Stream of Thoughts", systemImage: "text.bubble")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if !model.transcript.isEmpty {
                    Button("Analyze Now") {
                        editorFocused = false
                        Task { await model.runPipelineNow(forcePlan: true) }
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MeekerTheme.amber)
                }
            }

            ZStack(alignment: .topLeading) {
                if model.transcript.isEmpty {
                    Text("Speak above or start typing... e.g. \"Remind me to call Alex tomorrow and schedule dentist Friday at 3pm.\"")
                        .font(.body)
                        .foregroundStyle(.tertiary)
                        .padding(.top, 8)
                        .padding(.leading, 4)
                }
                TextEditor(text: Binding(
                    get: { model.transcript },
                    set: { model.onTranscriptChanged($0) }
                ))
                .focused($editorFocused)
                .font(.body)
                .frame(minHeight: minEditorHeight)
                .scrollContentBackground(.hidden)
            }

            if !model.transcript.isEmpty {
                let words = MarkdownExporter.wordCount(model.transcript)
                let tokens = TokenMetrics.estimateTokens(model.transcript)
                HStack(spacing: 10) {
                    Text("\(words) word\(words == 1 ? "" : "s") · ~\(tokens) tokens")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        MeekerHaptics.lightTap()
                        UIPasteboard.general.string = model.activeSessionMarkdown
                        model.showToast("Copied session Markdown to clipboard.")
                    } label: {
                        Label("Copy MD", systemImage: "doc.on.doc")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(MeekerTheme.amber)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Copy session Markdown")
                }
                .padding(.top, 2)
            }

            if model.transcript.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Templates")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(CaptureTemplate.presets) { template in
                                Button {
                                    model.applyCaptureTemplate(template)
                                    editorFocused = true
                                } label: {
                                    Label(template.title, systemImage: template.iconName)
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 6)
                                        .background(MeekerTheme.cobalt.opacity(0.12), in: Capsule())
                                        .foregroundStyle(MeekerTheme.cobalt)
                                }
                                .buttonStyle(.plain)
                                .accessibilityHint(template.subtitle)
                            }
                        }
                    }

                    if model.sessions.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(Array(samplePrompts.enumerated()), id: \.offset) { idx, prompt in
                                    Button {
                                        model.onTranscriptChanged(prompt)
                                        Task { await model.runPipelineNow(forcePlan: true) }
                                    } label: {
                                        Label("Try example \(idx + 1)", systemImage: "sparkles")
                                            .font(.caption.weight(.medium))
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 6)
                                            .background(MeekerTheme.amber.opacity(0.12), in: Capsule())
                                            .foregroundStyle(MeekerTheme.amber)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    private func undoClearBanner(_ snapshot: CaptureUndoSnapshot) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.uturn.backward.circle.fill")
                .font(.title3)
                .foregroundStyle(MeekerTheme.amber)
            VStack(alignment: .leading, spacing: 2) {
                Text("Capture cleared")
                    .font(.caption.weight(.semibold))
                if !snapshot.previewSnippet.isEmpty {
                    Text(snapshot.previewSnippet)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Button {
                model.undoClearCapture()
            } label: {
                Text("Undo")
                    .font(.caption.weight(.bold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(MeekerTheme.amber, in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Undo clear capture")

            Button {
                model.dismissUndoClearBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .padding(6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss undo banner")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(MeekerTheme.amber.opacity(0.35), lineWidth: 1)
        )
    }

    private var proofreadCorrectionsBar: some View {
        let count = appliedCorrections.count
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Button {
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
                        showProofreadDiffs.toggle()
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "sparkles")
                            .foregroundStyle(MeekerTheme.sage)
                        Text("\(count) AI Fix\(count == 1 ? "" : "es") Applied")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                        Image(systemName: showProofreadDiffs ? "chevron.up" : "chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(showProofreadDiffs ? "Hide AI proofread fixes" : "Show \(count) AI proofread fixes")

                Spacer()

                if model.proofResult?.canRevert == true {
                    Button {
                        showProofreadDiffs = false
                        model.revertProofreadCorrections()
                    } label: {
                        Label("Revert", systemImage: "arrow.uturn.backward")
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(MeekerTheme.coral.opacity(0.14), in: Capsule())
                            .foregroundStyle(MeekerTheme.coral)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Revert AI proofread edits")
                }

                Button {
                    showProofreadDiffs = false
                    model.dismissProofreadCorrections()
                } label: {
                    Image(systemName: "checkmark")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(MeekerTheme.sage)
                        .padding(6)
                        .background(MeekerTheme.sage.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Keep AI proofread edits")
            }

            if showProofreadDiffs {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(Array(appliedCorrections.enumerated()), id: \.offset) { _, diff in
                            HStack(spacing: 5) {
                                Text(diff.from)
                                    .font(.caption2)
                                    .strikethrough()
                                    .foregroundStyle(.secondary)
                                if diff.isDeletion {
                                    Text("removed")
                                        .font(.caption2.italic())
                                        .foregroundStyle(MeekerTheme.coral)
                                } else {
                                    Image(systemName: "arrow.right")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundStyle(.secondary)
                                    Text(diff.to)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(MeekerTheme.sage)
                                }
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(MeekerTheme.sage.opacity(0.1), in: Capsule())
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(MeekerTheme.sage.opacity(0.25), lineWidth: 1)
        )
    }

    private var flaggedWordsBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Possible Mishearings — Tap to Fix", systemImage: "wand.and.stars")
                .font(.caption.weight(.semibold))
                .foregroundStyle(MeekerTheme.amber)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(flaggedTokens) { token in
                        Menu {
                            ForEach(token.alternatives ?? [], id: \.self) { alt in
                                Button("Replace with \"\(alt)\"") {
                                    model.replaceFlaggedWord(token, with: alt)
                                }
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Text(token.text)
                                    .font(.caption.weight(.semibold))
                                Image(systemName: "chevron.down")
                                    .font(.caption2)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(MeekerTheme.amber.opacity(0.16), in: Capsule())
                            .foregroundStyle(MeekerTheme.amber)
                        }
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var notesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Live Notes", systemImage: "list.bullet.indent")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if model.busySummary {
                    ProgressView().controlSize(.mini)
                }
            }
            MarkdownOutlineView(markdown: model.liveSummary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var mainIdeasCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label("Main Takeaways", systemImage: "lightbulb.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(MeekerTheme.amber)
            MarkdownOutlineView(markdown: model.ideasSummary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var extractedActionsSection: some View {
        let sessionItems = model.activeSessionItems
        let pendingItems = sessionItems.filter { $0.status == .pending && !$0.isAnyBackgroundJobActive }
        let eventCount = sessionItems.filter { $0.kind == .calendarEvent }.count
        let taskCount = sessionItems.filter { $0.kind == .task }.count
        let researchCount = sessionItems.filter { $0.kind == .searchQuery }.count

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Extracted Actions", systemImage: "bolt.circle.fill")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                if !pendingItems.isEmpty {
                    Button {
                        guard !isApprovingSessionItems else { return }
                        isApprovingSessionItems = true
                        Task {
                            defer { isApprovingSessionItems = false }
                            for item in pendingItems {
                                await model.approveAction(item)
                            }
                            model.showToast("Approved \(pendingItems.count) capture item\(pendingItems.count == 1 ? "" : "s")")
                        }
                    } label: {
                        HStack(spacing: 5) {
                            if isApprovingSessionItems {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                            } else {
                                Image(systemName: "checkmark.circle.fill")
                                    .font(.caption2)
                            }
                            Text("Approve All (\(pendingItems.count))")
                                .font(.caption2.weight(.bold))
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(MeekerTheme.amber, in: Capsule())
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(isApprovingSessionItems)
                    .accessibilityLabel("Approve all \(pendingItems.count) pending items from this capture")
                } else {
                    Text("\(sessionItems.count)")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                }
            }

            if !sessionItems.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        if eventCount > 0 {
                            PillBadge("\(eventCount) Event\(eventCount == 1 ? "" : "s")", systemImage: "calendar", color: MeekerTheme.cobalt)
                        }
                        if taskCount > 0 {
                            PillBadge("\(taskCount) Task\(taskCount == 1 ? "" : "s")", systemImage: "checklist", color: MeekerTheme.sage)
                        }
                        if researchCount > 0 {
                            PillBadge("\(researchCount) Research", systemImage: "sparkles", color: MeekerTheme.amber)
                        }
                    }
                }
            }

            if sessionItems.isEmpty {
                Text("Speak or type above — Meeker will automatically split out Calendar events, Tasks, and Research answers here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                ForEach(sessionItems) { item in
                    ActionItemCard(
                        item: item,
                        onApprove: { Task { await model.approveAction(item) } },
                        onToggleComplete: { Task { await model.toggleTaskCompleted(item) } },
                        onUndo: { Task { await model.undoAction(item) } },
                        onEdit: { editingItem = item },
                        onPin: { model.togglePinAction(item) },
                        onDismiss: { model.dismissAction(item) },
                        onResolveConflict: { model.moveEventToNextFreeSlot(item) },
                        onRerunResearch: { depth in await model.rerunResearch(item, depth: depth) },
                        onSnooze: { model.snoozeTask(item) },
                        onSnoozeDays: { days in model.snoozeTask(item, byDays: days) },
                        onSnoozeNextMonday: { model.snoozeTaskToNextMonday(item) },
                        onDuplicate: { model.duplicateAction(item) },
                        onConvertKind: { model.convertActionKind(item) }
                    )
                }
            }
        }
    }
}
