import MeekerCore
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct CaptureView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @Bindable var model: MeekerAppModel
    @State private var editingItem: ActionItem?
    @State private var scheduling: ActionItem?
    @State private var showProofreadDiffs = false
    @State private var exportedPDFURL: URL?
    @State private var isExportingPDF = false
    @State private var showingLiveCompanion = false
    @State private var liveCompanionAutoCamera = false
    @State private var showingMeetingMode = false
    private enum CaptureTool { case live, meeting, options, compose, scanTutorial, attachFiles, source(ImportSourceSheet.Start) }
    @State private var nextTool: CaptureTool?
    @State private var lastInsertion: CaptureTemplate.Insertion?
    @State private var sourceStart = ImportSourceSheet.Start.link
    @State private var importing = false
    @State private var showingAttachmentPicker = false
    @State private var showingQuickTutorialScan = false
    @State private var importedProject: ActionItem?
    @State private var editingTranscript = false
    @State private var corrections = ""
    @State private var transcriptEditorBaseline = ""
    @State private var hasUnappliedTranscriptUpdate = false
    @State private var showingOptions = false
    @State private var showingTools = false
    @State private var showingMicHelp = false
    @State private var requestingMic = false
    @State private var selectingExchange: Int?
    @State private var selection: Set<String> = []
    @State private var lastDismissed: ActionItem?
    @State private var approving = false
    @State private var isPaneDropTargeted = false
    @State private var isComposerDropTargeted = false
    @State private var isFieldDropTargeted = false
    @State private var isFileDropTargeted = false
    @FocusState private var editorFocused: Bool

    private var recording: Bool { model.speech.isRecording }
    private var processing: Bool {
        model.busyTranscribingAudio
            || model.isFinalizingRecording
            || model.busyProof
            || model.busyPlan
            || model.busySummary
            || model.busyIngestingCaptureAttachments
    }
    private var busy: Bool { requestingMic || recording || processing || approving }
    private var hasText: Bool { !model.transcript.isEmpty || !model.activeSessionItems.isEmpty }
    private var draft: String { model.captureDraft.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var hasStagedAttachments: Bool { !model.stagedCaptureAttachments.isEmpty }
    private var canSendComposer: Bool { !draft.isEmpty || hasStagedAttachments }
    private var isDropTargeted: Bool { isPaneDropTargeted || isComposerDropTargeted || isFieldDropTargeted }
    private var stagedAttachmentPlan: CaptureAttachmentPlan { CaptureAttachmentIntent.parse(model.captureDraft) }
    private var composerPlaceholder: String {
        let attachments = model.stagedCaptureAttachments
        guard !attachments.isEmpty else {
            return model.captureComposerMode.placeholder
        }
        let allPDF = attachments.allSatisfy { $0.kind == .pdf }
        if attachments.count == 1 {
            return allPDF
                ? "Ask Meeker what to create from this PDF…"
                : "Ask Meeker what to create from this file…"
        }
        return allPDF
            ? "Ask Meeker what to create from these \(attachments.count) PDFs…"
            : "Ask Meeker what to create from these \(attachments.count) files…"
    }
    private var exchanges: [CaptureExchange] {
        let answeredKeys = Set(model.captureAnswers.keys)
            .union(model.captureMathCards.keys)
            .union(model.captureVisualCards.keys)
        return CaptureExchange.group(text: model.transcript, actions: model.activeSessionItems, answered: answeredKeys)
    }

    private var proposals: [ActionItem] {
        guard let selectingExchange else { return [] }
        return exchanges.first { $0.id == selectingExchange }?.items.filter(\.canApproveInConversation) ?? []
    }
    private var flaggedTokens: [WordToken] { (model.proofResult?.words ?? []).filter(\.isFlagged) }
    private var appliedCorrections: [TranscriptCorrection] { model.proofResult?.meaningfulCorrections ?? [] }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                header
                Divider().padding(.horizontal, 16)
                DuoSplitContainer(primaryRatio: 0.42, minSplitWidth: 650, supportsTabletopFlip: true, spacing: 16) {
                    voicePanel
                } secondary: {
                    VStack(spacing: 10) {
                        if hasText {
                            thread
                        } else if !busy && model.pendingRetryAudioURL == nil {
                            CaptureStarterGallery { template in insert(template, fromTools: false) }
                                .clipped()
                                .disabled(showingTools || model.showSettings || model.selectedTab != .capture)
                        } else {
                            Spacer()
                        }
                        footer
                    }
                } compact: {
                    VStack(spacing: 8) {
                        if recording || !hasText { voicePanel } else { thread }
                        footer
                    }
                }
            }
            .background(MeekerTheme.canvas.ignoresSafeArea())
            .overlay {
                if isDropTargeted {
                    ZStack {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(MeekerTheme.amber.opacity(0.08))
                            .overlay(
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .strokeBorder(MeekerTheme.amber, style: StrokeStyle(lineWidth: 2.5, dash: [8, 6]))
                            )
                            .padding(8)
                        HStack(spacing: 10) {
                            Image(systemName: isFileDropTargeted ? "doc.badge.plus" : "text.badge.plus")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(MeekerTheme.amber)
                            Text(isFileDropTargeted ? "Drop PDFs or files to attach" : "Drop text into message")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                        }
                        .padding(.horizontal, 18)
                        .padding(.vertical, 12)
                        .background(.regularMaterial, in: Capsule())
                        .overlay(Capsule().stroke(MeekerTheme.amber.opacity(0.45), lineWidth: 1))
                        .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .onDrop(
                of: CaptureDropSupport.acceptedUTTypes,
                delegate: makeDropDelegate(targeted: $isPaneDropTargeted, acceptText: true)
            )
            .background {
                Group {
                    if !editorFocused && !busy && !showingTools && !editingTranscript && !showingOptions
                        && !importing && !showingAttachmentPicker && !model.showSettings && model.selectedTab == .capture {
                        Button("Paste into Capture") {
                            pasteFromClipboard(allowPlainText: true)
                        }
                        .keyboardShortcut("v", modifiers: .command)
                    }
                    if !busy && !showingTools && !editingTranscript && !showingOptions
                        && !importing && !showingAttachmentPicker && !model.showSettings && model.selectedTab == .capture {
                        Button("Paste file or image") {
                            pasteFromClipboard(allowPlainText: false)
                        }
                        .keyboardShortcut("v", modifiers: [.command, .option])
                    }
                }
                .frame(width: 0, height: 0)
                .opacity(0.001)
                .accessibilityHidden(true)
            }
            .fileImporter(
                isPresented: $showingAttachmentPicker,
                allowedContentTypes: CaptureDropSupport.pickerUTTypes,
                allowsMultipleSelection: true
            ) { result in
                handlePickedAttachmentFiles(result)
            }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(item: $editingItem) { item in
                EditActionSheet(item: item, onSave: model.saveEditedAction)
            }
            .sheet(item: $scheduling) { item in
                ScheduleProposal(model: model, item: item)
            }
            .sheet(isPresented: $showingTools, onDismiss: openSelectedTool) { tools }
            .sheet(isPresented: $editingTranscript) { transcriptEditor }
            .sheet(isPresented: $showingOptions) { conversationOptions }
            .sheet(isPresented: $showingMeetingMode) { MeetingModeSheet(model: model) }
            .fullScreenCover(isPresented: $showingLiveCompanion, onDismiss: {
                liveCompanionAutoCamera = false
            }) {
                LiveCompanionSheet(model: model, initialAutoStartCamera: liveCompanionAutoCamera)
            }
            .sheet(isPresented: $importing, onDismiss: {
                if let item = importedProject {
                    importedProject = nil
                    model.openProject(item)
                }
            }) {
                ImportSourceSheet(model: model, start: sourceStart, onImportedNewItem: { importedProject = $0 })
            }
            .sheet(isPresented: $showingQuickTutorialScan, onDismiss: {
                if let item = importedProject {
                    importedProject = nil
                    model.openProject(item)
                }
            }) {
                TutorialQuickScanSheet(model: model, onCreated: { importedProject = $0 })
            }
            .sheet(isPresented: $showingMicHelp) { microphoneHelp }
            .quickLookPreview($exportedPDFURL)
            .onChange(of: model.captureDraft) {
                if previousDraft == nil { lastInsertion = nil }
            }
            .onChange(of: model.activeSessionId) {
                lastInsertion = nil
                selection = []
                selectingExchange = nil
                lastDismissed = nil
                editorFocused = false
                editingTranscript = false
                corrections = ""
                transcriptEditorBaseline = ""
                hasUnappliedTranscriptUpdate = false
            }
            .onChange(of: model.accountBoundaryToken) { _, _ in
                editingTranscript = false
                corrections = ""
                transcriptEditorBaseline = ""
                hasUnappliedTranscriptUpdate = false
            }
            .onChange(of: model.selectedTab) { editorFocused = false }
            .onChange(of: model.requestedCaptureOverlay, initial: true) { _, overlay in
                guard let overlay else { return }
                model.requestedCaptureOverlay = nil
                switch overlay {
                case .openLiveCompanion:
                    liveCompanionAutoCamera = false
                    showingLiveCompanion = true
                case .openSnapTutor:
                    liveCompanionAutoCamera = true
                    showingLiveCompanion = true
                case .openMeetingMode:
                    showingMeetingMode = true
                default:
                    break
                }
            }
        }
    }

    private var header: some View {
        ZStack {
            Button {
                editorFocused = false
                showingOptions = true
            } label: {
                Text("Meeker").font(.headline).frame(minHeight: 44)
            }
            .accessibilityHint("Conversation options")
            .disabled(busy)

            HStack(spacing: 8) {
                Button {
                    if !hasText && draft.isEmpty {
                        editorFocused = true
                    } else {
                        model.archiveAndStartNewSession()
                    }
                } label: {
                    Image(systemName: "square.and.pencil").font(.title3)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("New conversation")
                .disabled(busy || model.pendingRetryAudioURL != nil)
                Spacer(minLength: 8)
                Button {
                    editorFocused = false
                    MeekerHaptics.lightTap()
                    showingLiveCompanion = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "waveform")
                            .font(.subheadline.weight(.semibold))
                        Text("Live")
                            .font(.subheadline.weight(.semibold))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .foregroundStyle(MeekerTheme.amber)
                    .background(MeekerTheme.amber.opacity(0.16), in: Capsule())
                    .overlay(Capsule().stroke(MeekerTheme.amber.opacity(0.45), lineWidth: 1))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .disabled(busy)
                .accessibilityLabel("Start live conversation")
                .accessibilityHint("Opens interactive voice and camera chat.")
                .accessibilityIdentifier("capture.live.header")
                Button {
                    editorFocused = false
                    model.showSettings = true
                } label: {
                    AccountAvatar(model: model, size: 38)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .disabled(recording)
                .accessibilityLabel("Account and settings")
                .accessibilityIdentifier("capture.settings")
            }
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    private var voicePanel: some View {
        GeometryReader { proxy in
            let size = min(172, proxy.size.width * 0.44, max(66, proxy.size.height * 0.33))
            ScrollView {
                VStack(spacing: 0) {
                    if recording {
                        recordingPanel(size: size)
                    } else if processing && !hasText {
                        VoiceOrb(diameter: 82)
                        ProgressView(model.busyTranscribingAudio ? "Transcribing…" : "Listening back…")
                            .padding(.top, 20)
                    } else {
                        Button(action: record) {
                            VStack(spacing: 10) {
                                VoiceOrb(diameter: size).padding(.bottom, 25)
                                Text(hasText ? "Add a thought" : "What’s on your mind?")
                                    .font(.title.bold()).multilineTextAlignment(.center)
                                Text("Tap orb to dictate").font(.body).foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: .infinity).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Start voice capture")
                        .accessibilityIdentifier("capture.orb")
                        .disabled(busy || model.pendingRetryAudioURL != nil)

                        Button {
                            editorFocused = false
                            MeekerHaptics.lightTap()
                            showingLiveCompanion = true
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "waveform")
                                    .font(.body.weight(.semibold))
                                Text("Talk live")
                                    .font(.body.weight(.semibold))
                            }
                            .padding(.horizontal, 22)
                            .padding(.vertical, 12)
                            .foregroundStyle(MeekerTheme.onAccent)
                            .background(MeekerTheme.amber, in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(busy)
                        .padding(.top, 22)
                        .accessibilityLabel("Talk live")
                        .accessibilityHint("Opens interactive voice and camera conversation.")
                        .accessibilityIdentifier("capture.live.orb")

                        Text("Interactive voice & camera chat")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .padding(.top, 6)
                    }
                }
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity, minHeight: proxy.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func recordingPanel(size: CGFloat) -> some View {
        VStack(spacing: 18) {
            VoiceOrb(diameter: model.transcript.count > 36 ? 76 : size, level: model.speech.audioLevel)
            if model.transcript.count <= 36 {
                Text("Listening…").font(.title.bold())
            }
            if !model.transcript.isEmpty {
                Text(String(model.transcript.suffix(190)))
                    .font(model.transcript.count > 36 ? .title2.weight(.semibold) : .body)
                    .multilineTextAlignment(.center)
            } else if let message = model.speech.statusMessage, model.speech.lastError != nil {
                Text(message).font(.subheadline).foregroundStyle(.secondary)
            }
            HStack(spacing: 4) {
                ForEach(Array(model.speech.waveformSamples.enumerated()), id: \.offset) { _, sample in
                    let barHeight = 3 + min(1, abs(sample)) * 33
                    Capsule()
                        .fill(MeekerTheme.amber)
                        .frame(width: 3, height: barHeight)
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: barHeight)
                }
            }
            .frame(height: 36)
            .accessibilityHidden(true)
            if let start = model.speech.recordingStartDate {
                Text(start, style: .timer).monospacedDigit().foregroundStyle(.secondary)
            }
            Button(action: record) {
                Image(systemName: "stop.fill").font(.title2)
                    .frame(width: 62, height: 62).modifier(CaptureActionSurface())
            }
            .accessibilityLabel("Stop recording")
            Button(role: .cancel) {
                model.cancelCurrentRecording()
            } label: {
                Text("Cancel")
                    .foregroundStyle(.secondary)
                    .higTouchTarget()
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
        }
        .padding(.vertical)
    }

    private var footer: some View {
        VStack(spacing: 10) {
            if let snap = model.undoableCapture, !recording { undoClearBanner(snap) }
            if model.pendingRetryAudioURL != nil && !model.busyTranscribingAudio {
                VStack(spacing: 8) {
                    Label("Transcription failed", systemImage: "waveform.badge.exclamationmark").font(.headline)
                    Text("Your recording is still here.").foregroundStyle(.secondary)
                    HStack {
                        Button("Retry transcription") { Task { await model.retryPendingAudioTranscription() } }
                        Spacer()
                        Button("Discard audio", role: .destructive) { model.discardPendingRetryAudio() }
                    }
                }.font(.subheadline).padding(14).background(MeekerTheme.field, in: RoundedRectangle(cornerRadius: 18))
            } else if !hasText && !recording && !editorFocused {
                GuestSyncBanner(model: model)
            }
            if !busy, previousDraft != nil {
                HStack {
                    Spacer()
                    Button("Undo template", systemImage: "arrow.uturn.backward") {
                        guard let previousDraft else { return }
                        lastInsertion = nil
                        model.captureDraft = previousDraft
                        editorFocused = true
                    }
                    .font(.subheadline.weight(.medium))
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("capture.starter.undo")
                }
            }
            if !recording {
                if hasStagedAttachments {
                    stagedAttachmentsBar
                } else {
                    composerModeBar
                }
            }
            composer.disabled(recording || requestingMic)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 14)
        .onDrop(
            of: CaptureDropSupport.acceptedUTTypes,
            delegate: makeDropDelegate(targeted: $isComposerDropTargeted, acceptText: true)
        )
    }

    private var stagedAttachmentsBar: some View {
        let plan = stagedAttachmentPlan
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: plan.artifact?.iconName ?? "folder.badge.plus")
                        .font(.caption.weight(.semibold))
                    Text(plan.composerBadgeLabel)
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .foregroundStyle(plan.artifact != nil ? MeekerTheme.amber : .secondary)
                .background(
                    plan.artifact != nil ? MeekerTheme.amber.opacity(0.15) : MeekerTheme.field.opacity(0.75),
                    in: Capsule()
                )
                .overlay(
                    Capsule().stroke(
                        plan.artifact != nil ? MeekerTheme.amber.opacity(0.45) : Color.primary.opacity(0.1),
                        lineWidth: 1
                    )
                )
                .accessibilityIdentifier("capture.attachments.planBadge")

                Spacer(minLength: 4)

                if model.stagedCaptureAttachments.count < CaptureStagedAttachment.maxAttachments {
                    Button {
                        editorFocused = false
                        showingAttachmentPicker = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "plus")
                                .font(.caption2.weight(.bold))
                            Text("Add file")
                                .font(.caption.weight(.medium))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .foregroundStyle(.secondary)
                        .background(MeekerTheme.field.opacity(0.65), in: Capsule())
                        .higTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .disabled(busy)
                    .accessibilityLabel("Add another file")
                    .accessibilityIdentifier("capture.attachments.add")
                }

                Button {
                    model.clearStagedCaptureAttachments()
                } label: {
                    Text("Clear")
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .foregroundStyle(.secondary)
                        .higTouchTarget()
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .disabled(busy)
                .accessibilityLabel("Clear attached files")
                .accessibilityIdentifier("capture.attachments.clear")
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(model.stagedCaptureAttachments) { attachment in
                        let badge = PeerArtifactPalette.userSourceBadge(for: attachment.kind)
                        HStack(spacing: 8) {
                            Image(systemName: attachment.kind.iconName)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(badge.color)
                                .frame(width: 26, height: 26)
                                .background(badge.color.opacity(0.14), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .accessibilityHidden(true)

                            VStack(alignment: .leading, spacing: 1) {
                                Text(attachment.fileName)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text("\(badge.label) · \(attachment.formattedByteSize)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: 185, alignment: .leading)

                            Button {
                                model.removeStagedCaptureAttachment(id: attachment.id)
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 28, height: 28)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .hoverEffect(.highlight)
                            .disabled(busy)
                            .accessibilityLabel("Remove \(attachment.fileName)")
                        }
                        .padding(.leading, 8)
                        .padding(.trailing, 6)
                        .padding(.vertical, 6)
                        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(badge.color.opacity(0.32), lineWidth: 1)
                        )
                        .accessibilityIdentifier("capture.attachment.\(attachment.fileName)")
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("capture.attachments.bar")
    }

    private var composerModeBar: some View {
        HStack(spacing: 8) {
            ForEach(CaptureIntent.CaptureComposerMode.allCases) { mode in
                let selected = model.captureComposerMode == mode
                Button {
                    MeekerHaptics.lightTap()
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.18)) {
                        if selected && mode != .chat {
                            model.captureComposerMode = .chat
                        } else {
                            model.captureComposerMode = mode
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: mode.iconName)
                            .font(.caption.weight(.semibold))
                        Text(mode.label)
                            .font(.caption.weight(selected ? .semibold : .medium))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .foregroundStyle(selected ? MeekerTheme.amber : .secondary)
                    .background(
                        selected ? MeekerTheme.amber.opacity(0.16) : MeekerTheme.field.opacity(0.6),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .stroke(selected ? MeekerTheme.amber.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1)
                    )
                    .higTouchTarget()
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .disabled(busy)
                .accessibilityLabel("\(mode.label) mode")
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("capture.mode.\(mode.rawValue)")
            }
            Spacer(minLength: 0)
            if !draft.isEmpty {
                Button {
                    MeekerHaptics.lightTap()
                    lastInsertion = nil
                    model.captureDraft = ""
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "xmark.circle.fill")
                            .font(.caption)
                        Text("Clear")
                            .font(.caption.weight(.medium))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 6)
                    .foregroundStyle(.secondary)
                    .higTouchTarget()
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
                .disabled(busy)
                .accessibilityLabel("Clear draft")
                .accessibilityIdentifier("capture.draft.clear")
            }
        }
    }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 12) {
            HStack(alignment: .bottom, spacing: 2) {
                Button {
                    editorFocused = false
                    showingTools = true
                } label: {
                    Image(systemName: "plus").font(.body.weight(.medium))
                        .frame(width: 30, height: 30).background(MeekerTheme.field, in: Circle())
                        .frame(width: 44, height: 48).contentShape(Rectangle())
                }
                .accessibilityLabel("Add to conversation")
                Divider().frame(height: 18).padding(.bottom, 15).padding(.trailing, 7)
                TextField(composerPlaceholder, text: $model.captureDraft, axis: .vertical)
                    .lineLimit(1...5).focused($editorFocused).padding(.vertical, 13)
                    .accessibilityIdentifier("capture.composer")
                    .meekerPaste()
                    .onDrop(
                        of: CaptureDropSupport.fileOnlyUTTypes,
                        delegate: makeDropDelegate(targeted: $isFieldDropTargeted, acceptText: false)
                    )
                Button(action: record) {
                    Image(systemName: "mic.fill").font(.title3)
                        .frame(width: 44, height: 48).contentShape(Rectangle())
                }
                .accessibilityLabel("Record a thought")
                .disabled(busy || model.pendingRetryAudioURL != nil)
            }
            .buttonStyle(.plain)
            .modifier(ComposerSurface(isFocused: editorFocused))
            Button {
                editorFocused = false
                if !canSendComposer {
                    showingLiveCompanion = true
                } else {
                    let text = draft
                    model.captureDraft = ""
                    Task { await model.submitCaptureMessage(text) }
                }
            } label: {
                Image(systemName: canSendComposer ? "arrow.up" : "waveform")
                    .font(.title3.weight(.semibold))
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    .frame(width: 48, height: 48)
                    .modifier(CaptureActionSurface())
            }
            .disabled(busy)
            .accessibilityLabel(
                hasStagedAttachments
                    ? "Create project from attachments"
                    : (draft.isEmpty ? "Talk live" : "Send message")
            )
            .accessibilityIdentifier("capture.send")
        }
        .modifier(ComposerControls())
    }

    private func record() {
        guard !requestingMic else { return }
        editorFocused = false
        requestingMic = true
        Task {
            await model.toggleRecording()
            requestingMic = false
            if model.speech.authorizationDenied { showingMicHelp = true }
            else if let error = model.speech.lastError, !model.speech.isRecording && !hasText {
                model.showToast(error)
            }
        }
    }

    private var thread: some View {
        ScrollViewReader { proxy in
            ScrollView {
                // A correction moves an existing item into a different reply. Keep
                // each reply's content together when SwiftUI reconciles the move.
                let turns = exchanges
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(turns) { exchange in
                        let selecting = selectingExchange == exchange.id
                        if !exchange.text.isEmpty {
                            HStack {
                                Spacer(minLength: 42)
                                Button {
                                    corrections = model.transcript
                                    transcriptEditorBaseline = model.transcript
                                    hasUnappliedTranscriptUpdate = false
                                    editingTranscript = true
                                } label: {
                                    MathAwareText(text: exchange.text, font: .body, fontSizePt: 16)
                                        .multilineTextAlignment(.leading)
                                        .padding(.vertical, 11).padding(.horizontal, 14)
                                        .background(MeekerTheme.field, in: RoundedRectangle(cornerRadius: 18))
                                }
                                .disabled(busy)
                                .buttonStyle(.plain)
                                .accessibilityHint("Edit transcript")
                            }
                        }
                        let mathCard = model.captureMathCards[exchange.text]
                        let visualCard = model.captureVisualCards[exchange.text]
                        let inlineAnswer = model.captureAnswers[exchange.text]
                        let isLatestTurn = exchange.id == turns.last?.id
                        let hasChatOutput = mathCard != nil || visualCard != nil || inlineAnswer != nil

                        if mathCard != nil || visualCard != nil {
                            VStack(alignment: .leading, spacing: 10) {
                                if let mathCard {
                                    MathExpressionCardView(expression: mathCard)
                                }
                                if let visualCard {
                                    LiveImageCardView(generatedImage: visualCard)
                                }
                                if let inlineAnswer, !inlineAnswer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                                   inlineAnswer != mathCard?.note,
                                   inlineAnswer != visualCard?.caption {
                                    HStack(alignment: .top, spacing: 9) {
                                        VoiceOrb(diameter: 28)
                                        MathAwareText(text: inlineAnswer, font: .body, fontSizePt: 16, lineSpacing: 3)
                                    }
                                }
                            }
                            .padding(.top, 3)
                            .id("answer.\(exchange.id)")
                        } else if let inlineAnswer {
                            HStack(alignment: .top, spacing: 9) {
                                VoiceOrb(diameter: 30)
                                if inlineAnswer.contains("\n") && (inlineAnswer.contains("- ") || inlineAnswer.contains("1. ") || inlineAnswer.contains("###") || inlineAnswer.contains("$$")) {
                                    MarkdownOutlineView(markdown: inlineAnswer)
                                } else {
                                    MathAwareText(text: inlineAnswer, font: .body, fontSizePt: 17, lineSpacing: 3)
                                }
                            }
                            .padding(.top, 3)
                            .id("answer.\(exchange.id)")
                        } else {
                            HStack(alignment: exchange.items.isEmpty ? .top : .center, spacing: 9) {
                                VoiceOrb(diameter: 30)
                                if exchange.items.isEmpty {
                                    if processing && isLatestTurn {
                                        ProgressView().controlSize(.small)
                                        Text(model.captureAssistantStatus ?? "Thinking…").foregroundStyle(.secondary)
                                    } else if processing {
                                        ProgressView().controlSize(.small)
                                        Text("Thinking…").foregroundStyle(.secondary)
                                    } else {
                                        MathAwareText(
                                            text: isLatestTurn && !model.liveSummary.isEmpty ? model.liveSummary : "Saved in Memory",
                                            font: .body,
                                            fontSizePt: 16
                                        )
                                    }
                                } else {
                                    Text(selecting ? "Select actions" : "Here’s what I heard.")
                                    Spacer(minLength: 0)
                                    if exchange.items.filter(\.canApproveInConversation).count > 1 {
                                        Button(selecting ? "Cancel" : "Select") {
                                            selection = []
                                            selectingExchange = selecting ? nil : exchange.id
                                        }
                                        .font(.subheadline)
                                        .frame(minHeight: 44)
                                    }
                                }
                            }
                            .padding(.top, 3)
                            .id("answer.\(exchange.id)")
                        }

                        if isLatestTurn && hasChatOutput && !processing && !recording {
                            captureEscalationBar(
                                exchange: exchange,
                                hasMath: mathCard != nil,
                                hasVisual: visualCard != nil
                            )
                        }
                        ForEach(exchange.items, id: \.id) { item in
                            CaptureActionRow(model: model, item: item, selecting: selecting,
                                isSelected: selection.contains(item.id),
                                toggle: { if !selection.insert(item.id).inserted { selection.remove(item.id) } },
                                edit: { editingItem = item },
                                findTime: { scheduling = item },
                                dismiss: {
                                    lastDismissed = item
                                    model.dismissAction(item)
                                })
                                .id(item.id)
                                .disabled(processing || approving)
                            if exchange.items.last?.id != item.id { Divider() }
                        }
                    }
                    if selectingExchange != nil {
                        Button("Approve \(selection.count) selected") {
                            let chosen = proposals.filter { selection.contains($0.id) }
                            selection = []
                            selectingExchange = nil
                            approving = true
                            Task {
                                for item in chosen {
                                    await model.approveAction(item)
                                }
                                approving = false
                            }
                        }
                        .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
                        .disabled(selection.isEmpty || busy)
                    }
                    if let lastDismissed {
                        HStack {
                            Text("Suggestion dismissed").foregroundStyle(.secondary)
                            Spacer()
                            Button("Undo") {
                                model.duplicateAction(lastDismissed)
                                self.lastDismissed = nil
                            }
                        }
                    }
                    if !appliedCorrections.isEmpty { proofreadCorrectionsBar }
                    if !flaggedTokens.isEmpty { flaggedWordsBar }
                    Color.clear.frame(height: 1).id("thread.end")
                }
                .padding(.horizontal, 16).padding(.vertical, 14)
            }
            .scrollDismissesKeyboard(.interactively)
            .accessibilityRotor("Action Proposals") {
                let allItems = exchanges.flatMap(\.items)
                ForEach(AppleAccessibilityRotorBuilder.actionProposalEntries(items: allItems)) { entry in
                    AccessibilityRotorEntry(entry.label, id: entry.id)
                }
            }
            .onChange(of: model.requestedCaptureItemID, initial: true) { _, id in
                guard let id else { return }
                proxy.scrollTo(id, anchor: .center)
                model.requestedCaptureItemID = nil
            }
            .onChange(of: model.transcript) {
                if !recording && model.requestedCaptureItemID == nil {
                    withAnimation(reduceMotion ? nil : .snappy) { proxy.scrollTo("thread.end", anchor: .bottom) }
                }
            }
            .onChange(of: model.captureAnswers) {
                guard let last = exchanges.last, model.captureAnswers[last.text] != nil else { return }
                withAnimation(reduceMotion ? nil : .snappy) {
                    proxy.scrollTo("answer.\(last.id)", anchor: .top)
                }
            }
            .onChange(of: proposals.map(\.id)) { _, ids in
                selection.formIntersection(ids)
                if ids.count < 2 { selectingExchange = nil }
            }
        }
    }

    private func captureEscalationBar(
        exchange: CaptureExchange,
        hasMath: Bool,
        hasVisual: Bool
    ) -> some View {
        let alreadyProject = exchange.items.contains { $0.kind == .searchQuery }
        let alreadyTask = exchange.items.contains { $0.kind == .task }
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if hasVisual && !hasMath {
                    escalationChip("Show steps", icon: "function", id: "capture.escalate.steps") {
                        model.captureComposerMode = .chat
                        Task { await model.submitCaptureMessage("Show me the solution step by step") }
                    }
                }
                if hasMath && !hasVisual {
                    escalationChip("Graph it", icon: "chart.xyaxis.line", id: "capture.escalate.graph") {
                        model.captureComposerMode = .chat
                        Task { await model.submitCaptureMessage("Graph it") }
                    }
                }
                if !alreadyProject {
                    escalationChip("Turn into Project", icon: "folder.badge.plus", id: "capture.escalate.project") {
                        Task { await model.escalateCaptureTurnToProject(exchange.text) }
                    }
                }
                if !alreadyTask {
                    escalationChip("Add task", icon: "checkmark.circle", id: "capture.escalate.task") {
                        Task { await model.escalateCaptureTurnToTask(exchange.text) }
                    }
                }
            }
            .padding(.top, 2)
        }
    }

    private func escalationChip(_ title: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.medium))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .foregroundStyle(.secondary)
            .background(MeekerTheme.field.opacity(0.85), in: Capsule())
            .overlay(
                Capsule()
                    .stroke(Color.primary.opacity(0.1), lineWidth: 1)
            )
            .higTouchTarget()
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .disabled(busy)
        .accessibilityIdentifier(id)
    }

    private var previousDraft: String? {
        lastInsertion?.previousDraft(ifUnchanged: model.captureDraft, sessionID: model.activeSessionId)
    }

    private func insert(_ template: CaptureTemplate, fromTools: Bool) {
        guard !busy, model.selectedTab == .capture, !model.showSettings,
              fromTools == showingTools else { return }
        let insertion = template.inserting(into: model.captureDraft, sessionID: model.activeSessionId)
        lastInsertion = insertion
        model.captureDraft = insertion.draft
        MeekerHaptics.lightTap()
        if fromTools { choose(.compose) } else { editorFocused = true }
    }

    private func choose(_ tool: CaptureTool) {
        nextTool = tool
        showingTools = false
    }

    private func openSelectedTool() {
        defer { nextTool = nil }
        switch nextTool {
        case .live: showingLiveCompanion = true
        case .meeting: showingMeetingMode = true
        case .options: showingOptions = true
        case .compose: editorFocused = true
        case .scanTutorial: showingQuickTutorialScan = true
        case .attachFiles: showingAttachmentPicker = true
        case .source(let start):
            sourceStart = start
            importing = true
        case nil: break
        }
    }

    private func makeDropDelegate(targeted: Binding<Bool>, acceptText: Bool) -> CaptureDropDelegate {
        CaptureDropDelegate(
            isTargeted: targeted,
            isFileDrop: $isFileDropTargeted,
            acceptText: acceptText,
            onAttachments: { attachments, errors in
                let added = model.stageCaptureAttachments(attachments, errors: errors)
                if added > 0 {
                    editorFocused = true
                }
            },
            onText: { droppedStrings in
                guard let merged = AppleDropPayload.merge(existingDraft: model.captureDraft, droppedStrings: droppedStrings) else {
                    return
                }
                model.captureDraft = merged
                editorFocused = true
                MeekerHaptics.lightTap()
            }
        )
    }

    private func pasteFromClipboard(allowPlainText: Bool) {
        let handled = CaptureDropSupport.pasteFromClipboard(
            allowPlainText: allowPlainText,
            onAttachments: { attachments, errors in
                let added = model.stageCaptureAttachments(attachments, errors: errors)
                if added > 0 {
                    editorFocused = true
                }
            },
            onText: { droppedStrings in
                guard let merged = AppleDropPayload.merge(existingDraft: model.captureDraft, droppedStrings: droppedStrings) else {
                    return
                }
                model.captureDraft = merged
                editorFocused = true
                MeekerHaptics.lightTap()
            }
        )
        if !handled && !allowPlainText {
            model.showToast("No PDF, file, or image found on clipboard.")
        }
    }

    private func handlePickedAttachmentFiles(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            MeekerHaptics.warning()
            model.showToast("Could not open file: \(error.localizedDescription)")
        case .success(let urls):
            guard !urls.isEmpty else { return }
            let limitedURLs = Array(urls.prefix(CaptureStagedAttachment.maxAttachments + 2))
            Task {
                let outcome: (attachments: [CaptureStagedAttachment], errors: [String]) = await Task.detached(priority: .userInitiated) {
                    var loaded: [CaptureStagedAttachment] = []
                    var errors: [String] = []
                    for url in limitedURLs {
                        do {
                            let attachment = try CaptureStagedAttachmentLoader.load(from: url)
                            loaded.append(attachment)
                        } catch {
                            errors.append(error.localizedDescription)
                        }
                    }
                    return (loaded, errors)
                }.value
                let added = model.stageCaptureAttachments(outcome.attachments, errors: outcome.errors)
                if added > 0 {
                    editorFocused = true
                }
            }
        }
    }

    private var tools: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        choose(.live)
                    } label: {
                        Label("Talk live (voice & camera)", systemImage: "waveform")
                            .foregroundStyle(MeekerTheme.amber)
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("capture.tool.live")
                    NavigationLink {
                        List(CaptureTemplate.presets) { template in
                            Button {
                                insert(template, fromTools: true)
                            } label: {
                                Label {
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(template.title).font(.headline).foregroundStyle(Color.primary)
                                        Text(template.subtitle).font(.subheadline).foregroundStyle(Color.primary.opacity(0.75))
                                    }
                                    .padding(.vertical, 4)
                                } icon: {
                                    Image(systemName: template.iconName).foregroundStyle(template.starterColor)
                                }
                            }
                            .disabled(busy)
                            .accessibilityLabel(template.title)
                            .accessibilityHint("Adds an editable template to your draft.")
                            .accessibilityIdentifier("capture.picker.\(template.id)")
                        }
                        .navigationTitle("Templates")
                    } label: { Label("Choose a template", systemImage: "square.stack.3d.up") }
                    Button {
                        choose(.meeting)
                    } label: { Label("Start a meeting", systemImage: "video") }
                    .disabled(busy || model.pendingRetryAudioURL != nil)
                    Button {
                        choose(.scanTutorial)
                    } label: {
                        Label("Scan assignment → Tutorial", systemImage: "doc.viewfinder.fill")
                            .foregroundStyle(TutorialStudioPalette.teal)
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("capture.tool.scanTutorial")
                    Button {
                        choose(.attachFiles)
                    } label: {
                        Label("Attach PDF or file to message", systemImage: "doc.badge.plus")
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("capture.tool.attachFiles")
                    PasteButton(supportedContentTypes: CaptureDropSupport.fileOnlyUTTypes) { providers in
                        showingTools = false
                        _ = CaptureDropSupport.handleDrop(
                            providers: providers,
                            acceptText: false,
                            onAttachments: { attachments, errors in
                                let added = model.stageCaptureAttachments(attachments, errors: errors)
                                if added > 0 { editorFocused = true }
                            },
                            onText: { _ in }
                        )
                    }
                    .disabled(busy)
                    .accessibilityIdentifier("capture.tool.pasteFile")
                    Button {
                        choose(.source(.link))
                    } label: { Label("Attach a source", systemImage: "paperclip") }
                    Button { choose(.source(.camera)) } label: { Label("Camera", systemImage: "camera") }
                        .disabled(!UIImagePickerController.isSourceTypeAvailable(.camera))
                    Button { choose(.source(.library)) } label: { Label("Photo library", systemImage: "photo") }
                }
                Section {
                    Menu {
                        Picker("Approval", selection: Binding(
                            get: { model.preferences.autonomyMode },
                            set: { mode in model.updatePreferences { $0.autonomyMode = mode } }
                        )) {
                            ForEach(AutonomyMode.allCases) { mode in Text(mode.displayName).tag(mode) }
                        }
                    } label: {
                        Label("\(model.preferences.autonomyMode.displayName) approval", systemImage: "checkmark.shield")
                    }
                    Button {
                        choose(.options)
                    } label: { Label("Conversation options", systemImage: "ellipsis") }
                }
            }
            .foregroundStyle(.primary)
            .listStyle(.plain)
            .navigationTitle("Add to conversation").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Close", systemImage: "xmark") { showingTools = false } }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }

    private var transcriptEditor: some View {
        NavigationStack {
            Form {
                TextField("Transcript", text: $corrections, axis: .vertical).lineLimit(3...18)
                    .meekerPaste()
                if hasUnappliedTranscriptUpdate {
                    HStack(spacing: 10) {
                        Label("The transcript updated in the background.", systemImage: "arrow.triangle.2.circlepath")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Use latest") {
                            corrections = model.transcript
                            transcriptEditorBaseline = model.transcript
                            hasUnappliedTranscriptUpdate = false
                        }
                        .font(.footnote.weight(.semibold))
                    }
                }
                if corrections == transcriptEditorBaseline {
                    if !appliedCorrections.isEmpty { proofreadCorrectionsBar }
                    if !flaggedTokens.isEmpty { flaggedWordsBar }
                }
                Text("Saving updates open suggestions. Items you’ve approved stay as they are.").font(.footnote).foregroundStyle(.secondary)
            }
            .onChange(of: corrections) { _, updated in
                if updated == model.transcript {
                    transcriptEditorBaseline = model.transcript
                    hasUnappliedTranscriptUpdate = false
                }
            }
            .onChange(of: model.transcript) { _, incoming in
                let resolved = TranscriptDraftSyncPolicy.resolveIncomingUpdate(
                    draft: corrections,
                    baseline: transcriptEditorBaseline,
                    incoming: incoming
                )
                corrections = resolved.draft
                hasUnappliedTranscriptUpdate = resolved.hasUnappliedRemoteUpdate
                if !resolved.hasUnappliedRemoteUpdate {
                    transcriptEditorBaseline = incoming
                }
            }
            .navigationTitle("Edit transcript").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { editingTranscript = false } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        editingTranscript = false
                        model.onTranscriptChanged(corrections)
                        Task { await model.runPipelineNow(forcePlan: true) }
                    }
                    .disabled(corrections.trimmingCharacters(in: .whitespacesAndNewlines).count < 4)
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private var conversationOptions: some View {
        NavigationStack {
            List {
                if hasText {
                    DisclosureGroup("Notes & takeaways") {
                        if !model.ideasSummary.isEmpty { MarkdownOutlineView(markdown: model.ideasSummary) }
                        Text(model.liveSummary.isEmpty ? model.transcript : model.liveSummary).textSelection(.enabled)
                    }
                    Button {
                        UIPasteboard.general.string = model.activeSessionMarkdown
                        showingOptions = false
                        model.showToast("Notes copied")
                    } label: { Label("Copy Markdown", systemImage: "doc.on.doc") }
                    ShareLink(item: model.activeSessionMarkdown) { Label("Share Markdown", systemImage: "square.and.arrow.up") }
                    Button {
                        guard !isExportingPDF else { return }
                        showingOptions = false
                        isExportingPDF = true
                        let saved = model.sessions.first { $0.id == model.activeSessionId }
                        let title = saved?.title ?? "Conversation"
                        let transcript = model.transcript
                        let liveSummary = model.liveSummary
                        let ideasSummary = model.ideasSummary
                        let items = model.activeSessionItems
                        let capturedAt = saved?.captureDate ?? Date()
                        let compaction = model.compaction
                        let style = model.preferences.reportStyle
                        Task {
                            defer { isExportingPDF = false }
                            do {
                                exportedPDFURL = try await ResearchPDFExporter.exportSessionPDF(
                                    title: title,
                                    transcript: transcript, liveSummary: liveSummary, ideasSummary: ideasSummary,
                                    actionItems: items, capturedAt: capturedAt,
                                    compaction: compaction, style: style)
                            } catch is CancellationError {
                                return
                            } catch { model.showToast(error.localizedDescription) }
                        }
                    } label: { Label("Export PDF", systemImage: "doc.richtext") }
                    .disabled(isExportingPDF)
                    Button {
                        showingOptions = false
                        Task { await model.saveNotesToDrive() }
                    } label: { Label("Save to Drive", systemImage: "icloud.and.arrow.up") }
                    .disabled(model.isSavingDrive)
                    Button {
                        showingOptions = false
                        model.archiveAndStartNewSession()
                    } label: { Label("Save & start new", systemImage: "square.and.pencil") }
                    Button(role: .destructive) {
                        showingOptions = false
                        model.clearCurrentCapture()
                    } label: { Label("Clear capture", systemImage: "trash") }
                } else {
                    Button {
                        showingOptions = false
                        model.captureDraft = "Remind me to call Maya tomorrow, book a dive today at 2pm, and research kelp recovery."
                    } label: { Label("Try an example", systemImage: "text.bubble") }
                    Button {
                        showingOptions = false
                        model.selectedTab = .memory
                    } label: { Label("Previous conversations", systemImage: "bubble.left.and.bubble.right") }
                }
            }
            .listStyle(.plain)
            .navigationTitle("Conversation options").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { showingOptions = false } }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }

    private var microphoneHelp: some View {
        VStack(spacing: 18) {
            Image(systemName: "mic.slash").font(.largeTitle)
            Text("Microphone access is off").font(.title2.bold())
            Text("Allow access to record a thought.").foregroundStyle(.secondary)
            Button("Open Settings") {
                showingMicHelp = false
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            }.buttonStyle(.borderedProminent)
            Button("Type instead") { showingMicHelp = false; editorFocused = true }
        }.padding().presentationDetents([.medium])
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
                    .foregroundStyle(MeekerTheme.onAccent)
                    .frame(minHeight: 44).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Undo clear capture")

            Button {
                model.dismissUndoClearBanner()
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.secondary)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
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
                    .higTouchTarget(minWidth: nil, alignment: .leading)
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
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
                            .higTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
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
                        .higTouchTarget()
                }
                .buttonStyle(.plain)
                .hoverEffect(.highlight)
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
                                        .font(.caption2.weight(.bold))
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
                            .higTouchTarget()
                        }
                        .hoverEffect(.highlight)
                        .accessibilityLabel("Fix misheard word \(token.text)")
                    }
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

}

