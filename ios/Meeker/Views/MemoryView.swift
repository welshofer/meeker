import MeekerCore
import QuickLook
import SwiftUI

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
}

private struct MemorySource: Identifiable {
    let id: String
}

struct MemoryView: View {
    @Bindable var model: MeekerAppModel
    @State private var selectedSession: MemorySource?
    @State private var editingMemory: MeekerSession?
    @State private var submittedQuestion: String?
    @State private var renamingSession: MeekerSession?
    @State private var renameDraft: String = ""
    @State private var sessionSearch: String = ""
    @State private var selectedTopic: MemoryTopic?
    @State private var weeklyDigestPDFURL: URL?

    private let starterPrompts = [
        "What did I promise this week?",
        "Upcoming deadlines?",
        "Recent decisions?",
        "People I need to follow up with?",
    ]

    private var topTopics: [MemoryTopic] {
        MemoryTopicExtractor.extractTopTopics(from: model.sessions, limit: 8)
    }

    private var cadencePoints: [DailyCadencePoint] {
        MemoryTopicExtractor.sevenDayCadence(from: model.sessions)
    }

    private var filteredSessions: [MeekerSession] {
        let byTopic: [MeekerSession]
        if let topic = selectedTopic {
            byTopic = ActionSyncMerger.filterSessions(model.sessions, query: topic.id)
        } else {
            byTopic = model.sessions
        }
        return ActionSyncMerger.filterSessions(byTopic, query: sessionSearch)
    }

    private var fullArchiveMarkdown: String {
        MemoryTopicExtractor.formatFullArchiveMarkdown(
            sessions: model.sessions,
            actionItems: model.actionItems
        )
    }

