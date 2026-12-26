import MeekerCore
import QuickLook
import SwiftUI

private enum MemoryRoute: Hashable {
    case answer
    case conversation(String)
    case history
}

private extension MeekerSession {
    var isImportedSource: Bool { id.hasPrefix("src_") }
    var memorySource: (name: String, icon: String)? {
        if id.hasPrefix("mtg_") { return ("Meeting", "person.2") }
        if id.hasPrefix("sess_live_") { return ("Live Companion", "waveform") }
        if isImportedSource { return ("Imported source", "doc.text") }
        if id.hasPrefix("project_") { return ("Project message", "folder") }
        if id.hasPrefix("manual_") { return ("Manual entry", "square.and.pencil") }
        return nil
    }
    var archiveDate: Date { DateFormatting.parseISO(updatedAt) ?? .distantPast }
}

struct MemoryView: View {
    @Environment(\.openWindow) private var openWindow
    @Bindable var model: MeekerAppModel
    @State private var path: [MemoryRoute] = []
    @State private var question = ""
    @State private var search = ""
    @State private var selectedTopic: MemoryTopic?
    @State private var dialog: ConversationDialog?
    @State private var editing: MeekerSession?
    @State private var previewURL: URL?
    @State private var isExportingDigest = false
    @FocusState private var focused: Field?
    private enum Field { case question, search }

    private var filtering: Bool { focused == .search || !search.isEmpty || selectedTopic != nil }

    private var results: [MeekerSession] {
        // filterSessions already requires every whitespace-delimited term.
        let query = selectedTopic.map { "\($0.id) \(search)" } ?? search
        return ActionSyncMerger.filterSessions(model.sessions, query: query)
    }

    private var days: [Date: [MeekerSession]] {
        Dictionary(grouping: model.sessions) { Calendar.current.startOfDay(for: $0.archiveDate) }
    }