private extension CaptureTemplate {
    var starterColor: Color {
        switch id {
        case "meeting-notes": .indigo
        case "daily-standup": .orange
        case "research-brief": .teal
        case "project-outline": .purple
        case "trip-plan": .blue
        default: MeekerTheme.amber
        }
    }
}

private struct CaptureStarterGallery: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.colorSchemeContrast) private var contrast
    let choose: (CaptureTemplate) -> Void

    var body: some View {
        GeometryReader { geometry in
            let columns = geometry.size.width < 430 || typeSize >= .xxLarge ? 1 : 2
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Start a draft").font(.title.bold()).accessibilityAddTraits(.isHeader)
                        Text("Add an outline and edit it before sending.")
                            .font(.body).foregroundStyle(Color.primary.opacity(contrast == .increased ? 1 : 0.75))
                    }
                    Grid(horizontalSpacing: 14, verticalSpacing: 14) {
                        ForEach(Array(stride(from: 0, to: CaptureTemplate.presets.count, by: columns)), id: \.self) { start in
                            GridRow {
                                ForEach(start..<min(start + columns, CaptureTemplate.presets.count), id: \.self) { i in
                                    card(CaptureTemplate.presets[i], index: i)
                                }
                            }
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: 620, alignment: .leading)
                .padding(.horizontal, 20).padding(.vertical, 18)
                .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
    }

    private func card(_ template: CaptureTemplate, index: Int) -> some View {
        let color = template.starterColor
        let shape = RoundedRectangle(cornerRadius: 21, style: .continuous)
        let number = String(index + 1)
        return Button {
            choose(template)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Image(systemName: template.iconName)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(contrast == .increased ? Color.primary : color)
                    Spacer(minLength: 8)
                    if !typeSize.isAccessibilitySize {
                        Text("⌥⌘\(number)").font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.bottom, 8)
                Text(template.title).font(.title3.weight(.semibold)).foregroundStyle(.primary)
                Text(template.subtitle).font(.subheadline)
                    .foregroundStyle(Color.primary.opacity(contrast == .increased ? 1 : 0.75))
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(17)
            .frame(maxWidth: .infinity, minHeight: 162, alignment: .topLeading)
            .background(color.opacity(0.085), in: shape)
            .overlay(shape.strokeBorder(contrast == .increased ? Color.primary : color.opacity(0.20)))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .keyboardShortcut(KeyEquivalent(number.first ?? "1"), modifiers: [.command, .option])
        .accessibilityLabel(template.title)
        .accessibilityHint("\(template.subtitle). Adds an editable template to your draft.")
        .accessibilityIdentifier("capture.starter.\(template.id)")
    }
}

private struct CaptureActionRow: View {
    let model: MeekerAppModel
    let item: ActionItem
    let selecting: Bool
    let isSelected: Bool
    let toggle: () -> Void
    let edit: () -> Void
    let findTime: () -> Void
    let dismiss: () -> Void

    private var working: Bool { model.inFlightActionIds.contains(item.id) || item.isAnyBackgroundJobActive }
    private var label: String {
        if item.status == .failed { return "Retry" }
        switch item.kind {
        case .task: return "Add reminder"
        case .calendarEvent: return item.hasSchedulingBlocker ? "Find time" : "Schedule"
        case .searchQuery:
            if let type = item.requestedArtifact, type != .research { return "Create \(type.shortLabel)" }
            return "Start research"
        }
    }

    private var detail: String {
        if let error = item.error, item.status == .failed { return error }
        if item.kind == .searchQuery {
            return item.requestedArtifact?.displayName ?? "Web research"
        }
        let raw = item.kind == .task ? item.dueDate : item.start
        let date = raw.flatMap(DateFormatting.parseISO)
        var parts = [String]()
        if let assignee = item.assignee { parts.append(assignee) }
        if let date {
            let cal = Calendar.current
            if cal.isDateInToday(date) { parts.append("Today") }
            else if cal.isDateInTomorrow(date) { parts.append("Tomorrow") }
            else { parts.append(date.formatted(.dateTime.month(.abbreviated).day())) }
            if raw?.contains("T") == true && item.allDay != true {
                parts.append(date.formatted(date: .omitted, time: .shortened))
            }
        } else { parts.append(item.kind == .task ? "No date" : "Choose a start time") }
        if item.needsStartTime, date != nil { parts.append("What time should this start?") }
        if let warning = item.conflictWarning, !warning.isEmpty {
            parts.append(warning.components(separatedBy: " · ").first ?? warning)
        }
        return parts.joined(separator: " · ")
    }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if selecting && item.status == .pending {
                Button(action: toggle) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.title2).frame(width: 32, height: 44)
                }
                .accessibilityLabel("Select \(item.title)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
                .disabled(!item.canApproveInConversation)
            } else if working {
                ProgressView().frame(width: 32)
            } else {
                Image(systemName: item.status.isDone ? "checkmark.circle.fill" : item.kind == .task ? "checkmark.circle" : item.kind.iconName)
                    .font(.title3).foregroundStyle(item.status.isDone ? MeekerTheme.sage : Color.primary)
                    .frame(width: 32)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                if working {
                    Text(model.activeResearchJobBanner(for: item)?.stage ?? (item.kind == .searchQuery ? "Researching…" : "Saving…"))
                        .foregroundStyle(.secondary)
                    if item.kind == .searchQuery { openProject }
                } else if item.status.isDone {
                    receipt
                } else if item.status == .undone {
                    Text("Undone").foregroundStyle(.secondary)
                } else {
                    Text(detail)
                        .foregroundStyle(item.hasSchedulingBlocker || item.status == .failed ? Color.red : Color.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if !selecting {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 9) { actions }
                            VStack(alignment: .leading, spacing: 4) { actions }
                        }
                    }
                }
            }
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            if !working && !selecting && item.status == .pending {
                Menu {
                    Button("Leave for later", systemImage: "bookmark") {
                        model.checkpointActiveDraft()
                        model.showToast("You can return to this conversation in Memory.")
                    }
                    Button("Dismiss suggestion", systemImage: "trash", role: .destructive, action: dismiss)
                } label: {
                    Image(systemName: "ellipsis").foregroundStyle(.secondary)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel("Options for \(item.title)")
            }
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder private var actions: some View {
        Button(label) {
            if item.needsStartTime { edit() }
            else if item.hasSchedulingBlocker { findTime() }
            else { Task { await model.approveAction(item) } }
        }
        .buttonStyle(ApprovalPill(primary: true))
        Button("Edit", action: edit).buttonStyle(ApprovalPill())
    }

    @ViewBuilder private var receipt: some View {
        if item.kind == .searchQuery {
            if let text = item.condensedAnswer ?? item.detailedAnswer {
                MathAwareText(text: text, font: .body, fontSizePt: 16, lineLimit: 4)
            }
            HStack {
                if let count = item.sources?.count { Text("\(count) sources").foregroundStyle(.secondary) }
                openProject
            }
        } else {
            Text(item.status == .completed ? "Completed" : detail).foregroundStyle(.secondary)
            if model.pendingMutations.contains(where: { $0.itemId == item.id && $0.kind == .approve }) {
                Label("Saved here · Waiting to sync", systemImage: "icloud.slash").foregroundStyle(.secondary)
            }
            HStack {
                Button("Open in Today") { model.navigateToTodayBucket(for: item) }
                if item.status != .completed {
                    Spacer()
                    Button("Undo") { Task { await model.undoAction(item) } }
                        .buttonStyle(ApprovalPill())
                }
            }
        }
    }

    private var openProject: some View {
        Button("Open project") { model.openProject(item) }.buttonStyle(ApprovalPill())
    }
}

