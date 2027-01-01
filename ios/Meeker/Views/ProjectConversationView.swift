import MeekerCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Per-account, in-memory threads. A project can be closed while its job finishes.
@MainActor
final class ProjectChatStore {
    private static let maxCachedThreads = 12
    private var owner: String?
    private var threads: [String: ProjectChatSession] = [:]
    private var recentOrder: [String] = []

    func session(for itemID: String, userID: String) -> ProjectChatSession {
        if owner != userID {
            reset()
            owner = userID
        }
        recentOrder.removeAll { $0 == itemID }
        recentOrder.append(itemID)
        if let saved = threads[itemID] { return saved }
        let thread = ProjectChatSession()
        threads[itemID] = thread
        enforceCap(keeping: itemID)
        return thread
    }

    /// Evicts idle project chat threads under memory pressure while preserving any active
    /// submission or the most recently opened thread.
    func trimInactiveThreads() {
        let keepRecent = Set(recentOrder.suffix(2))
        let victims = threads.keys.filter { key in
            !keepRecent.contains(key) && threads[key]?.submitting == nil
        }
        for key in victims {
            if let thread = threads.removeValue(forKey: key) {
                thread.draft = ""
                thread.stagedAttachments.removeAll()
                thread.turns.removeAll()
            }
            recentOrder.removeAll { $0 == key }
        }
    }

    private func enforceCap(keeping protectedID: String) {
        while threads.count > Self.maxCachedThreads {
            guard let victim = recentOrder.first(where: { $0 != protectedID && threads[$0]?.submitting == nil }) else {
                break
            }
            if let thread = threads.removeValue(forKey: victim) {
                thread.draft = ""
                thread.turns.removeAll()
            }
            recentOrder.removeAll { $0 == victim }
        }
    }

    func reset() {
        for thread in threads.values {
            thread.draft = ""
            thread.stagedAttachments.removeAll()
            thread.turns.removeAll()
        }
        threads.removeAll()
        recentOrder.removeAll()
        owner = nil
    }
}

/// The project keeps its conversation as the reader switches between tabs.
/// Only sent prompts go to Memory. Local results and drafts stay in the thread.
@Observable @MainActor
final class ProjectChatSession {
    var draft = ""
    var stagedAttachments: [CaptureStagedAttachment] = []
    var isAttachingSources = false
    fileprivate var turns: [ProjectTurn] = []
    fileprivate var submitting: UUID?
    fileprivate var lastDeck: UUID?
}

private struct ProjectTurn: Identifiable {
    let id = UUID()
    let prompt: String
    var result: Result

    enum Result {
        case loading(String)
        case math(LiveMathExpression, String?)
        case visual(LiveGeneratedImage, String?)
        case mathAndVisual(LiveMathExpression, LiveGeneratedImage, String?)
        case answer(String)
        case matches(String)
        case format(PeerArtifactKind)
        case proposal(ProjectDeckDraft)
        case submitted(ProjectDeckDraft)
        case error(ProjectDeckDraft, String)
    }
}

private struct ProjectDeckDraft: Identifiable {
    let id = UUID()
    let revisionURL: String?
    var directions: String
    var count: Int?
    var mode: SlideDeckMode
    var theme: VisualThemePreset
    var revising: Bool { revisionURL != nil }
    var buttonTitle: String { revising ? "Update slides" : "Create slides" }

    static func requestedCount(_ words: [String]) -> Int? {
        let spelled = ["five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
                       "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty"]
        for i in words.indices where i > 0 && ["slide", "slides"].contains(words[i]) {
            let previous = words[i - 1]
            if let num = Int(previous) { return min(30, max(5, num)) }
            if let index = spelled.firstIndex(of: previous) { return index + 5 }
        }
        return nil
    }
}

struct ProjectConversationView: View {
    @Environment(\.scenePhase) private var scenePhase
    @Bindable var session: ProjectChatSession
    let model: MeekerAppModel
    let item: ActionItem
    let title: String
    let scope: String
    let userSources: [UserSourceAttachment]
    let webSources: [GroundingSource]
    let startWithVoice: Bool
    var isSidePane: Bool = false
    var autoFocus: Bool = true
    var focusTrigger: Int = 0
    var voiceTrigger: Int = 0
    let onAttach: () -> Void
    let onNavigate: (ProjectWorkspaceTab) -> Void
    let onCreate: (PeerArtifactKind, String) -> Void
    var onCloseSidePane: (() -> Void)? = nil
    var onFocusChanged: ((Bool) -> Void)? = nil