    var body: some View {
        let waiting = model.memoryWaiting
        NavigationStack(path: $path) {
            List {
                HStack {
                    Text("Memory")
                        .font(.largeTitle.bold())
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button {
                        path.append(.history)
                    } label: {
                        Image(systemName: "square.and.arrow.up")
                            .font(.title2.weight(.medium))
                            .frame(width: 44, height: 44)
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel("History & exports")
                    .accessibilityIdentifier("memory.history")
                }
                .listRowInsets(EdgeInsets(top: 10, leading: 18, bottom: 10, trailing: 18))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                VStack(spacing: 14) {
                    if !filtering {
                        MemoryComposer(text: $question, busy: model.isSearchingMemory,
                                       isFocused: focused == .question, submit: ask)
                            .focused($focused, equals: .question)
                        if focused == .question && question.isEmpty {
                            promptSuggestions
                        }
                    }
                    searchField
                    if filtering { topicFilters }
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 8, leading: 18, bottom: 12, trailing: 18))

                if filtering {
                    let matches = results
                    if matches.isEmpty {
                        ContentUnavailableView.search(text: search.isEmpty ? selectedTopic?.label ?? "" : search)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    } else {
                        sectionTitle("\(matches.count) conversation\(matches.count == 1 ? "" : "s")")
                        rows(for: matches, waiting: waiting)
                    }
                } else if model.sessions.isEmpty {
                    ContentUnavailableView("No conversations yet", systemImage: "bubble.left.and.bubble.right",
                                           description: Text("Speak or type in Capture to start a conversation."))
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                } else {
                    let groups = days
                    ForEach(groups.keys.sorted(by: >), id: \.self) { day in
                        sectionTitle(dayTitle(day))
                        rows(for: groups[day] ?? [], waiting: waiting)
                    }
                    Button {
                        guard !isExportingDigest else { return }
                        isExportingDigest = true
                        Task {
                            defer { isExportingDigest = false }
                            previewURL = await weeklyDigest(model)
                        }
                    } label: {
                        Label("Weekly digest", systemImage: "calendar")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .disabled(isExportingDigest)
                    .foregroundStyle(.primary)
                    .hoverEffect(.highlight)
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(MeekerTheme.canvas)
            .scrollDismissesKeyboard(.interactively)
            .accessibilityRotor("Waiting Items") {
                let visible = filtering ? results : model.sessions
                let counts = Dictionary(uniqueKeysWithValues: visible.map { ($0.id, waiting.count(for: $0)) })
                ForEach(AppleAccessibilityRotorBuilder.waitingSessionEntries(sessions: visible, waitingCounts: counts)) { entry in
                    AccessibilityRotorEntry(entry.label, id: entry.id)
                }
            }
            .accessibilityRotor("Imported Sources") {
                let visible = filtering ? results : model.sessions
                ForEach(AppleAccessibilityRotorBuilder.importedSourceEntries(sessions: visible)) { entry in
                    AccessibilityRotorEntry(entry.label, id: entry.id)
                }
            }
            .navigationTitle("Memory")
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: MemoryRoute.self) { route in
                destination(route)
                    .toolbar(.visible, for: .navigationBar)
            }
            .modifier(ConversationAlerts(model: model, dialog: $dialog))
            .sheet(item: $editing) { MemoryEditor(model: model, session: $0) }
            .quickLookPreview($previewURL)
            .refreshable { await model.checkCloudHealthAndSync() }
            .onChange(of: model.memorySearchFocusNonce) { _, _ in
                path.removeAll()
                focused = .search
            }
            .onChange(of: model.requestedMemorySessionId, initial: true) { _, sessionId in
                guard let sessionId else { return }
                model.requestedMemorySessionId = nil
                guard let validId = AppleWindowSceneID.validatedSessionID(sessionId) else { return }
                path = [.conversation(validId)]
            }
            .onKeyPress(.escape) {
                guard filtering else { return .ignored }
                search = ""
                selectedTopic = nil
                focused = nil
                return .handled
            }
        }
    }

    @ViewBuilder private func destination(_ route: MemoryRoute) -> some View {
        switch route {
        case .answer:
            MemoryAnswerView(model: model)
        case .conversation(let id):
            ConversationDestination(model: model, id: id)
        case .history:
            MemoryExports(model: model)
        }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title).font(.title3.bold())
            .padding(.top, 12)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .accessibilityAddTraits(.isHeader)
    }

    private func dayTitle(_ date: Date) -> String {
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        if date == Calendar.current.startOfDay(for: Date.distantPast) { return "Earlier" }
        return date.formatted(.dateTime.weekday(.wide).month(.wide).day().year())
    }

    private func rows(for sessions: [MeekerSession], waiting: MemoryWaitingIndex) -> some View {
        ForEach(sessions) { session in
            let dragText = session.memoryTranscript.isEmpty
                ? session.title
                : "\(session.title)\n\n\(session.memoryTranscript)"
            NavigationLink(value: MemoryRoute.conversation(session.id)) {
                ConversationRow(session: session, waiting: waiting.count(for: session), search: search)
            }
            .draggable(dragText) {
                Label(session.title, systemImage: "text.quote")
                    .padding(8)
            }
            .contextMenu {
                if MeekerPlatform.isMac || UIDevice.current.userInterfaceIdiom == .pad {
                    Button {
                        openWindow(id: AppleWindowSceneID.memoryConversation, value: session.id)
                    } label: {
                        Label("Open in New Window", systemImage: "macwindow.badge.plus")
                    }
                }
                if !session.isImportedSource {
                    Button {
                        dialog = model.requestContinuation(session)
                    } label: {
                        Label("Continue in Capture", systemImage: "waveform")
                    }
                }
                if !session.memoryTranscript.isEmpty {
                    Button {
                        editing = session
                    } label: {
                        Label("Edit memory", systemImage: "square.and.pencil")
                    }
                }
                Button {
                    dialog = .rename(session)
                } label: {
                    Label("Rename", systemImage: "pencil")
                }
                Button(role: .destructive) {
                    dialog = model.requestDeletion(session)
                } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
            .accessibilityIdentifier("memory.session")
            .id(session.id)
            .listRowBackground(Color.clear)
        }
    }

    private var searchField: some View {
        HStack {
            HStack(spacing: 12) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                Divider().frame(height: 20)
                TextField("Search conversations", text: $search, prompt: Text("Search conversations").foregroundStyle(.secondary))
                    .focused($focused, equals: .search)
                    .meekerPaste()
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                if !search.isEmpty {
                    Button {
                        MeekerHaptics.lightTap()
                        search = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.secondary)
                            .higTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 14)
            .frame(minHeight: 44)
            .background(MeekerTheme.field, in: Capsule())
            if filtering {
                Button("Cancel") {
                    focused = nil
                    search = ""
                    selectedTopic = nil
                }
            }
        }
        .buttonStyle(.borderless)
    }

    private var topicFilters: some View {
        let topics = model.memoryTopics
        return HStack {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(topics) { topic in
                        let active = selectedTopic?.id == topic.id
                        Button {
                            MeekerHaptics.lightTap()
                            selectedTopic = active ? nil : topic
                        } label: {
                            Text("#\(topic.label)")
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(active ? MeekerTheme.onAccent : Color.primary)
                                .padding(.horizontal, 12).padding(.vertical, 7)
                                .background(active ? MeekerTheme.amber : MeekerTheme.field, in: Capsule())
                                .higTouchTarget()
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
            }
            if selectedTopic != nil {
                Button("Clear filters") { selectedTopic = nil }
                    .font(.footnote)
            }
        }
        .buttonStyle(.borderless)
    }

    private var promptSuggestions: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack {
                ForEach(["What did I promise this week?", "Upcoming deadlines?", "Recent decisions?", "Who should I follow up with?"], id: \.self) { prompt in
                    Button(prompt) {
                        question = prompt
                        ask()
                    }
                    .font(.subheadline)
                    .buttonStyle(.bordered)
                }
            }
        }
    }

    private func ask() {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !model.isSearchingMemory else { return }
        focused = nil
        model.memoryQuery = text
        model.memoryAnswer = nil
        model.memoryMatches = []
        question = ""
        path.append(.answer)
    }
}

private struct ConversationRow: View {
    let session: MeekerSession
    var waiting = 0
    var search = ""
    var source: String?

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: session.memorySource?.icon ?? "bubble.left.and.bubble.right")
                .font(.title2.weight(.light))
                .foregroundStyle(.secondary)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(MathMLRenderer.prettyPlainText(for: session.title))
                    .font(.headline)
                    .foregroundStyle(Color.primary)
                    .lineLimit(2)
                if let draft = session.composerDraft {
                    Text("Draft · \(MathMLRenderer.prettyPlainText(for: draft))").lineLimit(1)
                }
                if let source {
                    if let origin = session.memorySource { Text(origin.name) }
                    Text(MathMLRenderer.prettyPlainText(for: source)).lineLimit(2)
                } else {
                    if waiting > 0 {
                        Text("\(waiting) suggestion\(waiting == 1 ? "" : "s") waiting")
                            .foregroundStyle(MeekerTheme.amber)
                    } else if session.memorySource != nil || !search.isEmpty {
                        Text(originSubtitle)
                    }
                    if !search.isEmpty {
                        Text(snippet).lineLimit(2)
                    } else if waiting == 0 && session.memorySource == nil && session.composerDraft == nil {
                        let previewPrefix = String(session.memoryTranscript.prefix(240))
                        Text(MathMLRenderer.prettyPlainText(for: previewPrefix)).lineLimit(1)
                    }
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .foregroundStyle(.primary)
        .padding(.vertical, 7)
    }