private struct ApprovalPill: ButtonStyle {
    var primary = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.subheadline.weight(.medium))
            .padding(.horizontal, 14).padding(.vertical, 7)
            .foregroundStyle(primary ? MeekerTheme.onAccent : Color.primary)
            .background(primary ? MeekerTheme.amber : MeekerTheme.field, in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.6 : 1)
    }
}

private struct ScheduleProposal: View {
    @Environment(\.dismiss) private var dismiss
    let model: MeekerAppModel
    let item: ActionItem
    @State private var assessment: ConflictAssessment?
    @State private var checked = false
    @State private var editing = false
    @State private var saving = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 16) {
                if !checked { ProgressView("Finding a free time…") }
                else {
                    if let start = item.start.flatMap(DateFormatting.parseISO) {
                        Text(start.formatted(date: .abbreviated, time: .shortened)).font(.headline)
                    }
                    if let assessment {
                        Label("Overlaps \(assessment.conflictingTitle)", systemImage: "calendar.badge.exclamationmark")
                            .foregroundStyle(.red)
                        if let start = assessment.suggestedStart, let end = assessment.suggestedEnd {
                            Label("\(start.formatted(date: .abbreviated, time: .shortened)) – \(end.formatted(date: .omitted, time: .shortened))",
                                  systemImage: "checkmark.circle.fill").foregroundStyle(MeekerTheme.sage)
                            Button("Schedule at \(start.formatted(date: .omitted, time: .shortened))") {
                                var updated = item
                                updated.start = DateFormatting.localISOString(start)
                                updated.end = DateFormatting.localISOString(end)
                                updated.conflictWarning = nil
                                model.saveEditedAction(updated)
                                save(updated)
                            }.buttonStyle(.borderedProminent)
                        } else { Text("No opening in the next seven days.") }
                    } else {
                        Button("Schedule") {
                            var updated = item
                            updated.conflictWarning = nil
                            save(updated)
                        }.buttonStyle(.borderedProminent)
                    }
                    Button("Choose another time") { editing = true }.buttonStyle(.bordered)
                }
            }
            .disabled(saving)
            .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            .navigationTitle("Schedule \(item.title)").navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Cancel") { dismiss() } }
            .task {
                let found = await model.scheduleConflict(for: item)
                guard !Task.isCancelled else { return }
                assessment = found
                checked = true
                if found != nil {
                    MeekerHaptics.scheduleConflict()
                }
            }
            .sheet(isPresented: $editing) {
                EditActionSheet(item: item, onSave: { model.saveEditedAction($0); dismiss() })
            }
        }
        .presentationDetents([.medium, .large]).presentationDragIndicator(.visible)
    }

    private func save(_ value: ActionItem) {
        saving = true
        Task { await model.approveAction(value); dismiss() }
    }
}