    var body: some View {
        NavigationStack {
            DuoSplitContainer(primaryRatio: 0.42, minSplitWidth: 640) {
                // Left Pane — Second Brain Console
                ScrollView {
                    VStack(spacing: 16) {
                        GuestSyncBanner(model: model, compactContext: "past conversations and Second Brain memory")
                        memoryEfficiencyCard
                        memoryQueryCard
                        if let answer = model.memoryAnswer {
                            memoryAnswerCard(answer: answer)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 16)
                    .padding(.trailing, 8)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
            } secondary: {
                // Right Pane — Past Captures Archive
                ScrollView {
                    sessionsHistorySection
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.leading, 8)
                        .padding(.trailing, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 32)
                }
            } compact: {
                ScrollView {
                    VStack(spacing: 18) {
                        GuestSyncBanner(model: model, compactContext: "past conversations and Second Brain memory")
                        memoryEfficiencyCard
                        memoryQueryCard
                        if let answer = model.memoryAnswer {
                            memoryAnswerCard(answer: answer)
                        }
                        sessionsHistorySection
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle("Memory")
            .searchable(text: $sessionSearch, prompt: "Filter past captures")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button {
                            if let url = try? ResearchPDFExporter.exportWeeklyDigestPDF(
                                sessions: model.sessions,
                                actionItems: model.actionItems,
                                style: model.preferences.reportStyle
                            ) {
                                MeekerHaptics.actionApproved()
                                weeklyDigestPDFURL = url
                            } else {
                                MeekerHaptics.warning()
                                model.showToast("Could not generate Weekly Digest PDF.")
                            }
                        } label: {
                            Label("Weekly Digest (PDF)", systemImage: "doc.richtext")
                        }

                        if !model.sessions.isEmpty {
                            ShareLink(item: fullArchiveMarkdown) {
                                Label("Full Archive (Markdown)", systemImage: "doc.text")
                            }
                        }
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                            .labelStyle(.titleAndIcon)
                            .font(.subheadline.weight(.semibold))
                    }
                    .accessibilityLabel("Export Memory archive or weekly digest")
                }
            }
            .quickLookPreview($weeklyDigestPDFURL)
            .refreshable {
                await model.checkCloudHealthAndSync()
            }
            .sheet(item: $selectedSession, onDismiss: refreshAnswer) { source in
                ConversationDestination(model: model, id: source.id)
            }
            .sheet(item: $editingMemory, onDismiss: refreshAnswer) { session in
                MemoryEditor(model: model, session: session)
            }
            .alert(
                "Rename Session",
                isPresented: Binding(
                    get: { renamingSession != nil },
                    set: { if !$0 { renamingSession = nil } }
                )
            ) {
                TextField("Session title", text: $renameDraft)
                Button("Save") {
                    if let target = renamingSession {
                        model.renameSession(target, to: renameDraft)
                    }
                    renamingSession = nil
                }
                Button("Cancel", role: .cancel) {
                    renamingSession = nil
                }
            } message: {
                Text("Give this archived capture a memorable title.")
            }
        }
    }

    private var memoryEfficiencyCard: some View {
        let stats = model.effectiveMemoryStats
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("Second Brain Archive", systemImage: "cpu.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.warmGold)
                Spacer()
                PillBadge(
                    stats.memoryBankConfigured ? "Vertex Bank Active" : "Local Archive",
                    systemImage: stats.memoryBankConfigured ? "cloud.fill" : "internaldrive",
                    color: stats.memoryBankConfigured ? MeekerTheme.sage : .white.opacity(0.8)
                )
            }

            HStack(spacing: 12) {
                statTile(value: "\(stats.sessionCount)", label: "Sessions")
                statTile(value: "\(stats.totalWords)", label: "Words")
                statTile(value: stats.avgCompactionPercent > 0 ? "-\(Int(stats.avgCompactionPercent))%" : "0%", label: "Compacted")
                statTile(value: "\(stats.savedTokensEstimate)", label: "Saved Tok")
            }

            cadenceStrip
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.heroGradient, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    private var cadenceStrip: some View {
        let points = cadencePoints
        let peak = max(1, points.map(\.count).max() ?? 1)
        return VStack(alignment: .leading, spacing: 6) {
            Text("7-DAY CAPTURE CADENCE")
                .font(.system(size: 9, weight: .bold))
                .tracking(1.0)
                .foregroundStyle(.white.opacity(0.68))

            HStack(alignment: .bottom, spacing: 8) {
                ForEach(points) { pt in
                    VStack(spacing: 4) {
                        Capsule()
                            .fill(pt.count > 0 ? MeekerTheme.warmGold : .white.opacity(0.18))
                            .frame(height: max(5, CGFloat(pt.count) / CGFloat(peak) * 26))
                        Text(pt.shortLabel)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.white.opacity(0.72))
                    }
                    .frame(maxWidth: .infinity)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(pt.shortLabel): \(pt.count) capture\(pt.count == 1 ? "" : "s")")
                }
            }
            .frame(height: 44, alignment: .bottom)
        }
        .padding(.top, 4)
    }

    private func statTile(value: String, label: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(value)
                .font(.headline.monospacedDigit().weight(.bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.76))
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func ask() {
        submittedQuestion = model.memoryQuery
        Task { await model.queryMemory() }
    }

    private func refreshAnswer() {
        // An edit invalidates the old answer. Never submit an unfinished question.
        guard let submittedQuestion, submittedQuestion == model.memoryQuery,
              model.memoryAnswer == nil, model.memoryMatches.isEmpty, !model.isSearchingMemory else { return }
        ask()
    }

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
            [session.memoryTranscript, session.ideasSummary, session.liveSummary].contains {
                $0 == text || (text.count >= 16 && $0.localizedCaseInsensitiveContains(text))
            }
        }
        return candidates.count == 1 ? candidates.first : nil
    }

    private var memoryQueryCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Ask Vertex AI Memory Bank", systemImage: "brain.head.profile")
                .font(.caption.weight(.semibold))
                .foregroundStyle(MeekerTheme.amber)