    private var originSubtitle: String {
        var parts = [session.memorySource?.name ?? "Capture"]
        let eqCount = session.mathExpressions?.count ?? 0
        let visCount = session.visuals?.count ?? 0
        if eqCount > 0 {
            parts.append("\(eqCount) equation\(eqCount == 1 ? "" : "s")")
        }
        if visCount > 0 {
            parts.append("\(visCount) visual\(visCount == 1 ? "" : "s")")
        }
        return parts.joined(separator: " · ")
    }

    private var snippet: AttributedString {
        let terms = search.split(whereSeparator: \.isWhitespace).map(String.init)
        for rawText in [session.memoryTranscript, session.ideasSummary, session.shareableSummary, session.title] {
            for term in terms {
                guard let rawHit = rawText.range(of: term, options: ActionSyncMerger.archiveSearchOptions) else { continue }
                let windowStart = rawText.index(rawHit.lowerBound, offsetBy: -80, limitedBy: rawText.startIndex) ?? rawText.startIndex
                let windowEnd = rawText.index(rawHit.upperBound, offsetBy: 200, limitedBy: rawText.endIndex) ?? rawText.endIndex
                let text = MathMLRenderer.prettyPlainText(for: String(rawText[windowStart..<windowEnd]))
                let matchRange = text.range(of: term, options: ActionSyncMerger.archiveSearchOptions)
                let start = matchRange.flatMap { text.index($0.lowerBound, offsetBy: -24, limitedBy: text.startIndex) } ?? text.startIndex
                let hasPrefix = windowStart > rawText.startIndex || start > text.startIndex
                var excerpt = AttributedString((hasPrefix ? "… " : "") + String(text[start...].prefix(125)))
                if let highlight = excerpt.range(of: term, options: ActionSyncMerger.archiveSearchOptions) {
                    excerpt[highlight].backgroundColor = MeekerTheme.amber.opacity(0.24)
                    excerpt[highlight].foregroundColor = .primary
                }
                return excerpt
            }
        }
        let fallbackPrefix = String(session.memoryTranscript.prefix(240))
        return AttributedString(MathMLRenderer.prettyPlainText(for: fallbackPrefix).prefix(125))
    }
}

private struct MemoryComposer: View {
    @Binding var text: String
    let busy: Bool
    var followUp = false
    let isFocused: Bool
    let submit: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            if followUp {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            } else {
                Image("VoiceOrb").resizable().scaledToFit().frame(width: 34, height: 34)
                    .accessibilityHidden(true)
            }
            Divider().frame(height: 24)
            let prompt = followUp ? "Ask a follow-up" : "Ask Memory"
            TextField(prompt, text: $text, prompt: Text(prompt).foregroundStyle(.secondary))
                .submitLabel(.send)
                .onSubmit(submit)
                .meekerPaste()
            let canSubmit = !busy && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            Button(action: submit) {
                Group {
                    if busy {
                        ProgressView().tint(MeekerTheme.onAccent)
                    } else {
                        Image(systemName: "arrow.right").font(.headline)
                    }
                }
                .foregroundStyle((canSubmit || busy) ? MeekerTheme.onAccent : Color.secondary)
                .frame(width: 34, height: 34)
                .background((canSubmit || busy) ? MeekerTheme.amber : Color.primary.opacity(0.12), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Ask Memory")
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .disabled(!canSubmit)
        }
        .padding(.leading, 12).padding(.trailing, 5)
        .padding(.vertical, 6)
        .modifier(ComposerSurface(isFocused: isFocused))
    }
}