// MARK: - Capture Chat Drag-and-Drop (PDFs, Source Files & Plain Text)

enum CaptureDropSupport {
    private static let extraFileExtensions = ["pptx", "docx", "md", "m4a", "aac", "ogg", "flac", "webm"]

    static let fileOnlyUTTypes: [UTType] = {
        var types: [UTType] = [
            .fileURL, .pdf, .image, .png, .jpeg, .heic, .webP, .audio, .mpeg4Audio, .mp3, .wav,
        ]
        func appendUnique(_ type: UTType?) {
            guard let type, !types.contains(type) else { return }
            types.append(type)
        }
        appendUnique(UTType("org.openxmlformats.presentationml.presentation"))
        appendUnique(UTType("org.openxmlformats.wordprocessingml.document"))
        for ext in extraFileExtensions {
            appendUnique(UTType(filenameExtension: ext))
        }
        return types
    }()

    static let acceptedUTTypes: [UTType] = {
        var types = fileOnlyUTTypes
        for textType in [UTType.utf8PlainText, .plainText, .text] where !types.contains(textType) {
            types.append(textType)
        }
        return types
    }()

    static let pickerUTTypes: [UTType] = {
        var types: [UTType] = [
            .pdf, .image, .audio, .mpeg4Audio, .mp3, .wav, .plainText, .utf8PlainText, .text,
        ]
        func appendUnique(_ type: UTType?) {
            guard let type, !types.contains(type) else { return }
            types.append(type)
        }
        appendUnique(UTType("org.openxmlformats.presentationml.presentation"))
        appendUnique(UTType("org.openxmlformats.wordprocessingml.document"))
        for ext in extraFileExtensions {
            appendUnique(UTType(filenameExtension: ext))
        }
        return types
    }()