    @State private var editing: ProjectDeckDraft?
    @State private var speech = SpeechCaptureEngine()
    @State private var micWarning: String?
    @State private var startingMic = false
    @State private var active = false
    @State private var started = false
    @State private var isPaneDropTargeted = false
    @State private var isComposerDropTargeted = false
    @State private var isFieldDropTargeted = false
    @State private var isFileDropTargeted = false
    @FocusState private var focused: Bool

    private var isDropTargeted: Bool { isPaneDropTargeted || isComposerDropTargeted || isFieldDropTargeted }
    private var hasStagedAttachments: Bool { !session.stagedAttachments.isEmpty }
    private var canSend: Bool {
        !session.isAttachingSources
            && (!session.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || hasStagedAttachments)
    }
    private var composerPlaceholder: String {
        if speech.isRecording { return "Listening…" }
        guard hasStagedAttachments else { return "Ask this project" }
        let count = session.stagedAttachments.count
        let allPDF = session.stagedAttachments.allSatisfy { $0.kind == .pdf }
        if count == 1 {
            return allPDF ? "Add instructions for this PDF…" : "Add instructions for this file…"
        }
        return allPDF ? "Add instructions for these \(count) PDFs…" : "Add instructions for these \(count) files…"
    }

    var body: some View {
        VStack(spacing: 0) {
            if isSidePane {
                HStack(spacing: 8) {
                    Image(systemName: "bubble.left.and.text.bubble.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MeekerTheme.amber)
                        .accessibilityHidden(true)
                    Text("Project chat")
                        .font(.subheadline.weight(.semibold))
                    Spacer(minLength: 4)
                    if let onCloseSidePane {
                        Button(action: onCloseSidePane) {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 28)
                                .background(Color.primary.opacity(0.06), in: Circle())
                                .higTouchTarget()
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        .accessibilityLabel("Hide project chat")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            } else {
                Button { onNavigate(.sources) } label: {
                    VStack(spacing: 4) {
                        Text(title).font(.headline).lineLimit(2)
                        Text(scope).font(.subheadline).foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(12)
                }
                .buttonStyle(.plain)
            }
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 24) {
                        if session.turns.isEmpty {
                            introduction
                        }
                        ForEach(session.turns) { turn in
                            exchange(turn).id(turn.id)
                        }
                    }
                    .padding(isSidePane ? 16 : 18)
                    .frame(maxWidth: isSidePane ? .infinity : 760, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: session.turns.count, initial: true) {
                    if let id = session.turns.last?.id {
                        proxy.scrollTo(id, anchor: .bottom)
                    }
                }
            }
            composer
                .frame(maxWidth: isSidePane ? .infinity : 760)
                .frame(maxWidth: .infinity)
        }
        .overlay {
            if isDropTargeted {
                ZStack {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(MeekerTheme.amber.opacity(0.08))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .strokeBorder(MeekerTheme.amber, style: StrokeStyle(lineWidth: 2.5, dash: [8, 6]))
                        )
                        .padding(8)
                    HStack(spacing: 8) {
                        Image(systemName: isFileDropTargeted ? "doc.badge.plus" : "text.badge.plus")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(MeekerTheme.amber)
                        Text(isFileDropTargeted ? "Drop PDFs or files to attach" : "Drop text into message")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(.regularMaterial, in: Capsule())
                    .overlay(Capsule().stroke(MeekerTheme.amber.opacity(0.45), lineWidth: 1))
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
                if active && !focused && !session.isAttachingSources && editing == nil {
                    Button("Paste into Project Chat") {
                        pasteIntoProjectChat(allowPlainText: true)
                    }
                    .keyboardShortcut("v", modifiers: .command)
                }
                if active && !session.isAttachingSources && editing == nil {
                    Button("Paste file or image into Project Chat") {
                        pasteIntoProjectChat(allowPlainText: false)
                    }
                    .keyboardShortcut("v", modifiers: [.command, .option])
                }
            }
            .frame(width: 0, height: 0)
            .opacity(0.001)
            .accessibilityHidden(true)
        }
        .sheet(item: $editing) { draft in
            ProjectDeckEditor(title: title, draft: draft) { approved in
                editing = nil
                guard let turn = session.turns.first(where: {
                    if case let .proposal(proposal) = $0.result { return proposal.id == approved.id }
                    return false
                }) else { return }
                submit(approved, for: turn.id)
            }
            .macSpaciousSheetSizing()
        }
        .onAppear {
            active = true
            guard !started else { return }
            started = true
            if startWithVoice { beginDictation() }
            else if autoFocus { focused = true }
        }
        .onChange(of: focusTrigger) { _, _ in
            focused = true
        }
        .onChange(of: voiceTrigger) { _, _ in
            beginDictation()
        }
        .onChange(of: focused) { _, isFocused in
            onFocusChanged?(isFocused)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { stopDictation() }
        }
        .onDisappear {
            active = false
            onFocusChanged?(false)
            stopDictation()
        }
    }

    private var introduction: some View {
        VStack(alignment: .leading, spacing: 14) {
            Image("VoiceOrb").resizable().scaledToFit().frame(width: 46, height: 46)
                .accessibilityHidden(true)
            Text("Ask this project").font(.title2.bold())
            Text("Search saved passages on this device or describe what you’d like to make. Sent messages are saved in Memory. You’ll review changes before they start.")
                .foregroundStyle(.secondary)
            ForEach(["What are the key findings?", "Make six slides for the field team"], id: \.self) { prompt in
                Button(prompt) { session.draft = prompt; send() }
                    .multilineTextAlignment(.leading)
                    .buttonStyle(.bordered)
            }
        }
    }

    private func exchange(_ turn: ProjectTurn) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(turn.prompt)
                .padding(14)
                .background(MeekerTheme.amber.opacity(0.11), in: RoundedRectangle(cornerRadius: 20))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 36)
            HStack(alignment: .top, spacing: 10) {
                Image("VoiceOrb").resizable().scaledToFit().frame(width: 32, height: 32)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 12) {
                    switch turn.result {
                    case let .loading(status):
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(status).foregroundStyle(.secondary)
                        }
                    case let .math(expr, note):
                        MathExpressionCardView(expression: expr)
                        if let note, !note.isEmpty, note != expr.note {
                            MathAwareText(text: note, font: .body, fontSizePt: 15, lineSpacing: 3)
                        }
                    case let .visual(image, caption):
                        LiveImageCardView(generatedImage: image)
                        if let caption, !caption.isEmpty, caption != image.caption {
                            MathAwareText(text: caption, font: .body, fontSizePt: 15, lineSpacing: 3)
                        }
                    case let .mathAndVisual(expr, image, note):
                        MathExpressionCardView(expression: expr)
                        LiveImageCardView(generatedImage: image)
                        if let note, !note.isEmpty, note != expr.note, note != image.caption {
                            MathAwareText(text: note, font: .body, fontSizePt: 15, lineSpacing: 3)
                        }
                    case let .answer(text):
                        if text.contains("\n") && (text.contains("- ") || text.contains("1. ") || text.contains("###") || text.contains("$$")) {
                            MarkdownOutlineView(markdown: text)
                        } else {
                            MathAwareText(text: text, font: .body, fontSizePt: 16, lineSpacing: 3)
                        }
                    case let .matches(text):
                        Text("Local project search").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                        MathAwareText(text: text, font: .body, fontSizePt: 16, lineSpacing: 3)
                        Button("View sources") { onNavigate(.sources) }
                    case let .format(kind):
                        Label(kind.projectLabel, systemImage: kind.iconName).font(.headline)
                        Text(kind.projectDescription)
                        Button("Review settings") { onCreate(kind, turn.prompt) }.buttonStyle(.borderedProminent)
                    case let .proposal(draft):
                        proposal(draft, for: turn.id)
                    case let .submitted(draft):
                        if session.lastDeck == turn.id {
                            ProjectDeckStatus(model: model, item: item, draft: draft, retry: {
                                update(turn.id, .proposal(draft))
                            })
                        } else {
                            Text("Google Slides").font(.headline)
                        }
                        Button("View in Artifacts") { onNavigate(.artifacts) }
                    case let .error(draft, message):
                        Text(message).foregroundStyle(.secondary)
                        Button("Review and retry") { update(turn.id, .proposal(draft)) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func proposal(_ draft: ProjectDeckDraft, for id: UUID) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(draft.revising ? "Update the current deck in Google Slides? This edits the existing file." : "Create a new deck from this project?")
            VStack(alignment: .leading, spacing: 8) {
                Label("Google Slides", systemImage: "rectangle.on.rectangle")
                    .font(.headline)
                Text([draft.count.map { "\($0) slides" } ?? "Auto length", draft.mode.shortName, draft.theme.shortName].joined(separator: " · "))
                    .foregroundStyle(.secondary).font(.subheadline)
                if let url = ExternalWebURL.validated(draft.revisionURL) {
                    Link("Check current deck", destination: url)
                } else {
                    Text("Saved to Google Drive").font(.footnote).foregroundStyle(.secondary)
                }
            }
            if session.submitting == id {
                ProgressView("Starting…")
            } else {
                HStack {
                    Button(draft.buttonTitle) { submit(draft, for: id) }.buttonStyle(.borderedProminent)
                    Button("Edit") { focused = false; editing = draft }.buttonStyle(.bordered)
                }
                .disabled(session.submitting != nil || item.isGeneratingGoogleSlides)
            }
        }
        .padding(15)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16))
    }