private struct MemoryAnswerView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: MeekerAppModel
    @State private var followUp = ""
    @State private var retrying = false
    @FocusState private var focused: Bool

    private func source(for match: MemoryMatch) -> MeekerSession? {
        if let id = match.sessionId {
            return model.sessions.first { $0.id == id }
        }
        // Older servers only returned excerpts. Avoid linking ambiguous matches.
        let text = match.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let direct = model.sessions.filter { $0.updatedAt == match.timestamp && $0.memoryTranscript == match.text }
        if direct.count == 1 { return direct.first }
        let candidates = model.sessions.filter { session in
            [session.memoryTranscript, session.ideasSummary, session.shareableSummary].contains {
                $0 == text || (text.count >= 16 && $0.localizedCaseInsensitiveContains(text))
            }
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    private var event: ActionItem? {
        for match in model.memoryMatches.prefix(3) {
            guard let session = source(for: match) else { continue }
            let events = model.itemsLinked(to: session).filter { $0.kind == .calendarEvent && $0.status == .scheduled }
            if events.count == 1 { return events.first }
        }
        return nil
    }

    var body: some View {
        List {
            Label(model.memoryQuery, systemImage: "magnifyingglass")
                .foregroundStyle(.secondary)
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 46, alignment: .leading)
                .background(MeekerTheme.field, in: Capsule())
                .listRowSeparator(.hidden)
            if model.isSearchingMemory || retrying {
                ProgressView("Searching conversations…").frame(maxWidth: .infinity)
            } else {
                if model.memoryAnswerIsLocal {
                    Label(model.cloudReachable ? "Searched this device only" : "Offline · Searched this device only", systemImage: "icloud.slash")
                        .foregroundStyle(.secondary).font(.subheadline)
                }
                HStack(alignment: .top, spacing: 12) {
                    Image("VoiceOrb").resizable().scaledToFit().frame(width: 36, height: 36)
                        .accessibilityHidden(true)
                    MathAwareText(
                        text: model.memoryAnswer ?? (model.memoryMatches.isEmpty ? "No matching conversations." : "Related conversations"),
                        font: .title3.bold(),
                        fontSizePt: 19
                    )
                }
                .padding(.vertical, 14)
                if model.memoryMatches.contains(where: { $0.sessionId != nil }) {
                    Text("Open a source to review or edit the memory.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .listRowSeparator(.hidden)
                }
                ForEach(model.memoryMatches.indices, id: \.self) { index in
                    let match = model.memoryMatches[index]
                    if let session = source(for: match) {
                        NavigationLink(value: MemoryRoute.conversation(session.id)) {
                            ConversationRow(session: session, source: match.text)
                        }
                        .accessibilityIdentifier("memory.session")
                    } else if let id = match.sessionId {
                        NavigationLink(value: MemoryRoute.conversation(id)) {
                            Label(MathMLRenderer.prettyPlainText(for: match.text), systemImage: "bubble.left.and.bubble.right")
                                .lineLimit(3)
                        }
                        .accessibilityIdentifier("memory.session")
                    } else {
                        MathAwareText(text: match.text, font: .body, fontSizePt: 16)
                    }
                }
                answerActions.listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .navigationTitle("Ask Memory")
        .toolbar(.hidden, for: .tabBar)
        .task {
            // A correction or deletion invalidates the answer while the source is open.
            guard !model.isSearchingMemory, !model.memoryQuery.isEmpty,
                  model.memoryAnswer == nil, model.memoryMatches.isEmpty else { return }
            await model.queryMemory()
        }
        .safeAreaInset(edge: .bottom) {
            MemoryComposer(text: $followUp, busy: model.isSearchingMemory || retrying,
                           followUp: true, isFocused: focused) {
                let text = followUp.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, !model.isSearchingMemory, !retrying else { return }
                focused = false
                followUp = ""
                model.memoryQuery = text
                Task { await model.queryMemory() }
            }
            .focused($focused)
            .padding()
            .background(.background)
        }
    }

    private var answerActions: some View {
        HStack {
            if model.memoryAnswerIsLocal {
                Button {
                    retrying = true
                    Task {
                        await model.checkCloudHealthAndSync()
                        await model.queryMemory()
                        retrying = false
                    }
                } label: {
                    Label("Try online again", systemImage: "icloud")
                }
                .buttonStyle(.borderedProminent)
            } else if let event {
                Button {
                    model.navigateToTodayBucket(for: event)
                } label: {
                    Label("Open event", systemImage: "calendar")
                }
                .buttonStyle(.bordered)
            }
            Spacer()
            Button("Clear", role: .destructive) {
                model.memoryAnswer = nil
                model.memoryMatches = []
                model.memoryQuery = ""
                dismiss()
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 8)
    }
}

// An answer can cite a conversation older than the archive cached on this device.
struct MemoryConversationWindowView: View {
    let model: MeekerAppModel
    let sessionId: String

    var body: some View {
        NavigationStack {
            ConversationDestination(model: model, id: sessionId)
        }
    }
}

private struct ConversationDestination: View {
    let model: MeekerAppModel
    let id: String
    @State private var loadError: String?
    @State private var opened = false

    var body: some View {
        Group {
            if let session = model.sessions.first(where: { $0.id == id }) {
                ConversationDetail(model: model, session: session)
                    .id(session.id)
                    .onAppear { opened = true }
            } else if opened {
                // Don't refetch a source removed while the detail view was open.
                ContentUnavailableView("Conversation unavailable", systemImage: "bubble.left")
            } else if let loadError {
                ContentUnavailableView {
                    Label("Conversation unavailable", systemImage: "bubble.left")
                } description: {
                    Text(loadError)
                } actions: {
                    Button("Try again") { self.loadError = nil }
                }
            } else {
                ProgressView("Opening conversation…")
                    .task(id: id) {
                        do { try await model.loadMemorySource(id: id) }
                        catch is CancellationError where Task.isCancelled { }
                        catch { loadError = error.localizedDescription }
                    }
            }
        }
        .onChange(of: id) { _, _ in
            loadError = nil
            opened = false
        }
    }
}

private struct ConversationDetail: View {
    @Environment(\.dismiss) private var dismiss
    let model: MeekerAppModel
    let session: MeekerSession
    @State private var dialog: ConversationDialog?
    @State private var editing: MeekerSession?
    @State private var previewURL: URL?
    @State private var isExportingPDF = false

    private var items: [ActionItem] { model.itemsLinked(to: session) }

    private var markdown: String {
        MarkdownExporter.formatSession(session, actionItems: items)
    }

    var body: some View {
        List {
            VStack(alignment: .leading, spacing: 6) {
                Text(MathMLRenderer.prettyPlainText(for: session.title))
                    .font(.largeTitle.bold())
                    .accessibilityAddTraits(.isHeader)
                Text("\(session.archiveDate.formatted(.dateTime.weekday(.wide).month().day())) · \(session.memorySource?.name ?? "Capture")")
                    .font(.subheadline).foregroundStyle(.secondary)
                if session.memoryEditedAt != nil {
                    Label(session.pendingMemorySync == true ? "Edited on this device" : "Edited", systemImage: "pencil")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 12)
            .listRowSeparator(.hidden)
            if let draft = session.composerDraft {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Unsent draft").font(.headline)
                    MathAwareText(text: draft, font: .body, fontSizePt: 16)
                }.padding(.vertical, 12)
            }
            if !session.ideasSummary.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Key takeaway").font(.headline)
                    MarkdownOutlineView(markdown: session.ideasSummary)
                }
                .padding(.vertical, 12)
            }
            if let mathList = session.mathExpressions, !mathList.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(mathList.count == 1 ? "Equation" : "Equations").font(.headline)
                    ForEach(mathList) { expr in
                        MathExpressionCardView(expression: expr)
                    }
                }
                .padding(.vertical, 10)
                .listRowSeparator(.hidden)
            }
            if let visuals = session.visuals, !visuals.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    Text(visuals.count == 1 ? "Visual" : "Visuals").font(.headline)
                    ForEach(visuals) { visual in
                        SavedSessionVisualCardView(model: model, sessionId: session.id, visual: visual)
                    }
                }
                .padding(.vertical, 10)
                .listRowSeparator(.hidden)
            }
            if !session.shareableSummary.isEmpty {
                NavigationLink {
                    MemoryNotesContentView(markdown: session.shareableSummary)
                        .background(MeekerTheme.canvas)
                        .navigationTitle("Notes")
                } label: {
                    Label("Notes", systemImage: "doc.plaintext")
                }
            }
            if !session.memoryTranscript.isEmpty {
                NavigationLink {
                    MemoryTranscriptContentView(
                        transcript: session.memoryTranscript,
                        wordCount: MarkdownExporter.wordCount(session.memoryTranscript)
                    )
                    .background(MeekerTheme.canvas)
                    .navigationTitle("Transcript")
                } label: {
                    Label("Transcript", systemImage: "waveform")
                }
            }
            ForEach(items) { item in
                Button {
                    if item.awaitingResponse {
                        dialog = model.requestContinuation(session, item: item)
                    } else {
                        model.navigateToTodayBucket(for: item)
                    }
                } label: {
                    HStack {
                        Label {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.title)
                                if item.awaitingResponse {
                                    Text("Review in Capture").font(.subheadline).foregroundStyle(MeekerTheme.amber)
                                } else if item.status == .completed {
                                    Text("Completed").font(.subheadline).foregroundStyle(.secondary)
                                }
                            }
                        } icon: {
                            Image(systemName: item.kind.iconName)
                        }
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .font(.body.weight(.medium))
        .environment(\.defaultMinListRowHeight, 58)
        .listStyle(.plain)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .tabBar)
        .toolbar {
            if !session.memoryTranscript.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Edit") { editing = session }
                        .accessibilityLabel("Edit memory")
                        .accessibilityIdentifier("memory.edit")
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button {
                        dialog = .rename(session)
                    } label: {
                        Label("Rename", systemImage: "pencil")
                    }
                    ShareLink(item: markdown) {
                        Label("Share Markdown", systemImage: "square.and.arrow.up")
                    }
                    Button(action: exportPDF) {
                        Label("Export PDF", systemImage: "doc")
                    }
                    Button(action: printConversation) {
                        Label("Print…", systemImage: "printer")
                    }
                    .keyboardShortcut("p", modifiers: .command)
                    Button(role: .destructive) {
                        dialog = model.requestDeletion(session)
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                } label: {
                    Label("Conversation options", systemImage: "ellipsis")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            // Keep imported document contents out of the Capture action planner.
            if !session.isImportedSource {
                Button {
                    dialog = model.requestContinuation(session)
                } label: {
                    Text("Continue in Capture").font(.headline).frame(maxWidth: .infinity, minHeight: 34)
                }
                .buttonStyle(.borderedProminent)
                .padding()
                .background(.background)
            }
        }
        .modifier(ConversationAlerts(model: model, dialog: $dialog, onDelete: { dismiss() }))
        .sheet(item: $editing) { MemoryEditor(model: model, session: $0) }
        .quickLookPreview($previewURL)
    }

    private func exportPDF() {
        guard !isExportingPDF else { return }
        isExportingPDF = true
        let title = session.title
        let transcript = session.memoryTranscript
        let liveSummary = session.shareableSummary
        let ideasSummary = session.ideasSummary
        let actionItems = items
        let capturedAt = session.captureDate ?? Date()
        let style = model.preferences.reportStyle
        Task {
            defer { isExportingPDF = false }
            do {
                previewURL = try await ResearchPDFExporter.exportSessionPDF(
                    title: title, transcript: transcript, liveSummary: liveSummary,
                    ideasSummary: ideasSummary, actionItems: actionItems,
                    capturedAt: capturedAt, style: style
                )
                MeekerHaptics.actionApproved()
            } catch is CancellationError {
                return
            } catch {
                model.showToast("Couldn’t create a PDF for this conversation.")
            }
        }
    }

    private func printConversation() {
        guard !isExportingPDF else { return }
        isExportingPDF = true
        let title = session.title
        let transcript = session.memoryTranscript
        let liveSummary = session.shareableSummary
        let ideasSummary = session.ideasSummary
        let actionItems = items
        let capturedAt = session.captureDate ?? Date()
        let style = model.preferences.reportStyle
        Task {
            defer { isExportingPDF = false }
            do {
                let url = try await ResearchPDFExporter.exportSessionPDF(
                    title: title, transcript: transcript, liveSummary: liveSummary,
                    ideasSummary: ideasSummary, actionItems: actionItems,
                    capturedAt: capturedAt, style: style
                )
                if !ResearchPDFExporter.presentNativePrint(pdfURL: url, title: title) {
                    model.showToast("Printing isn’t available for this document.")
                }
            } catch is CancellationError {
                return
            } catch {
                model.showToast("Couldn’t prepare this conversation for printing.")
            }
        }
    }
}