    private struct TypedFileCandidate: Sendable {
        let utType: UTType
        let fallbackExt: String
    }

    private static let typedFileCandidates: [TypedFileCandidate] = {
        var list: [TypedFileCandidate] = [
            TypedFileCandidate(utType: .pdf, fallbackExt: "pdf"),
        ]
        if let pptx = UTType("org.openxmlformats.presentationml.presentation") ?? UTType(filenameExtension: "pptx") {
            list.append(TypedFileCandidate(utType: pptx, fallbackExt: "pptx"))
        }
        if let docx = UTType("org.openxmlformats.wordprocessingml.document") ?? UTType(filenameExtension: "docx") {
            list.append(TypedFileCandidate(utType: docx, fallbackExt: "docx"))
        }
        list.append(contentsOf: [
            TypedFileCandidate(utType: .mpeg4Audio, fallbackExt: "m4a"),
            TypedFileCandidate(utType: .mp3, fallbackExt: "mp3"),
            TypedFileCandidate(utType: .wav, fallbackExt: "wav"),
            TypedFileCandidate(utType: .audio, fallbackExt: "m4a"),
            TypedFileCandidate(utType: .png, fallbackExt: "png"),
            TypedFileCandidate(utType: .jpeg, fallbackExt: "jpg"),
            TypedFileCandidate(utType: .heic, fallbackExt: "heic"),
            TypedFileCandidate(utType: .webP, fallbackExt: "webp"),
            TypedFileCandidate(utType: .image, fallbackExt: "jpg"),
        ])
        if let md = UTType(filenameExtension: "md") {
            list.append(TypedFileCandidate(utType: md, fallbackExt: "md"))
        }
        list.append(TypedFileCandidate(utType: .utf8PlainText, fallbackExt: "txt"))
        list.append(TypedFileCandidate(utType: .plainText, fallbackExt: "txt"))
        return list
    }()