    private var composer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let micWarning { Text(micWarning).font(.footnote).foregroundStyle(.secondary) }
            if hasStagedAttachments {
                projectStagedAttachmentsBar
            }
            HStack(spacing: 4) {
                Button { stopDictation(); focused = false; onAttach() } label: {
                    Image(systemName: "paperclip").frame(width: 44, height: 46).contentShape(Rectangle())
                }
                .accessibilityLabel("Add a source")
                .disabled(session.isAttachingSources)
                TextField(composerPlaceholder, text: $session.draft, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($focused)
                    .disabled(speech.isRecording || session.isAttachingSources)
                    .meekerPaste()
                    .onDrop(
                        of: CaptureDropSupport.fileOnlyUTTypes,
                        delegate: makeDropDelegate(targeted: $isFieldDropTargeted, acceptText: false)
                    )
                Button {
                    if speech.isRecording { stopDictation() } else { beginDictation() }
                } label: {
                    Image(systemName: speech.isRecording ? "stop.circle.fill" : "mic")
                        .font(.title3).frame(width: 44, height: 46).contentShape(Rectangle())
                }
                .disabled(startingMic || session.isAttachingSources)
                .accessibilityLabel(speech.isRecording ? "Stop dictation" : "Dictate")
                if canSend {
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill").font(.title).frame(width: 44, height: 46)
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .accessibilityLabel(hasStagedAttachments ? "Attach files and send" : "Send")
                }
            }
            .padding(4)
            .modifier(ComposerSurface(isFocused: focused))
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .onDrop(
            of: CaptureDropSupport.acceptedUTTypes,
            delegate: makeDropDelegate(targeted: $isComposerDropTargeted, acceptText: true)
        )
    }