private struct MemoryEditor: View {
    @Environment(\.dismiss) private var dismiss
    let model: MeekerAppModel
    let session: MeekerSession
    private let original: Draft
    @State private var draft: Draft
    @State private var replacing = false
    @State private var find = ""
    @State private var replacement = ""
    @State private var findCache = FindCache()
    @State private var saving = false
    @State private var discard = false
    @State private var saveError: String?

    @MainActor
    private final class FindCache {
        private struct CountKey: Equatable {
            let term: String
            let draft: Draft
        }

        private var compiledTerm: String?
        private var matcher: WholeWordSearchMatcher?
        private var countKey: CountKey?
        private var count: Int = 0

        func resolve(term: String, draft: Draft) -> (matcher: WholeWordSearchMatcher, count: Int)? {
            guard !term.isEmpty else {
                clear()
                return nil
            }
            let activeMatcher: WholeWordSearchMatcher?
            if compiledTerm == term {
                activeMatcher = matcher
            } else {
                activeMatcher = WholeWordSearchMatcher(term: term)
                compiledTerm = term
                matcher = activeMatcher
                countKey = nil
            }
            guard let activeMatcher else { return nil }
            let key = CountKey(term: term, draft: draft)
            if countKey != key {
                count = activeMatcher.matchCount(in: [draft.title, draft.transcript, draft.takeaway, draft.notes])
                countKey = key
            }
            return (activeMatcher, count)
        }