    private static func isFileProvider(_ provider: NSItemProvider) -> Bool {
        fileOnlyUTTypes.contains { provider.hasItemConformingToTypeIdentifier($0.identifier) }
    }

    private static func firstMatchingTypedCandidate(for provider: NSItemProvider) -> TypedFileCandidate? {
        typedFileCandidates.first { provider.hasItemConformingToTypeIdentifier($0.utType.identifier) }
    }

    private static func isPlainTextProvider(_ provider: NSItemProvider) -> Bool {
        provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
            || provider.hasItemConformingToTypeIdentifier(UTType.text.identifier)
    }

    private nonisolated static func decodeDroppedFileURL(from item: NSSecureCoding?) -> URL? {
        if let url = item as? URL {
            return url
        }
        if let nsurl = item as? NSURL {
            return nsurl as URL
        }
        if let data = item as? Data {
            if let direct = URL(dataRepresentation: data, relativeTo: nil), direct.isFileURL {
                return direct
            }
            if let str = String(data: data, encoding: .utf8)?
                .replacingOccurrences(of: "\u{0000}", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines),
               let parsed = URL(string: str) {
                return parsed
            }
        }
        if let str = item as? String {
            return URL(string: str.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    private nonisolated static func decodeDroppedText(from item: NSSecureCoding?) -> String? {
        if let str = item as? String { return str }
        if let nsstr = item as? NSString { return nsstr as String }
        if let data = item as? Data { return String(data: data, encoding: .utf8) }
        return nil
    }

    @MainActor
    private final class AttachmentBatchCollector {
        private var remaining: Int
        private var loaded: [Int: [CaptureStagedAttachment]] = [:]
        private var errors: [Int: String] = [:]
        private var fallbacks: [Int: () -> Void] = [:]
        private let onComplete: @MainActor ([CaptureStagedAttachment], [String]) -> Void

        init(total: Int, onComplete: @escaping @MainActor ([CaptureStagedAttachment], [String]) -> Void) {
            self.remaining = total
            self.onComplete = onComplete
        }

        func registerFallback(index: Int, action: @escaping () -> Void) {
            fallbacks[index] = action
        }

        func recordSuccess(index: Int, attachment: CaptureStagedAttachment) {
            recordSuccess(index: index, attachments: [attachment])
        }

        func recordSuccess(index: Int, attachments: [CaptureStagedAttachment]) {
            fallbacks.removeValue(forKey: index)
            loaded[index] = attachments
            finishOne()
        }

        func recordError(index: Int, message: String) {
            fallbacks.removeValue(forKey: index)
            errors[index] = message
            finishOne()
        }

        func triggerFallbackOrError(index: Int, message: String) {
            if let fallback = fallbacks.removeValue(forKey: index) {
                fallback()
            } else {
                errors[index] = message
                finishOne()
            }
        }

        private func finishOne() {
            remaining -= 1
            guard remaining <= 0 else { return }
            let orderedAttachments = loaded.keys.sorted().flatMap { loaded[$0] ?? [] }
            let orderedErrors = errors.keys.sorted().compactMap { errors[$0] }
            onComplete(orderedAttachments, orderedErrors)
        }
    }

    @MainActor
    private final class TextBatchCollector {
        private var remaining: Int
        private var loaded: [Int: String] = [:]
        private let onComplete: @MainActor ([String]) -> Void

        init(total: Int, onComplete: @escaping @MainActor ([String]) -> Void) {
            self.remaining = total
            self.onComplete = onComplete
        }

        func record(index: Int, text: String?) {
            if let text { loaded[index] = text }
            remaining -= 1
            guard remaining <= 0 else { return }
            let ordered = loaded.keys.sorted().compactMap { loaded[$0] }
            if !ordered.isEmpty {
                onComplete(ordered)
            }
        }
    }

    @MainActor
    private static func loadViaFileRepresentation(
        provider: NSItemProvider,
        candidate: TypedFileCandidate,
        index: Int,
        suggestedName: String?,
        collector: AttachmentBatchCollector
    ) {
        let fallbackExt = candidate.fallbackExt
        provider.loadFileRepresentation(forTypeIdentifier: candidate.utType.identifier) { tempURL, _ in
            guard let tempURL else {
                Task { @MainActor in
                    let label = suggestedName ?? "dropped file"
                    collector.recordError(index: index, message: "Could not read “\(label)”.")
                }
                return
            }
            do {
                let attachment = try CaptureStagedAttachmentLoader.load(
                    from: tempURL,
                    preferredFileName: suggestedName,
                    fallbackExtension: fallbackExt
                )
                Task { @MainActor in
                    collector.recordSuccess(index: index, attachment: attachment)
                }
            } catch {
                let msg = error.localizedDescription
                Task { @MainActor in
                    collector.recordError(index: index, message: msg)
                }
            }
        }
    }

    @MainActor
    static func handleDrop(
        providers: [NSItemProvider],
        acceptText: Bool,
        onAttachments: @escaping @MainActor ([CaptureStagedAttachment], [String]) -> Void,
        onText: @escaping @MainActor ([String]) -> Void
    ) -> Bool {
        let fileProviders = Array(
            providers
                .filter(isFileProvider)
                .prefix(CaptureStagedAttachment.maxAttachments + 2)
        )

        if !fileProviders.isEmpty {
            let collector = AttachmentBatchCollector(total: fileProviders.count, onComplete: onAttachments)
            for (index, provider) in fileProviders.enumerated() {
                let suggestedName = provider.suggestedName?.trimmingCharacters(in: .whitespacesAndNewlines)
                let cleanSuggestedName = (suggestedName?.isEmpty == false) ? suggestedName : nil
                let matchedCandidate = firstMatchingTypedCandidate(for: provider)

                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    if let candidate = matchedCandidate {
                        collector.registerFallback(index: index) {
                            loadViaFileRepresentation(
                                provider: provider,
                                candidate: candidate,
                                index: index,
                                suggestedName: cleanSuggestedName,
                                collector: collector
                            )
                        }
                    }
                    let fallbackExt = matchedCandidate?.fallbackExt
                    provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                        if let fileURL = decodeDroppedFileURL(from: item), fileURL.isFileURL {
                            do {
                                let attachments = try CaptureStagedAttachmentLoader.loadMany(
                                    from: fileURL,
                                    preferredFileName: nil,
                                    fallbackExtension: fallbackExt,
                                    maxCount: CaptureStagedAttachment.maxAttachments
                                )
                                Task { @MainActor in
                                    collector.recordSuccess(index: index, attachments: attachments)
                                }
                                return
                            } catch let validation as CaptureAttachmentValidationError {
                                let msg = validation.localizedDescription
                                if case .unreadableFile = validation {
                                    Task { @MainActor in
                                        collector.triggerFallbackOrError(index: index, message: msg)
                                    }
                                    return
                                }
                                Task { @MainActor in
                                    collector.recordError(index: index, message: msg)
                                }
                                return
                            } catch {
                                let msg = error.localizedDescription
                                Task { @MainActor in
                                    collector.triggerFallbackOrError(index: index, message: msg)
                                }
                                return
                            }
                        }
                        Task { @MainActor in
                            collector.triggerFallbackOrError(index: index, message: "Could not read dropped file.")
                        }
                    }
                } else if let candidate = matchedCandidate {
                    loadViaFileRepresentation(
                        provider: provider,
                        candidate: candidate,
                        index: index,
                        suggestedName: cleanSuggestedName,
                        collector: collector
                    )
                } else {
                    collector.recordError(index: index, message: "Unsupported dropped file.")
                }
            }
            return true
        }

        guard acceptText else { return false }
        let textProviders = Array(providers.filter(isPlainTextProvider).prefix(8))
        guard !textProviders.isEmpty else { return false }
        let collector = TextBatchCollector(total: textProviders.count, onComplete: onText)
        for (index, provider) in textProviders.enumerated() {
            let typeId = provider.hasItemConformingToTypeIdentifier(UTType.utf8PlainText.identifier)
                ? UTType.utf8PlainText.identifier
                : provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier)
                    ? UTType.plainText.identifier
                    : UTType.text.identifier
            provider.loadItem(forTypeIdentifier: typeId, options: nil) { item, _ in
                let text = decodeDroppedText(from: item)
                Task { @MainActor in
                    collector.record(index: index, text: text)
                }
            }
        }
        return true
    }