            HStack(spacing: 8) {
                TextField("What did I decide about...", text: $model.memoryQuery)
                    .textFieldStyle(.plain)
                    .padding(10)
                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .submitLabel(.search)
                    .onSubmit {
                        ask()
                    }

                Button {
                    ask()
                } label: {
                    if model.isSearchingMemory {
                        ProgressView()
                            .tint(.white)
                            .frame(width: 40, height: 40)
                            .background(MeekerTheme.amber, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(MeekerTheme.amber, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    }
                }
                .buttonStyle(.plain)
                .disabled(model.memoryQuery.trimmingCharacters(in: .whitespaces).isEmpty || model.isSearchingMemory)
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(starterPrompts, id: \.self) { prompt in
                        Button {
                            model.memoryQuery = prompt
                            ask()
                        } label: {
                            Text(prompt)
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(MeekerTheme.amber.opacity(0.12), in: Capsule())
                                .foregroundStyle(MeekerTheme.amber)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Text("Ask about past captures, conversations and imported sources.")
                .font(.caption2)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func memoryAnswerCard(answer: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Memory Answer", systemImage: "sparkles")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.sage)
                Spacer()
                Button("Clear") {
                    submittedQuestion = nil
                    model.memoryAnswer = nil
                    model.memoryMatches = []
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            }

            Text(answer)
                .font(.subheadline)
                .foregroundStyle(.primary)

            if !model.memoryMatches.isEmpty {
                Divider()
                ForEach(model.memoryMatches) { match in
                    if let id = match.sessionId ?? source(for: match)?.id {
                        Button {
                            selectedSession = MemorySource(id: id)
                        } label: {
                            HStack {
                                memoryExcerpt(match)
                                Spacer()
                                Label("Review", systemImage: "chevron.right")
                                    .labelStyle(.iconOnly)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(MeekerTheme.amber)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens this memory for review and editing.")
                        .accessibilityIdentifier("memory.session")
                    } else {
                        memoryExcerpt(match)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func memoryExcerpt(_ match: MemoryMatch) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(match.text)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
            Text("\(match.author) · \(String(match.timestamp.prefix(16)))")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
    }

    private var sessionsHistorySection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Past Captures")
                    .font(.subheadline.weight(.semibold))
                Spacer()
                Text("\(filteredSessions.count) session\(filteredSessions.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if !topTopics.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        if selectedTopic != nil {
                            Button {
                                MeekerHaptics.lightTap()
                                selectedTopic = nil
                            } label: {
                                Label("All", systemImage: "xmark.circle.fill")
                                    .font(.caption2.weight(.semibold))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(Color.secondary.opacity(0.16), in: Capsule())
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                        ForEach(topTopics) { topic in
                            let active = selectedTopic?.id == topic.id
                            Button {
                                MeekerHaptics.lightTap()
                                selectedTopic = active ? nil : topic
                            } label: {
                                HStack(spacing: 4) {
                                    Text("#\(topic.label)")
                                    Text("\(topic.sessionCount)")
                                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                                        .opacity(0.75)
                                }
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(active ? MeekerTheme.cobalt : MeekerTheme.cobalt.opacity(0.12), in: Capsule())
                                .foregroundStyle(active ? .white : MeekerTheme.cobalt)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            if filteredSessions.isEmpty {
                ContentUnavailableView(
                    sessionSearch.isEmpty ? "No captures yet" : "No matching sessions",
                    systemImage: sessionSearch.isEmpty ? "waveform.and.magnifyingglass" : "magnifyingglass",
                    description: Text(sessionSearch.isEmpty ? "Your spoken notes and structured summaries will automatically archive here." : "Try a different keyword to search past captures.")
                )
                .frame(maxWidth: .infinity)
            } else {
                ForEach(filteredSessions) { session in
                    let linkedCount = model.itemsLinked(to: session).count
                    Button {
                        selectedSession = MemorySource(id: session.id)
                    } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(session.title)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer()
                                if let source = session.memorySource {
                                    PillBadge(source.name, systemImage: source.icon, color: MeekerTheme.cobalt)
                                } else if let ratio = session.compactionRatio, ratio > 0 {
                                    PillBadge("-\(Int(ratio))%", color: MeekerTheme.cobalt)
                                }
                            }
                            Text(session.memoryTranscript)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            HStack {
                                Text("\(session.wordCount) words")
                                Text("·")
                                Text("\(max(linkedCount, session.actionItemIds.count)) actions")
                                Spacer()
                                Text(String(session.updatedAt.prefix(10)))
                            }
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                        }
                        .padding(14)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("memory.session")
                    .contextMenu {
                        Button {
                            editingMemory = session
                        } label: {
                            Label("Edit memory", systemImage: "square.and.pencil")
                        }
                        if !session.isImportedSource {
                            Button {
                                model.loadSessionIntoCapture(session)
                            } label: {
                                Label("Continue in Capture", systemImage: "mic.fill")
                            }
                        }
                        Button {
                            renameDraft = session.title
                            renamingSession = session
                        } label: {
                            Label("Rename Session", systemImage: "pencil")
                        }
                        Button(role: .destructive) {
                            model.deleteSession(session)
                        } label: {
                            Label("Delete Session", systemImage: "trash")
                        }
                    }
                }
            }
        }
    }
}

private struct SessionDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable var model: MeekerAppModel
    let session: MeekerSession
    @State private var editingMemory: MeekerSession?
    @State private var editingItem: ActionItem?
    @State private var previewPDFURL: URL?
    @State private var showingRenameAlert = false
    @State private var renameDraft = ""
    @State private var confirmDelete = false

    private var currentSession: MeekerSession {
        model.sessions.first(where: { $0.id == session.id }) ?? session
    }

    private var linkedItems: [ActionItem] {
        model.itemsLinked(to: currentSession)
    }

    private var exportMarkdown: String {
        MarkdownExporter.formatSession(
            title: currentSession.title,
            transcript: currentSession.memoryTranscript,
            liveSummary: currentSession.liveSummary,
            ideasSummary: currentSession.ideasSummary,
            actionItems: linkedItems
        )
    }

    var body: some View {
        NavigationStack {
            DuoSplitContainer(primaryRatio: 0.42, minSplitWidth: 640) {
                // Left Pane — Actions, Takeaways, Notes & Linked Actions
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        actionExportBar

                        if !currentSession.ideasSummary.isEmpty {
                            takeawaysCard
                        }

                        if !currentSession.liveSummary.isEmpty {
                            structuredNotesCard
                        }

                        if !linkedItems.isEmpty {
                            linkedActionsSection
                        }

                        if currentSession.ideasSummary.isEmpty && currentSession.liveSummary.isEmpty && linkedItems.isEmpty {
                            sessionOverviewFallbackCard
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 16)
                    .padding(.trailing, 8)
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                }
            } secondary: {
                // Right Pane — Full Transcript Reader
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        transcriptCard(editorial: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 8)
                    .padding(.trailing, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 32)
                }
            } compact: {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        actionExportBar

                        if !currentSession.ideasSummary.isEmpty {
                            takeawaysCard
                        }

                        if !linkedItems.isEmpty {
                            linkedActionsSection
                        }

                        if !currentSession.liveSummary.isEmpty {
                            structuredNotesCard
                        }

                        transcriptCard(editorial: false)
                    }
                    .padding(16)
                }
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle(currentSession.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .topBarLeading) {
                    Button {
                        renameDraft = currentSession.title
                        showingRenameAlert = true
                    } label: {
                        Image(systemName: "pencil")
                    }
                    .accessibilityLabel("Rename session")

                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .accessibilityLabel("Delete session")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .confirmationDialog(
                "Delete \"\(currentSession.title)\"?",
                isPresented: $confirmDelete,
                titleVisibility: .visible
            ) {
                Button("Delete Session", role: .destructive) {
                    model.deleteSession(currentSession)
                    dismiss()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This removes the archived capture from Memory, Cloud sync, and any open uncompleted tasks or events extracted from it.")
            }
            .alert("Rename Session", isPresented: $showingRenameAlert) {
                TextField("Session title", text: $renameDraft)
                Button("Save") {
                    model.renameSession(currentSession, to: renameDraft)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Update the title shown in Memory and synced to Cloud Run.")
            }
            .sheet(item: $editingMemory) { session in
                MemoryEditor(model: model, session: session)
            }
            .sheet(item: $editingItem) { item in
                EditActionSheet(item: item, onSave: { edited in
                    model.saveEditedAction(edited)
                }, onDelete: {
                    model.dismissAction(item)
                })
            }
            .quickLookPreview($previewPDFURL)
        }
    }

    private var actionExportBar: some View {
        VStack(spacing: 10) {
            Button {
                editingMemory = currentSession
            } label: {
                HStack {
                    Label("Edit memory", systemImage: "square.and.pencil")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MeekerTheme.amber)
                    Spacer()
                    if currentSession.memoryEditedAt != nil {
                        Text(currentSession.pendingMemorySync == true ? "Edited on this device" : "Edited")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 44)
                .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("memory.edit")

            HStack(spacing: 10) {
                if !currentSession.isImportedSource {
                    Button {
                        model.loadSessionIntoCapture(currentSession)
                        dismiss()
                    } label: {
                        Label("Continue in Capture", systemImage: "mic.fill")
                            .font(.caption.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(MeekerTheme.amber, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }

                ShareLink(item: exportMarkdown) {
                    Label("MD", systemImage: "square.and.arrow.up")
                        .font(.caption.weight(.bold))
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(.primary)
                }

                Button {
                    if let url = try? ResearchPDFExporter.exportSessionPDF(
                        title: currentSession.title,
                        transcript: currentSession.memoryTranscript,
                        liveSummary: currentSession.liveSummary,
                        ideasSummary: currentSession.ideasSummary,
                        actionItems: linkedItems,
                        style: model.preferences.reportStyle
                    ) {
                        MeekerHaptics.actionApproved()
                        previewPDFURL = url
                    }
                } label: {
                    Label("PDF", systemImage: "arrow.down.doc.fill")
                        .font(.caption.weight(.bold))
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .foregroundStyle(MeekerTheme.amber)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Export session as PDF")
            }
        }
    }

    private var takeawaysCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Main Takeaways").font(.caption.weight(.bold)).foregroundStyle(MeekerTheme.amber)
            MarkdownOutlineView(markdown: currentSession.ideasSummary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var structuredNotesCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Structured Notes").font(.caption.weight(.bold)).foregroundStyle(.secondary)
            MarkdownOutlineView(markdown: currentSession.liveSummary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var linkedActionsSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Linked Actions (\(linkedItems.count))")
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
            ForEach(linkedItems) { item in
                ActionItemCard(
                    item: item,
                    onApprove: { Task { await model.approveAction(item) } },
                    onToggleComplete: { Task { await model.toggleTaskCompleted(item) } },
                    onUndo: { Task { await model.undoAction(item) } },
                    onEdit: { editingItem = item },
                    onPin: { model.togglePinAction(item) },
                    onDismiss: { model.dismissAction(item) },
                    onResolveConflict: { model.moveEventToNextFreeSlot(item) },
                    onRerunResearch: { depth in await model.rerunResearch(item, depth: depth) }
                )
            }
        }
    }

    private var sessionOverviewFallbackCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Session Details", systemImage: "waveform")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.amber)
                Spacer()
                if let ratio = currentSession.compactionRatio, ratio > 0 {
                    PillBadge("-\(Int(ratio))%", color: MeekerTheme.cobalt)
                }
            }
            Text("\(currentSession.wordCount) words · Archived \(String(currentSession.updatedAt.prefix(10)))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func transcriptCard(editorial: Bool) -> some View {
        VStack(alignment: .leading, spacing: editorial ? 12 : 8) {
            HStack {
                Text("Transcript")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                if editorial {
                    Spacer()
                    Text("\(currentSession.wordCount) words · \(String(currentSession.updatedAt.prefix(10)))")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
            if editorial {
                Divider()
            }
            Text(currentSession.memoryTranscript)
                .font(.body)
                .lineSpacing(editorial ? 4 : 0)
                .textSelection(.enabled)
        }
        .padding(editorial ? 18 : 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: editorial ? 18 : 16, style: .continuous))
    }
}

// An answer can cite a conversation older than the archive cached on this device.
private struct ConversationDestination: View {
    let model: MeekerAppModel
    let id: String
    @State private var loadError: String?
    @State private var opened = false

    var body: some View {
        if let session = model.sessions.first(where: { $0.id == id }) {
            SessionDetailSheet(model: model, session: session)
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
                .task {
                    do { try await model.loadMemorySource(id: id) }
                    catch { loadError = error.localizedDescription }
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
    @State private var saving = false
    @State private var discard = false
    @State private var saveError: String?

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
                          takeaway: session.ideasSummary, notes: session.liveSummary)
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
                    DisclosureGroup(isExpanded: $replacing) {
                        if replacing { replacementFields }
                    } label: {
                        Label("Find and replace", systemImage: "text.magnifyingglass")
                    }
                } footer: {
                    if session.isImportedSource || session.id.hasPrefix("project_") {
                        Text("Changes apply to this memory. The original project and its sources stay unchanged.")
                    } else {
                        Text("Changes apply to this conversation. Linked actions stay as they are.")
                    }
                }
                Section("Transcript") {
                    TextEditor(text: $draft.transcript)
                        .frame(minHeight: 210)
                        .accessibilityLabel("Transcript")
                        .accessibilityIdentifier("memory.transcript")
                }
                Section("Key takeaway") {
                    TextField("Key takeaway", text: $draft.takeaway, axis: .vertical)
                        .lineLimit(2...6)
                }
                Section("Notes") {
                    TextField("Notes", text: $draft.notes, axis: .vertical)
                        .lineLimit(3...8)
                }
            }
            .autocorrectionDisabled()
            .scrollDismissesKeyboard(.interactively)
            .scrollContentBackground(.hidden)
            .background(MeekerTheme.groupedBackground)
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
        TextField("Replace with", text: $replacement)
            .textInputAutocapitalization(.never)
            .accessibilityIdentifier("memory.replacement")
        // A name can recur in model-generated notes and in both speakers' turns.
        // Match whole words so fixing “Jo” leaves “Jordan” alone.
        if !term.isEmpty, let pattern = try? NSRegularExpression(
            pattern: #"(?<![\p{L}\p{M}\p{N}_])\#(NSRegularExpression.escapedPattern(for: term))(?![\p{L}\p{M}\p{N}_])"#,
            options: [.caseInsensitive]
        ) {
            let fields = [\Draft.title, \Draft.transcript, \Draft.takeaway, \Draft.notes]
            let count = fields.reduce(0) { sum, field in
                let text = draft[keyPath: field]
                return sum + pattern.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))
            }
            if count == 0 {
                Text("No whole-word matches.").foregroundStyle(.secondary)
            } else {
                Button(count == 1 ? "Replace 1 match" : "Replace \(count) matches") {
                    for field in fields {
                        let text = draft[keyPath: field]
                        draft[keyPath: field] = pattern.stringByReplacingMatches(
                            in: text, range: NSRange(text.startIndex..., in: text),
                            withTemplate: NSRegularExpression.escapedTemplate(for: value)
                        )
                    }
                    find = ""
                    replacement = ""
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