        func clear() {
            compiledTerm = nil
            matcher = nil
            countKey = nil
            count = 0
        }
    }

    // Keep draft messages, linked actions and cached answers out of the editor.
    private struct Draft: Equatable {
        var title: String
        var transcript: String
        var takeaway: String
        var notes: String

        var validationMessage: String? {
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if name.isEmpty { return "Enter a conversation title." }
            if name.utf16.count > 120 { return "Shorten the title to 120 characters." }
            if transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Enter a transcript." }
            if transcript.utf16.count > 120_000 { return "Shorten the transcript to 120,000 characters." }
            if takeaway.utf16.count > 50_000 { return "Shorten the takeaway to 50,000 characters." }
            if notes.utf16.count > 50_000 { return "Shorten the notes to 50,000 characters." }
            return nil
        }
    }

    init(model: MeekerAppModel, session: MeekerSession) {
        self.model = model
        self.session = session
        let value = Draft(title: session.title, transcript: session.memoryTranscript,
                          takeaway: session.ideasSummary, notes: session.shareableSummary)
        original = value
        _draft = State(initialValue: value)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Conversation title", text: $draft.title, axis: .vertical)
                        .font(.headline)
                        .accessibilityIdentifier("memory.title")
                        .meekerPaste()
                    DisclosureGroup(isExpanded: $replacing) {
                        if replacing { replacementFields }
                    } label: {
                        Label("Find and replace", systemImage: "text.magnifyingglass")
                    }
                } footer: {
                    if session.isImportedSource || session.id.hasPrefix("project_") {
                        Text("Changes apply to this memory. The original project and its sources stay unchanged.")
                    } else {
                        Text("Changes apply to this conversation. Drafts and linked actions stay as they are.")
                    }
                }
                Section("Transcript") {
                    TextEditor(text: $draft.transcript)
                        .frame(minHeight: 210)
                        .accessibilityLabel("Transcript")
                        .accessibilityIdentifier("memory.transcript")
                        .meekerPaste()
                }
                Section("Key takeaway") {
                    TextField("Key takeaway", text: $draft.takeaway, axis: .vertical)
                        .lineLimit(2...6)
                        .meekerPaste()
                }
                Section("Notes") {
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .lineLimit(3...8)
                        .meekerPaste()
                }
            }
            .autocorrectionDisabled()
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .background(MeekerTheme.canvas)
            .disabled(saving)
            .safeAreaInset(edge: .bottom) {
                if let message = draft.validationMessage {
                    Text(message).font(.callout).foregroundStyle(.red)
                        .padding().frame(maxWidth: .infinity).background(.bar)
                }
            }
            .navigationTitle("Edit memory")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if draft == original { dismiss() } else { discard = true }
                    }
                    .disabled(saving)
                    .confirmationDialog("Discard your changes?", isPresented: $discard) {
                        Button("Discard changes", role: .destructive) { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView("Saving…")
                    } else {
                        Button("Save") {
                            saving = true
                            Task { await save() }
                        }
                        .disabled(draft == original || draft.validationMessage != nil)
                        .accessibilityIdentifier("memory.save")
                    }
                }
            }
            .interactiveDismissDisabled(saving || draft != original)
            .onChange(of: replacing) { _, isExpanded in
                if !isExpanded { findCache.clear() }
            }
            .onDisappear { findCache.clear() }
            .alert("Couldn’t save memory", isPresented: Binding(
                get: { saveError != nil }, set: { if !$0 { saveError = nil } }
            )) {
                Button("OK") { saveError = nil }
            } message: {
                Text(saveError ?? "")
            }
        }
    }

    @ViewBuilder private var replacementFields: some View {
        let term = find.trimmingCharacters(in: .whitespacesAndNewlines)
        let value = replacement.trimmingCharacters(in: .whitespacesAndNewlines)
        TextField("Find", text: $find)
            .textInputAutocapitalization(.never)
            .accessibilityIdentifier("memory.find")
            .meekerPaste()
        TextField("Replace with", text: $replacement)
            .textInputAutocapitalization(.never)
            .accessibilityIdentifier("memory.replacement")
            .meekerPaste()
        // A name can recur in model-generated notes and in both speakers' turns.
        // Match whole words so fixing “Jo” leaves “Jordan” alone.
        if let resolved = findCache.resolve(term: term, draft: draft) {
            let fields = [\Draft.title, \Draft.transcript, \Draft.takeaway, \Draft.notes]
            if resolved.count == 0 {
                Text("No whole-word matches.").foregroundStyle(.secondary)
            } else {
                Button(resolved.count == 1 ? "Replace 1 match" : "Replace \(resolved.count) matches") {
                    for field in fields {
                        draft[keyPath: field] = resolved.matcher.replacingMatches(
                            in: draft[keyPath: field],
                            with: value
                        )
                    }
                    find = ""
                    replacement = ""
                    findCache.clear()
                    replacing = false
                }
                .disabled(value.isEmpty)
                .accessibilityIdentifier("memory.replace")
            }
        }
        Text("Find whole words in the title, transcript, takeaway and notes, ignoring capitalization.")
            .font(.footnote).foregroundStyle(.secondary)
    }

    private func save() async {
        defer { saving = false }
        do {
            try await model.editMemory(session, title: draft.title, transcript: draft.transcript,
                                       ideasSummary: draft.takeaway, liveSummary: draft.notes)
            dismiss()
        } catch {
            saveError = error.localizedDescription
        }
    }
}