    private var projectStagedAttachmentsBar: some View {
        let plan = CaptureAttachmentIntent.parse(session.draft)
        let badgeTitle: String = {
            guard let artifact = plan.artifact else { return "Attach to project" }
            return "Attach · \(artifact.displayName)"
        }()
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: plan.artifact?.iconName ?? "paperclip")
                        .font(.caption.weight(.semibold))
                    Text(badgeTitle)
                        .font(.caption.weight(.semibold))
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .foregroundStyle(plan.artifact != nil ? MeekerTheme.amber : .secondary)
                .background(
                    plan.artifact != nil ? MeekerTheme.amber.opacity(0.14) : MeekerTheme.field.opacity(0.7),
                    in: Capsule()
                )
                Spacer(minLength: 4)
                if session.stagedAttachments.count < CaptureStagedAttachment.maxAttachments {
                    PasteButton(supportedContentTypes: CaptureDropSupport.fileOnlyUTTypes) { providers in
                        _ = CaptureDropSupport.handleDrop(
                            providers: providers,
                            acceptText: false,
                            onAttachments: { incoming, errors in
                                stageIncomingProjectAttachments(incoming, errors: errors)
                            },
                            onText: { _ in }
                        )
                    }
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.capsule)
                    .controlSize(.mini)
                    .disabled(session.isAttachingSources)
                    .accessibilityLabel("Paste file or image")
                }
                Button("Clear") {
                    session.stagedAttachments = []
                    MeekerHaptics.lightTap()
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
                .buttonStyle(.plain)
                .disabled(session.isAttachingSources)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(session.stagedAttachments) { attachment in
                        let badge = PeerArtifactPalette.userSourceBadge(for: attachment.kind)
                        HStack(spacing: 7) {
                            Image(systemName: attachment.kind.iconName)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(badge.color)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(attachment.fileName)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text("\(badge.label) · \(attachment.formattedByteSize)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            .frame(maxWidth: 155, alignment: .leading)
                            Button {
                                session.stagedAttachments.removeAll { $0.id == attachment.id }
                                MeekerHaptics.lightTap()
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 24, height: 24)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(session.isAttachingSources)
                            .accessibilityLabel("Remove \(attachment.fileName)")
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(badge.color.opacity(0.3), lineWidth: 1)
                        )
                    }
                }
            }
        }
    }

    private func stageIncomingProjectAttachments(_ incoming: [CaptureStagedAttachment], errors: [String]) {
        let outcome = CaptureStagedAttachmentLoader.merge(
            existing: session.stagedAttachments,
            incoming: incoming
        )
        session.stagedAttachments = outcome.merged
        if outcome.addedCount > 0 {
            MeekerHaptics.lightTap()
            focused = true
        }
        if let firstError = errors.first {
            MeekerHaptics.warning()
            model.showToast(firstError)
        } else if outcome.droppedForCap > 0 {
            model.showToast("Attached up to \(CaptureStagedAttachment.maxAttachments) files per message.")
        }
    }

    private func pasteIntoProjectChat(allowPlainText: Bool) {
        let handled = CaptureDropSupport.pasteFromClipboard(
            allowPlainText: allowPlainText,
            onAttachments: { incoming, errors in
                stageIncomingProjectAttachments(incoming, errors: errors)
            },
            onText: { droppedStrings in
                guard let merged = AppleDropPayload.merge(existingDraft: session.draft, droppedStrings: droppedStrings) else {
                    return
                }
                session.draft = merged
                focused = true
                MeekerHaptics.lightTap()
            }
        )
        if !handled && !allowPlainText {
            model.showToast("Copy a PDF, file, or screenshot first to attach it.")
        }
    }

    private func makeDropDelegate(targeted: Binding<Bool>, acceptText: Bool) -> CaptureDropDelegate {
        CaptureDropDelegate(
            isTargeted: targeted,
            isFileDrop: $isFileDropTargeted,
            acceptText: acceptText,
            onAttachments: { incoming, errors in
                stageIncomingProjectAttachments(incoming, errors: errors)
            },
            onText: { droppedStrings in
                guard let merged = AppleDropPayload.merge(existingDraft: session.draft, droppedStrings: droppedStrings) else {
                    return
                }
                session.draft = merged
                focused = true
                MeekerHaptics.lightTap()
            }
        )
    }

    private func beginDictation() {
        guard !startingMic, !speech.isRecording else { return }
        guard !model.speech.isRecording else {
            micWarning = "Finish the current recording first, or type your question."
            return
        }
        AudioBriefPlayer.shared.stop()
        micWarning = nil
        focused = false
        startingMic = true
        Task {
            defer { startingMic = false }
            let permission = await speech.requestPermissions()
            guard active else { return }
            guard permission.mic, permission.speech else {
                micWarning = "Enable Microphone and Speech Recognition in Settings or type your question."
                return
            }
            speech.onTranscriptUpdate = { [session] text in session.draft = text }
            speech.onUnexpectedStop = { url, _ in
                if let url { try? FileManager.default.removeItem(at: url) }
            }
            await speech.startRecording(appendingTo: session.draft)
            if !active { stopDictation() }
            else if !speech.isRecording { micWarning = speech.lastError ?? "Dictation unavailable. Type your question instead." }
        }
    }

    private func stopDictation() {
        speech.onTranscriptUpdate = nil
        if speech.isRecording, let url = speech.stopRecording() {
            try? FileManager.default.removeItem(at: url)
            if session.draft.isEmpty { micWarning = "No words detected. Try speaking again or type here." }
        }
    }

    private func send() {
        stopDictation()
        let prompt = session.draft.trimmingCharacters(in: .whitespacesAndNewlines)
        let attachments = session.stagedAttachments
        guard !session.isAttachingSources else { return }
        guard !prompt.isEmpty || !attachments.isEmpty else { return }
        session.draft = ""
        focused = false
        micWarning = nil

        if !attachments.isEmpty {
            sendWithAttachments(prompt: prompt, attachments: attachments)
            return
        }

        model.rememberProjectMessage(prompt, title: title)
        processPromptTurn(prompt)
    }

    private func sendWithAttachments(prompt: String, attachments: [CaptureStagedAttachment]) {
        let resolvedReportId = model.whitePaperReport(for: item)?.id
            ?? item.whitePaperId
            ?? model.googleSlidesReport(for: item)?.id
            ?? model.infographicReport(for: item)?.id
            ?? model.videoReport(for: item)?.id
        guard let reportId = resolvedReportId, !reportId.isEmpty else {
            session.draft = prompt
            model.showToast("Create a brief or white paper for this project before attaching files.")
            return
        }

        session.stagedAttachments = []
        session.isAttachingSources = true
        let displayPrompt = CaptureAttachmentIntent.formatTurnTranscript(
            prompt: prompt,
            fileNames: attachments.map(\.fileName)
        )
        model.rememberProjectMessage(displayPrompt, title: title)
        let initialStatus = attachments.count == 1
            ? "Attaching \(attachments[0].fileName)…"
            : "Attaching 1 of \(attachments.count) files…"
        let turn = ProjectTurn(prompt: displayPrompt, result: .loading(initialStatus))
        let turnId = turn.id
        session.turns.append(turn)

        Task {
            defer { session.isAttachingSources = false }
            let prepared = await MeekerAppModel.normalizeCaptureAttachmentsForUpload(attachments)
            if prepared.count > 1 {
                update(turnId, .loading("Attaching \(prepared.count) files in parallel…"))
            }
            let batch = await model.attachPreparedSourcesWithBoundedConcurrency(
                prepared,
                to: item,
                reportId: reportId,
                maxConcurrent: 2
            ) { completed, total, upcoming in
                guard total > 1, completed < total else { return }
                let suffix = upcoming.map { " (\($0))" } ?? ""
                update(turnId, .loading("Attached \(completed) of \(total) files\(suffix)…"))
            }
            let attachedNames = batch.attachedNames
            let failedNames = batch.failedNames

            guard !attachedNames.isEmpty else {
                session.stagedAttachments = attachments
                if session.draft.isEmpty && !prompt.isEmpty { session.draft = prompt }
                update(turnId, .answer("Could not attach the dropped files. Please try again."))
                return
            }

            if prompt.isEmpty {
                let note = failedNames.isEmpty
                    ? "Attached \(attachedNames.joined(separator: ", ")) to this project."
                    : "Attached \(attachedNames.joined(separator: ", ")). Couldn’t attach: \(failedNames.joined(separator: ", "))."
                update(turnId, .answer(note))
                return
            }

            let plan = CaptureAttachmentIntent.parse(prompt)
            if let artifact = plan.artifact {
                if artifact == .slides {
                    let formatReq = ProjectFormat(prompt)
                    let report = model.googleSlidesReport(for: item)
                    let editingDeck = formatReq.isRevision
                    let url = editingDeck ? (report?.googleSlidesUrl ?? item.googleSlidesUrl) : nil
                    let theme = VisualThemePreset.resolve(
                        url != nil ? report?.googleSlidesThemeId : model.preferences.defaultSlidesThemeId,
                        fallbackStyle: report?.googleSlidesStyle ?? model.preferences.reportStyle
                    )
                    update(turnId, .proposal(ProjectDeckDraft(
                        revisionURL: url,
                        directions: prompt,
                        count: plan.slideCount ?? (url != nil ? report?.googleSlidesCount : item.requestedSlideCount),
                        mode: plan.slideDeckMode ?? report?.googleSlidesMode ?? model.preferences.brandKit?.defaultDeckMode ?? .strategy,
                        theme: theme
                    )))
                } else {
                    update(turnId, .format(artifact))
                }
                return
            }

            update(turnId, .matches(localPassages(prompt)))
        }
    }

    private func processPromptTurn(_ prompt: String) {
        let formatReq = ProjectFormat(prompt)
        if formatReq.target != nil {
            session.turns.append(ProjectTurn(prompt: prompt, result: request(prompt)))
            return
        }

        let hasPriorMath = session.turns.contains {
            if case .math = $0.result { return true }
            if case .mathAndVisual = $0.result { return true }
            return false
        }
        let hasPriorVisual = session.turns.contains {
            if case .visual = $0.result { return true }
            if case .mathAndVisual = $0.result { return true }
            return false
        }
        if let assistantMode = CaptureIntent.directAssistantMode(prompt, hasPriorMath: hasPriorMath, hasPriorVisual: hasPriorVisual),
           (assistantMode == .math || assistantMode == .visual || assistantMode == .mathAndVisual),
           !model.cloudSettings.serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let status: String = switch assistantMode {
            case .visual: "Creating graph…"
            case .mathAndVisual: "Solving & graphing…"
            default: "Solving equation…"
            }
            let turn = ProjectTurn(prompt: prompt, result: .loading(status))
            let turnId = turn.id
            session.turns.append(turn)
            let projectBrief = [
                title,
                model.whitePaperReport(for: item)?.abstract ?? item.condensedAnswer ?? "",
                String((model.whitePaperReport(for: item)?.markdown ?? item.detailedAnswer ?? "").prefix(1800)),
            ].filter { !$0.isEmpty }.joined(separator: "\n\n")
            let lastMath = session.turns.reversed().compactMap { t -> LiveMathExpression? in
                if case let .math(expr, _) = t.result { return expr }
                if case let .mathAndVisual(expr, _, _) = t.result { return expr }
                return nil
            }.first
            let history = session.turns.dropLast().suffix(6).compactMap { t -> CaptureAssistantTurn? in
                CaptureAssistantTurn(role: "user", text: t.prompt)
            }
            Task {
                do {
                    let res = try await model.askCaptureAssistant(
                        message: prompt,
                        history: history,
                        lastMath: lastMath,
                        projectContext: projectBrief,
                        preferredMode: assistantMode
                    )
                    if let expr = res.mathExpression, let img = res.image, !img.imageBase64.isEmpty {
                        update(turnId, .mathAndVisual(expr, img, res.reply))
                    } else if let expr = res.mathExpression {
                        update(turnId, .math(expr, res.reply))
                    } else if let img = res.image, !img.imageBase64.isEmpty {
                        update(turnId, .visual(img, res.reply))
                    } else if !res.reply.isEmpty {
                        update(turnId, .answer(res.reply))
                    } else {
                        update(turnId, .matches(localPassages(prompt)))
                    }
                } catch {
                    update(turnId, .matches(localPassages(prompt)))
                }
            }
            return
        }

        session.turns.append(ProjectTurn(prompt: prompt, result: request(prompt)))
    }

    @inline(never)
    private func request(_ prompt: String) -> ProjectTurn.Result {
        let request = ProjectFormat(prompt)
        let words = request.words
        guard let target = request.target else { return .matches(localPassages(prompt)) }
        guard target == .slides else { return .format(target) }
        let report = model.googleSlidesReport(for: item)
        let editingDeck = request.isRevision || (words.contains("slide") && ProjectDeckDraft.requestedCount(words) == nil)
        let url = editingDeck ? report?.googleSlidesUrl ?? item.googleSlidesUrl : nil
        let theme = VisualThemePreset.resolve(
            url != nil ? report?.googleSlidesThemeId : model.preferences.defaultSlidesThemeId,
            fallbackStyle: report?.googleSlidesStyle ?? model.preferences.reportStyle
        )
        return .proposal(ProjectDeckDraft(
            revisionURL: url, directions: prompt,
            count: ProjectDeckDraft.requestedCount(words) ?? (url != nil ? report?.googleSlidesCount : item.requestedSlideCount),
            mode: report?.googleSlidesMode ?? model.preferences.brandKit?.defaultDeckMode ?? .strategy, theme: theme
        ))
    }

    @inline(never)
    private func localPassages(_ prompt: String) -> String {
        let keywords = ProjectPassageSearch.keywords(in: prompt)
        let report = model.whitePaperReport(for: item)
        var search = ProjectPassageSearch(keywords: keywords)
        search.include(report?.abstract ?? item.condensedAnswer ?? "", source: "Brief")
        search.include(report?.markdown ?? item.detailedAnswer ?? "", source: "Project")
        let liveSources = report?.userSources ?? userSources
        for source in liveSources {
            search.include(source.summary, source: source.title)
            search.include(source.extractedExcerpt, source: source.title)
            for point in source.keyPoints ?? [] { search.include(point, source: source.title) }
        }
        for source in webSources where !keywords.isEmpty { search.include(source.title, source: source.uri) }
        let best = search.results
        return best.isEmpty ? "No matching passages in the saved brief or sources. Try another keyword or add a source." : best.joined(separator: "\n\n")
    }

    private func update(_ id: UUID, _ result: ProjectTurn.Result) {
        guard let index = session.turns.firstIndex(where: { $0.id == id }) else { return }
        session.turns[index].result = result
    }

    @inline(never)
    private func submit(_ draft: ProjectDeckDraft, for id: UUID) {
        guard session.submitting == nil, !item.isGeneratingGoogleSlides else { return }
        if (item.userSourceCount ?? 0) > 0 && model.whitePaperReport(for: item) == nil && draft.revisionURL == nil {
            update(id, .error(draft, "The source report is still loading. Refresh the project before creating slides."))
            return
        }
        session.submitting = id
        Task {
            defer { session.submitting = nil }
            do {
                if let expectedURL = draft.revisionURL {
                    guard let report = model.googleSlidesReport(for: item), report.googleSlidesUrl == expectedURL else {
                        update(id, .error(draft, "The current deck has changed. Ask again to review the latest version."))
                        return
                    }
                    try await model.refineGoogleSlidesDeck(
                        for: item, report: report, instructions: draft.directions, style: draft.theme.baseStyle,
                        visualTheme: draft.theme.id, createNewVariant: false, deckMode: draft.mode,
                        targetSlideCount: draft.count)
                } else {
                    try await model.startGoogleSlidesDeck(
                        for: item, report: model.whitePaperReport(for: item),
                        style: draft.theme.baseStyle, visualTheme: draft.theme.id, createNewVariant: true,
                        deckMode: draft.mode, targetSlideCount: draft.count, instructions: draft.directions, force: true)
                }
                session.lastDeck = id
                update(id, .submitted(draft))
            } catch {
                update(id, .error(draft, error.localizedDescription))
            }
        }
    }
}