    @MainActor
    @discardableResult
    static func pasteFromClipboard(
        allowPlainText: Bool,
        onAttachments: @escaping @MainActor ([CaptureStagedAttachment], [String]) -> Void,
        onText: @escaping @MainActor ([String]) -> Void
    ) -> Bool {
        let providers = UIPasteboard.general.itemProviders
        if !providers.isEmpty {
            let handled = handleDrop(
                providers: providers,
                acceptText: allowPlainText,
                onAttachments: onAttachments,
                onText: onText
            )
            if handled { return true }
        }
        let pastedImages = UIPasteboard.general.images ?? []
        if !pastedImages.isEmpty {
            var built: [CaptureStagedAttachment] = []
            var errors: [String] = []
            for (idx, image) in pastedImages.prefix(CaptureStagedAttachment.maxAttachments).enumerated() {
                guard let jpeg = image.jpegData(compressionQuality: 0.85) else { continue }
                let name = pastedImages.count == 1 ? "Pasted-Image.jpg" : "Pasted-Image-\(idx + 1).jpg"
                do {
                    let attachment = try CaptureStagedAttachmentLoader.build(
                        data: jpeg,
                        fileName: name,
                        kind: .image,
                        mimeType: "image/jpeg",
                        isTextBased: false
                    )
                    built.append(attachment)
                } catch {
                    errors.append(error.localizedDescription)
                }
            }
            if !built.isEmpty || !errors.isEmpty {
                onAttachments(built, errors)
                return true
            }
        }
        if allowPlainText, let text = UIPasteboard.general.string, !text.isEmpty {
            onText([text])
            return true
        }
        return false
    }
}