private enum ConversationDialog {
    case rename(MeekerSession)
    case delete(MeekerSession, String)
    case save(MeekerSession, ActionItem?)
    case finishRecording

    var title: String {
        switch self {
        case .rename: "Rename conversation"
        case .delete(let session, _): "Delete \(session.title)?"
        case .save: "Save current draft?"
        case .finishRecording: "Finish your recording first"
        }
    }

    var message: String {
        switch self {
        case .rename: "Choose a title for this conversation."
        case .delete(_, let warning): warning
        case .save(let session, _): "Save your open conversation before switching to \(session.title)?"
        case .finishRecording: "Return to Capture to finish recording or resolve the pending transcription."
        }
    }
}

private extension MeekerAppModel {
    var recordingInProgress: Bool {
        speech.isRecording || isFinalizingRecording || busyTranscribingAudio || pendingRetryAudioURL != nil
    }

    func requestContinuation(_ session: MeekerSession, item: ActionItem? = nil) -> ConversationDialog? {
        if session.id != activeSessionId {
            if recordingInProgress { return .finishRecording }
            if !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                !captureDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return .save(session, item)
            }
        }
        continueFromMemory(session, item: item)
        return nil
    }

    func continueFromMemory(_ session: MeekerSession, item: ActionItem?) {
        if let item {
            reviewInCapture(item)
        } else if session.id == activeSessionId {
            selectedTab = .capture
        } else {
            loadSessionIntoCapture(session)
        }
    }

    func requestDeletion(_ session: MeekerSession) -> ConversationDialog {
        if session.id == activeSessionId && recordingInProgress { return .finishRecording }
        let affected = itemsLinked(to: session).filter { $0.status != .completed }
        var warning = ["This removes the conversation from Memory and cloud sync."]
        if session.id == activeSessionId { warning.append("This is your open conversation in Capture.") }
        if !affected.isEmpty {
            warning.append("\(affected.count) unfinished item\(affected.count == 1 ? "" : "s") will also be removed.")
            for item in affected {
                let synced = item.appleEventId?.isEmpty == false
                let name = synced ? (item.kind == .calendarEvent ? "Apple Calendar" : "Apple Reminders") : item.kind.displayName
                warning.append("• \(name) · \(item.title)")
            }
        }
        warning.append("Completed items stay.")
        return .delete(session, warning.joined(separator: "\n"))
    }
}

