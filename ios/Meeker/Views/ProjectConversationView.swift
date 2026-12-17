import MeekerCore
import SwiftUI

/// Per-account, in-memory threads. A project can be closed while its job finishes.
@MainActor
final class ProjectChatStore {
    private var owner: String?
    private var threads: [String: ProjectChatSession] = [:]

    func session(for itemID: String, userID: String) -> ProjectChatSession {
        if owner != userID {
            reset()
            owner = userID
        }
        if let saved = threads[itemID] { return saved }
        let thread = ProjectChatSession()
        threads[itemID] = thread
        return thread
    }

    func reset() {
        for thread in threads.values {
            thread.draft = ""
            thread.turns.removeAll()
        }
        threads.removeAll()
        owner = nil
    }
}

/// The project keeps its conversation as the reader switches between tabs.
/// Only sent prompts go to Memory. Local results and drafts stay in the thread.
@Observable @MainActor
final class ProjectChatSession {
    var draft = ""
    fileprivate var turns: [ProjectTurn] = []
    fileprivate var submitting: UUID?
    fileprivate var lastDeck: UUID?
}

private struct ProjectTurn: Identifiable {
    let id = UUID()
    let prompt: String
    var result: Result

    enum Result {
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
    let onAttach: () -> Void
    let onNavigate: (ProjectWorkspaceTab) -> Void
    let onCreate: (PeerArtifactKind, String) -> Void

    @State private var editing: ProjectDeckDraft?
    @State private var speech = SpeechCaptureEngine()
    @State private var micWarning: String?
    @State private var startingMic = false
    @State private var active = false
    @State private var started = false
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            Button { onNavigate(.sources) } label: {
                VStack(spacing: 4) {
                    Text(title).font(.headline).lineLimit(2)
                    Text(scope).font(.subheadline).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(12)
            }
            .buttonStyle(.plain)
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
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: session.turns.count, initial: true) {
                    if let id = session.turns.last?.id {
                        proxy.scrollTo(id, anchor: .bottom)
                    }
                }
            }
            composer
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
        }
        .onAppear {
            active = true
            guard !started else { return }
            started = true
            if startWithVoice { beginDictation() }
            else { focused = true }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { stopDictation() }
        }
        .onDisappear {
            active = false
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
                    case let .matches(text):
                        Text("Local project search").font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                        Text(text).lineSpacing(3).textSelection(.enabled)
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
                        Button("View in Studio") { onNavigate(.studio) }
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
                if let raw = draft.revisionURL, let url = URL(string: raw) {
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
            HStack(spacing: 4) {
                Button { stopDictation(); focused = false; onAttach() } label: {
                    Image(systemName: "paperclip").frame(width: 44, height: 46).contentShape(Rectangle())
                }
                .accessibilityLabel("Add a source")
                TextField(speech.isRecording ? "Listening…" : "Ask this project", text: $session.draft, axis: .vertical)
                    .lineLimit(1...5)
                    .focused($focused)
                    .disabled(speech.isRecording)
                    .meekerPaste()
                Button {
                    if speech.isRecording { stopDictation() } else { beginDictation() }
                } label: {
                    Image(systemName: speech.isRecording ? "stop.circle.fill" : "mic")
                        .font(.title3).frame(width: 44, height: 46).contentShape(Rectangle())
                }
                .disabled(startingMic)
                .accessibilityLabel(speech.isRecording ? "Stop dictation" : "Dictate")
                if !session.draft.isEmpty {
                    Button(action: send) {
                        Image(systemName: "arrow.up.circle.fill").font(.title).frame(width: 44, height: 46)
                    }
                    .accessibilityLabel("Send")
                }
            }
            .padding(4)
            .modifier(ComposerSurface(isFocused: focused))
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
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
        guard !prompt.isEmpty else { return }
        session.draft = ""
        focused = false
        micWarning = nil
        model.rememberProjectMessage(prompt, title: title)
        session.turns.append(ProjectTurn(prompt: prompt, result: request(prompt)))
    }

    @inline(never)
    private func request(_ prompt: String) -> ProjectTurn.Result {
        let words = prompt.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let tokens = Set(words)
        let change = !tokens.isDisjoint(with: ["update", "revise", "edit", "change", "replace", "shorten", "refine", "rewrite"])
        let create = !tokens.isDisjoint(with: ["make", "create", "generate", "build", "write", "produce", "draft", "turn", "design", "prepare", "add"])
        if create || change {
            // An explicit audio target can follow the source, as in "turn this report into an immersive podcast".
            if prompt.localizedCaseInsensitiveContains("immersive podcast")
                || prompt.localizedCaseInsensitiveContains("immersive audio") {
                return .format(.audio)
            }
            let slide = !tokens.isDisjoint(with: ["slides", "slide", "deck", "presentation"])
            if slide {
                let report = model.googleSlidesReport(for: item)
                let editingDeck = change || (tokens.contains("slide") && ProjectDeckDraft.requestedCount(words) == nil)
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
            let formats: [(PeerArtifactKind, Set<String>)] = [
                (.whitePaper, ["paper", "report"]), (.googleDoc, ["document", "doc"]),
                (.googleSheet, ["workbook", "spreadsheet", "sheet"]), (.infographic, ["infographic", "poster"]),
                (.video, ["video", "film"]), (.audio, ["audio", "podcast", "audiobook"]), (.parallaxStory, ["story"])
            ]
            if let format = formats.first(where: { !tokens.isDisjoint(with: $0.1) }) {
                return .format(format.0)
            }
        }
        return .matches(localPassages(tokens))
    }

    @inline(never)
    private func localPassages(_ words: Set<String>) -> String {
        let ignored: Set<String> = ["what", "where", "which", "from", "about", "this", "these", "that", "have", "does", "project", "with", "show", "your", "tell", "give", "findings", "summary", "summarize", "sources"]
        let keywords = words.subtracting(ignored).filter { $0.count > 3 }
        let report = model.whitePaperReport(for: item)
        var passages: [(String, Int)] = []
        func include(_ text: String, source: String) {
            for line in text.split(whereSeparator: \.isNewline) {
                let clean = line.trimmingCharacters(in: .whitespacesAndNewlines)
                guard clean.count >= 20, !clean.hasPrefix("!["), !clean.hasPrefix("|") else { continue }
                let score = keywords.filter { clean.localizedCaseInsensitiveContains($0) }.count
                guard score > 0 || keywords.isEmpty else { continue }
                let excerpt = String(clean.prefix(450)) + (clean.count > 450 ? "…" : "")
                let entry = "\(source)\n\(excerpt)"
                if !passages.contains(where: { $0.0 == entry }) { passages.append((entry, score)) }
            }
        }
        include(report?.abstract ?? item.condensedAnswer ?? "", source: "Brief")
        include(report?.markdown ?? item.detailedAnswer ?? "", source: "Project")
        for source in userSources {
            include(source.summary, source: source.title)
            include(source.extractedExcerpt, source: source.title)
            for point in source.keyPoints ?? [] { include(point, source: source.title) }
        }
        for source in webSources where !keywords.isEmpty { include(source.title, source: source.uri) }
        let best = passages.sorted { $0.1 > $1.1 }.prefix(3).map(\.0)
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
            } else if let raw = report?.googleSlidesUrl ?? item.googleSlidesUrl, let url = URL(string: raw) {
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