struct CaptureDropDelegate: DropDelegate {
    @Binding var isTargeted: Bool
    @Binding var isFileDrop: Bool
    let acceptText: Bool
    let onAttachments: @MainActor ([CaptureStagedAttachment], [String]) -> Void
    let onText: @MainActor ([String]) -> Void

    private var supportedTypes: [UTType] {
        acceptText ? CaptureDropSupport.acceptedUTTypes : CaptureDropSupport.fileOnlyUTTypes
    }

    func validateDrop(info: DropInfo) -> Bool {
        info.hasItemsConforming(to: supportedTypes)
    }

    func dropEntered(info: DropInfo) {
        isFileDrop = info.hasItemsConforming(to: CaptureDropSupport.fileOnlyUTTypes)
        isTargeted = true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        isFileDrop = info.hasItemsConforming(to: CaptureDropSupport.fileOnlyUTTypes)
        return DropProposal(operation: .copy)
    }

    func dropExited(info: DropInfo) {
        isTargeted = false
    }

    func performDrop(info: DropInfo) -> Bool {
        isTargeted = false
        let providers = info.itemProviders(for: supportedTypes)
        return CaptureDropSupport.handleDrop(
            providers: providers,
            acceptText: acceptText,
            onAttachments: onAttachments,
            onText: onText
        )
    }
}