private struct ConversationAlerts: ViewModifier {
    let model: MeekerAppModel
    @Binding var dialog: ConversationDialog?
    var onDelete: () -> Void = {}
    @State private var newTitle = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: dialog?.renameID) { _, _ in
                if case .rename(let session) = dialog { newTitle = session.title }
            }
            .alert(dialog?.title ?? "", isPresented: Binding(
                get: { dialog != nil }, set: { if !$0 { dialog = nil } }
            ), presenting: dialog) { prompt in
                switch prompt {
                case .rename(let session):
                    TextField("Conversation title", text: $newTitle)
                    Button("Save") { model.renameSession(session, to: newTitle) }
                        .disabled(newTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                case .delete(let session, _):
                    Button("Delete", role: .destructive) {
                        model.deleteSession(session)
                        onDelete()
                    }
                case .save(let session, let item):
                    Button("Save & continue") {
                        model.continueFromMemory(session, item: item)
                    }
                case .finishRecording:
                    Button("Return to Capture") { model.selectedTab = .capture }
                }
                Button("Cancel", role: .cancel) {}
            } message: { prompt in
                Text(prompt.message)
            }
    }
}

private extension ConversationDialog {
    var renameID: String? {
        if case .rename(let session) = self { return session.id }
        return nil
    }
}

@MainActor
private func weeklyDigest(_ model: MeekerAppModel) async -> URL? {
    let sessions = model.sessions
    let actionItems = model.actionItems
    let style = model.preferences.reportStyle
    do {
        let url = try await ResearchPDFExporter.exportWeeklyDigestPDF(
            sessions: sessions, actionItems: actionItems, style: style
        )
        MeekerHaptics.actionApproved()
        return url
    } catch is CancellationError {
        return nil
    } catch {
        MeekerHaptics.warning()
        model.showToast("Couldn’t create a weekly digest.")
        return nil
    }
}

private struct ArchiveTransfer: Transferable {
    let snapshot: ArchiveMarkdownExport

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: { (value: Self) in value.snapshot.markdown() })
    }
}

private struct MemoryExports: View {
    let model: MeekerAppModel
    @State private var previewURL: URL?
    @State private var isExportingDigest = false

    var body: some View {
        let stats = model.effectiveMemoryStats
        let actionCount = model.actionItems.filter { $0.status != .dismissed }.count
        let cadence = MemoryTopicExtractor.sevenDayCadence(from: model.sessions)
        let maxDayCount = cadence.map(\.count).max() ?? 0
        List {
            HStack(alignment: .bottom, spacing: 8) {
                ForEach(cadence) { day in
                    let barHeight = CGFloat(CadenceBarMetrics.barHeight(
                        count: day.count,
                        maxCount: maxDayCount,
                        minHeight: 6,
                        maxHeight: 40
                    ))
                    VStack(spacing: 6) {
                        Text(day.count > 0 ? day.count.formatted() : " ")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                            .foregroundStyle(day.count > 0 ? MeekerTheme.amber : .clear)
                        ZStack(alignment: .bottom) {
                            Color.clear.frame(height: 40)
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(day.count == 0 ? AnyShapeStyle(Color(.systemGray5)) : AnyShapeStyle(MeekerTheme.amber.gradient))
                                .frame(width: 14, height: barHeight)
                        }
                        Text(day.shortLabel)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(day.shortLabel), \(day.count) conversation\(day.count == 1 ? "" : "s")")
                }
            }
            .padding(.vertical, 14)
            .listRowSeparator(.hidden)
            ViewThatFits(in: .horizontal) {
                HStack { counts(actionCount) }
                VStack(alignment: .leading, spacing: 10) { counts(actionCount) }
            }
            .font(.subheadline.weight(.semibold))
            .padding(.vertical, 12)
            Text("Export").font(.title2.bold()).padding(.top, 14).listRowSeparator(.hidden)
            Button {
                guard !isExportingDigest else { return }
                isExportingDigest = true
                Task {
                    defer { isExportingDigest = false }
                    previewURL = await weeklyDigest(model)
                }
            } label: {
                Label("Weekly digest · PDF", systemImage: "doc")
            }
            .disabled(isExportingDigest)
            ShareLink(
                item: ArchiveTransfer(snapshot: ArchiveMarkdownExport(sessions: model.sessions, actionItems: model.actionItems)),
                preview: SharePreview("All conversations · Markdown")
            ) {
                Label("All conversations · Markdown", systemImage: "chevron.left.forwardslash.chevron.right")
            }
            .disabled(model.sessions.isEmpty)
            DisclosureGroup("Archive details") {
                LabeledContent("Conversations") {
                    Text(stats.sessionCount.formatted()).monospacedDigit()
                }
                LabeledContent("Words") {
                    Text(stats.totalWords.formatted()).monospacedDigit()
                }
                LabeledContent("Average compression") {
                    Text("\(Int(stats.avgCompactionPercent.rounded()))%").monospacedDigit()
                }
                LabeledContent("Estimated tokens saved") {
                    Text(stats.savedTokensEstimate.formatted()).monospacedDigit()
                }
                LabeledContent("Memory bank", value: stats.memoryBankConfigured ? "Configured" : "Local")
            }
        }
        .environment(\.defaultMinListRowHeight, 56)
        .listStyle(.plain)
        .navigationTitle("History & exports")
        .quickLookPreview($previewURL)
    }

    @ViewBuilder private func counts(_ actionCount: Int) -> some View {
        Label("\(model.sessions.count) conversation\(model.sessions.count == 1 ? "" : "s")", systemImage: "bubble.left.and.bubble.right")
        Spacer()
        Label("\(actionCount) action\(actionCount == 1 ? "" : "s")", systemImage: "checklist")
    }
}