private struct ProjectDeckStatus: View {
    let model: MeekerAppModel
    let item: ActionItem
    let draft: ProjectDeckDraft
    let retry: () -> Void

    var body: some View {
        let report = model.googleSlidesReport(for: item)
        let progress = report?.googleSlidesProgress ?? item.googleSlidesProgress ?? 0
        VStack(alignment: .leading, spacing: 12) {
            if item.isGeneratingGoogleSlides || report?.isGeneratingGoogleSlides == true {
                Text(draft.revising ? "Updating slides" : "Creating slides").font(.headline)
                ProgressView(value: Double(min(100, max(0, progress))), total: 100)
                Text(report?.googleSlidesStage ?? "You can leave while this finishes.").font(.subheadline)
            } else if report?.googleSlidesStatus == .failed || item.googleSlidesStatus == .failed {
                Text(report?.googleSlidesError ?? "Slides couldn’t finish.")
                Button("Review and retry", action: retry).buttonStyle(.bordered)
            } else if let url = ExternalWebURL.validated(report?.googleSlidesUrl ?? item.googleSlidesUrl) {
                Label(draft.revising ? "Deck updated" : "Your slides are ready", systemImage: "checkmark.circle.fill")
                    .font(.headline)
                Text(report?.googleSlidesTitle ?? item.title)
                Link("Open in Slides", destination: url).buttonStyle(.borderedProminent)
            } else {
                Text("Check Studio for the latest progress.")
            }
        }
    }
}

private struct ProjectDeckEditor: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    @State var draft: ProjectDeckDraft
    let approve: (ProjectDeckDraft) -> Void
    @State private var themePicker = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    Text(title).font(.title2.bold())
                    Text(draft.revising ? "Update this deck at the same link." : "New Google Slides presentation")
                        .foregroundStyle(.secondary)
                    SlidesCreatorOptionsView(selectedDeckMode: $draft.mode, selectedSlideCount: $draft.count,
                        instructions: $draft.directions, activeTheme: draft.theme, onOpenThemePicker: { themePicker = true })
                }
                .padding(20)
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle("Edit slides")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                Button { approve(draft) } label: {
                    Text(draft.buttonTitle).font(.headline).frame(maxWidth: .infinity, minHeight: 40)
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft.revising && draft.directions.trimmingCharacters(in: .whitespacesAndNewlines).count < 3)
                .padding()
            }
            .sheet(isPresented: $themePicker) {
                VisualThemePickerSheet(title: "Slides theme", subtitle: title, selectedThemeId: draft.theme.id) {
                    draft.theme = $0
                }
            }
        }
        .tint(MeekerTheme.amber)
    }
}
