import AVFoundation
import MeekerCore
import QuickLook
import SwiftUI

struct MeetingModeSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Bindable var model: MeekerAppModel
    @State private var engine = MeetingCaptureEngine()
    @State private var meetingTitle = ""
    @State private var renamingSpeakerId: String?
    @State private var renameDraft = ""
    @State private var isExportingDoc = false
    @State private var exportedDocURL: URL?
    @State private var isStartingSlides = false
    @State private var slidesStarted = false
    @State private var exportError: String?
    @State private var showDiscardConfirmation = false
    @State private var hasStarted = false
    @State private var showSummary = false
    @State private var pdfURL: URL?
    @State private var isExportingPDF = false
    @State private var startTask: Task<Void, Never>?
    @State private var finalizeTask: Task<Void, Never>?
    @FocusState private var editingTitle: Bool

    private var completed: Bool { engine.finalizedReport != nil }
    private var locked: Bool { engine.isStarting || engine.isFinalizing || engine.isRetryingFailedChunks || finalizeTask != nil }
    private var needsDecision: Bool { hasStarted && !completed }
    private var title: String { engine.meeting?.title ?? meetingTitle }
    private var speakerLimit: Int { max(2, min(6, model.preferences.maxSpeakers)) }

    var body: some View {
        NavigationStack {
            Group {
                if hasStarted, let meeting = engine.meeting {
                    meetingWorkspace(meeting)
                } else {
                    setup
                }
            }
            .background(MeekerTheme.canvas.ignoresSafeArea())
            .navigationTitle(!hasStarted ? "New meeting" : (completed ? title : "Meeker"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        if needsDecision { showDiscardConfirmation = true } else { dismiss() }
                    } label: {
                        if !hasStarted {
                            Text("Cancel")
                        } else if completed {
                            Text("Done")
                        } else {
                            Image(systemName: "chevron.left")
                        }
                    }
                    .accessibilityLabel(needsDecision ? "End meeting" : (completed ? "Done" : "Cancel"))
                    .disabled(locked)
                }
            }
            .confirmationDialog("End meeting?", isPresented: $showDiscardConfirmation, titleVisibility: .visible) {
                Button("End & save minutes", action: finishMeeting)
                Button("Discard recording", role: .destructive) {
                    startTask?.cancel()
                    startTask = nil
                    finalizeTask?.cancel()
                    finalizeTask = nil
                    engine.cancelAndCleanup()
                    dismiss()
                }
                Button(engine.isRecording ? "Keep recording" : "Cancel", role: .cancel) {}
            } message: {
                if engine.failedChunksCount > 0 {
                    Text("Some audio is waiting to upload. Meeker will retry before saving. Any unsent segments may be missing from the minutes.")
                }
            }
            .alert("Rename speaker", isPresented: Binding(
                get: { renamingSpeakerId != nil }, set: { if !$0 { renamingSpeakerId = nil } }
            ), presenting: renamingSpeakerId) { speakerID in
                TextField("Participant name", text: $renameDraft)
                Button("Save") {
                    let name = renameDraft
                    Task { await engine.renameSpeaker(speakerId: speakerID, newName: name, model: model) }
                }
                .disabled(renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel", role: .cancel) {}
            } message: { _ in
                Text("Updates names in the transcript and on assigned actions.")
            }
            .quickLookPreview($pdfURL)
        }
        .tint(MeekerTheme.amber)
        .presentationDetents(hasStarted ? [.large] : [.height(402), .large])
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(locked || needsDecision)
        .onDisappear {
            let hadFinalizeTask = finalizeTask != nil
            startTask?.cancel()
            startTask = nil
            finalizeTask?.cancel()
            finalizeTask = nil
            if engine.isRecording || engine.isStarting || engine.isFinalizing || hadFinalizeTask {
                engine.cancelAndCleanup()
            }
        }
        .onChange(of: model.accountBoundaryToken) { _, _ in
            startTask?.cancel()
            startTask = nil
            finalizeTask?.cancel()
            finalizeTask = nil
            engine.cancelAndCleanup()
            dismiss()
        }
    }

    private var setup: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TextField("Meeting title", text: $meetingTitle)
                    .font(.title2.bold())
                    .focused($editingTitle)
                    .submitLabel(.done)
                    .accessibilityLabel("Meeting title")
                    .meekerPaste()
                    .padding(.vertical, 8)
                Divider()
                HStack {
                    Text("Identify speakers").font(.headline)
                    Spacer()
                    Label("On", systemImage: "checkmark.circle.fill").foregroundStyle(MeekerTheme.sage)
                }
                Stepper(value: Binding(
                    get: { speakerLimit },
                    set: { count in model.updatePreferences { $0.maxSpeakers = count } }
                ), in: 2...6) {
                    Label("Up to \(speakerLimit) speakers", systemImage: "person.2")
                }
                .accessibilityLabel("Maximum speakers")
                .accessibilityValue("\(speakerLimit)")
                Divider()
                Text("Audio is sent to Meeker in 25-second segments. Tap a speaker’s name to rename them as you go.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                errorStatus
            }
            .padding(20)
            .disabled(engine.isStarting)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            Button {
                guard !engine.isStarting, startTask == nil else { return }
                editingTitle = false
                let titleSnapshot = meetingTitle
                let expectedBoundaryToken = model.accountBoundaryToken
                startTask = Task {
                    await engine.startMeeting(title: titleSnapshot, model: model)
                    guard !Task.isCancelled, model.accountBoundaryToken == expectedBoundaryToken else { return }
                    startTask = nil
                    hasStarted = engine.isRecording
                }
            } label: {
                HStack {
                    if engine.isStarting { ProgressView().tint(.white) }
                    Text(engine.isStarting ? "Starting…" : "Start recording")
                }
                .font(.headline)
                .frame(maxWidth: .infinity, minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
            .disabled(engine.isStarting || startTask != nil)
            .padding()
            .background(MeekerTheme.canvas)
        }
    }

    private func meetingWorkspace(_ meeting: MeetingSession) -> some View {
        VStack(spacing: 12) {
            meetingHeader(meeting)
            errorStatus
            if engine.failedChunksCount > 0 || engine.isRetryingFailedChunks {
                retrySegments
            }
            DuoSplitContainer(primaryRatio: 0.46, minSplitWidth: 640) {
                ScrollView {
                    summary(meeting)
                }
            } secondary: {
                ScrollView {
                    transcript(meeting)
                }
            } compact: {
                VStack(spacing: 14) {
                    Picker("Meeting contents", selection: $showSummary) {
                        Text("Transcript").tag(false)
                        Text("Summary").tag(true)
                    }
                    .pickerStyle(.segmented)
                    ScrollView {
                        if showSummary { summary(meeting) } else { transcript(meeting) }
                    }
                }
            }
            controls
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func meetingHeader(_ meeting: MeetingSession) -> some View {
        let elapsedLabel = MediaDurationFormatter.clockString(wholeSeconds: engine.elapsedSeconds)
        return VStack(alignment: .leading, spacing: 8) {
            if completed {
                let count = meeting.distinctSpeakerIds.count
                Label("Meeting · \(elapsedLabel) · \(count) speaker\(count == 1 ? "" : "s")", systemImage: "waveform")
                    .font(.subheadline).foregroundStyle(.secondary)
                Label("Minutes saved to Memory", systemImage: "checkmark.circle.fill")
                    .font(.headline).foregroundStyle(MeekerTheme.sage)
            } else {
                HStack(spacing: 7) {
                    MeetingRecordingPulseDot(isLive: engine.isRecording && !engine.isPaused)
                    Text(meetingStatus).font(.subheadline).foregroundStyle(.secondary)
                    Spacer()
                    if engine.uploadingChunksCount > 0 {
                        ProgressView().controlSize(.small).accessibilityLabel("Uploading audio")
                    }
                }
                HStack {
                    Text(title).font(.title.bold()).lineLimit(2)
                    Spacer()
                    Text(elapsedLabel)
                        .font(.title2.monospacedDigit())
                        .numericTransition(value: elapsedLabel, reduceMotion: reduceMotion)
                        .accessibilityLabel("Elapsed time, \(elapsedLabel)")
                }
                if engine.isRecording {
                    HStack(spacing: 4) {
                        ForEach(engine.waveformSamples.indices, id: \.self) { index in
                            let barHeight = max(3, CGFloat(engine.waveformSamples[index]) * 20)
                            Capsule()
                                .fill(engine.isPaused ? Color.secondary : MeekerTheme.sage)
                                .frame(width: 5, height: barHeight)
                                .animation(reduceMotion ? nil : .easeOut(duration: 0.10), value: barHeight)
                        }
                    }
                    .frame(height: 20)
                    .accessibilityHidden(true)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var meetingStatus: String {
        if engine.isFinalizing { return "Saving minutes…" }
        if engine.isAudioInterrupted { return engine.statusMessage }
        if !engine.isRecording { return "Minutes not saved" }
        return engine.isPaused ? "Paused" : "Meeting in progress"
    }

    @ViewBuilder private var errorStatus: some View {
        if let error = engine.microphoneError ?? engine.lastError ?? exportError {
            Text(error).font(.subheadline).foregroundStyle(.red).lineLimit(5).textSelection(.enabled)
            if AVAudioApplication.shared.recordPermission == .denied,
               let url = URL(string: UIApplication.openSettingsURLString) {
                Link(MeekerPlatform.openSettingsTitle, destination: url)
                    .frame(minHeight: 44)
            }
        }
    }

    private var retrySegments: some View {
        HStack {
            if engine.isRetryingFailedChunks {
                ProgressView()
                Text("Retrying audio…")
            } else {
                let count = engine.failedChunksCount
                Label("\(count) segment\(count == 1 ? "" : "s") waiting", systemImage: "clock")
                Spacer()
                Button("Retry") {
                    Task { await engine.retryFailedChunks(model: model) }
                }
                .frame(minHeight: 44)
                .disabled(locked)
            }
        }
    }

    @ViewBuilder private var controls: some View {
        if completed {
            Button {
                dismiss()
            } label: {
                Text(engine.extractedActions.isEmpty ? "Continue in Capture" : "Review assignments in Capture")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 38)
            }
            .buttonStyle(.borderedProminent)
        } else if engine.isFinalizing {
            ProgressView(engine.statusMessage)
                .multilineTextAlignment(.center)
                .padding(.vertical)
        } else if engine.isRecording {
            HStack(spacing: 12) {
                Button {
                    engine.togglePause()
                } label: {
                    Label(engine.isPaused ? "Resume" : "Pause", systemImage: engine.isPaused ? "play.fill" : "pause")
                        .frame(maxWidth: .infinity, minHeight: 38)
                }
                .buttonStyle(.bordered)
                .tint(.primary)
                .disabled(engine.isAudioInterrupted)
                Button {
                    showDiscardConfirmation = true
                } label: {
                    Label("End", systemImage: "stop").frame(maxWidth: .infinity, minHeight: 38)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
                .disabled(locked)
            }
            .font(.headline)
        } else {
            Button(action: finishMeeting) {
                Label("Retry saving minutes", systemImage: "arrow.clockwise")
                    .font(.headline).frame(maxWidth: .infinity, minHeight: 38)
            }
            .buttonStyle(.borderedProminent)
            .disabled(locked)
        }
    }

    private func finishMeeting() {
        guard !engine.isFinalizing, finalizeTask == nil else { return }
        let titleSnapshot = meetingTitle.isEmpty ? nil : meetingTitle
        let expectedBoundaryToken = model.accountBoundaryToken
        finalizeTask = Task {
            await engine.finishAndSynthesize(titleOverride: titleSnapshot, model: model)
            guard MeetingFinalizationPolicy.acceptsAccountBoundary(
                expectedToken: expectedBoundaryToken,
                currentToken: model.accountBoundaryToken,
                isTaskCancelled: Task.isCancelled
            ) else {
                return
            }
            finalizeTask = nil
            if completed { showSummary = true }
        }
    }

    private func speakerButton(_ id: String, name: String) -> some View {
        Button {
            renameDraft = name
            renamingSpeakerId = id
        } label: {
            HStack(spacing: 8) {
                Text(name).font(.headline)
                Image(systemName: "pencil").font(.subheadline).foregroundStyle(.secondary)
            }
            .frame(minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(engine.isFinalizing)
        .accessibilityLabel("Rename \(name)")
    }

    private func transcript(_ meeting: MeetingSession) -> some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            if meeting.segments.isEmpty {
                Text("The transcript appears as each 25-second segment is processed.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .padding(.vertical)
            }
            ForEach(meeting.segments) { segment in
                Divider()
                HStack(alignment: .top, spacing: 18) {
                    Text(segment.formattedTimestamp)
                        .font(.subheadline.monospacedDigit()).foregroundStyle(.secondary)
                        .padding(.top, 12)
                    VStack(alignment: .leading, spacing: 0) {
                        let name = meeting.speakerNames[segment.speakerId] ?? segment.speakerLabel
                        if completed {
                            Text(name).font(.headline).frame(minHeight: 44)
                        } else {
                            speakerButton(segment.speakerId, name: name)
                        }
                        Text(segment.text).textSelection(.enabled)
                    }
                }
                .padding(.bottom, 8)
            }
        }
    }

    private func summary(_ meeting: MeetingSession) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            if !meeting.distinctSpeakerIds.isEmpty {
                DisclosureGroup("Speakers") {
                    ForEach(meeting.distinctSpeakerIds, id: \.self) { id in
                        let name = meeting.speakerNames[id] ?? meeting.segments.first(where: { $0.speakerId == id })?.speakerLabel ?? id
                        speakerButton(id, name: name)
                    }
                    if completed {
                        Text("Renaming a speaker here does not rewrite saved minutes.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            highlights("Decisions", icon: "checkmark.circle", entries: meeting.decisions)
            highlights("Open questions", icon: "questionmark.circle", entries: meeting.openQuestions)
            ForEach(engine.extractedActions) { item in
                Divider()
                HStack(alignment: .top, spacing: 14) {
                    Image(systemName: item.kind.iconName).font(.title3)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.title).font(.headline)
                        let details = [item.assignee ?? item.speaker, item.formattedScheduleLabel].compactMap { $0 }
                        if !details.isEmpty {
                            Text(details.joined(separator: " · ")).font(.subheadline).foregroundStyle(.secondary)
                        }
                        if completed && item.status == .pending && !item.isAnyBackgroundJobActive {
                            Button("Review in Capture") {
                                model.reviewInCapture(item)
                                dismiss()
                            }
                            .frame(minHeight: 44)
                        }
                    }
                }
            }
            if let report = engine.finalizedReport {
                exports(report)
            } else if meeting.decisions.isEmpty && meeting.openQuestions.isEmpty && engine.extractedActions.isEmpty {
                Text("Decisions, questions and assignments appear here as the meeting progresses.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }

    @ViewBuilder private func highlights(_ title: String, icon: String, entries: [String]) -> some View {
        if !entries.isEmpty {
            Divider()
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: icon).font(.title3)
                VStack(alignment: .leading, spacing: 6) {
                    Text(title).font(.headline)
                    ForEach(entries.indices, id: \.self) { index in
                        Text(entries[index]).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    @ViewBuilder private func exports(_ report: WhitePaperReport) -> some View {
        let liveReport = model.whitePaperReports[report.id] ?? report
        let slidesURL = ExternalWebURL.validated(liveReport.googleSlidesUrl)
        let slidesFailed = liveReport.googleSlidesStatus == .failed
        let slidesInProgress = liveReport.isGeneratingGoogleSlides || (slidesStarted && !slidesFailed && slidesURL == nil)

        Divider()
        HStack {
            NavigationLink {
                ScrollView {
                    MarkdownOutlineView(markdown: liveReport.markdown)
                        .frame(maxWidth: .infinity, alignment: .leading).padding()
                }
                .navigationTitle("Minutes")
            } label: {
                Label("Open minutes", systemImage: "doc").frame(minHeight: 44)
            }
            Spacer()
            Menu {
                if let exportedDocURL {
                    Link(destination: exportedDocURL) { Label("Open Google Doc", systemImage: "arrow.up.right.square") }
                } else {
                    Button { exportMeetingDoc(liveReport) } label: {
                        Label("Save to Google Docs", systemImage: "doc.text")
                    }
                    .disabled(isExportingDoc)
                }
                if let slidesURL, !slidesInProgress, !slidesFailed {
                    Link(destination: slidesURL) { Label("Open Google Slides", systemImage: "arrow.up.right.square") }
                } else {
                    Button { startMeetingSlides(liveReport) } label: {
                        Label("Create recap slides", systemImage: "rectangle.on.rectangle")
                    }
                    .disabled(isStartingSlides || slidesInProgress)
                }
                ShareLink(item: liveReport.markdown) {
                    Label("Share Markdown", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                Button {
                    guard !isExportingPDF else { return }
                    isExportingPDF = true
                    let reportSnapshot = liveReport
                    Task {
                        defer { isExportingPDF = false }
                        do {
                            pdfURL = try await ResearchPDFExporter.exportMarkdownPDF(
                                kicker: "Meeting minutes", title: reportSnapshot.title,
                                subtitle: reportSnapshot.subtitle ?? "", markdownBody: reportSnapshot.markdown, style: reportSnapshot.style
                            )
                        } catch is CancellationError {
                            return
                        } catch {
                            exportError = error.localizedDescription
                        }
                    }
                } label: {
                    Label("Export PDF", systemImage: "doc")
                }
                .disabled(isExportingPDF)
            } label: {
                Image(systemName: "ellipsis").frame(width: 44, height: 44)
            }
            .accessibilityLabel("Export meeting minutes")
        }
        if isExportingDoc || isStartingSlides {
            ProgressView(isExportingDoc ? "Saving to Google Docs…" : "Starting slides…")
        }
        if let exportedDocURL {
            Link("Open Google Doc", destination: exportedDocURL)
        }
        if let slidesURL, !slidesInProgress, !slidesFailed {
            Link("Open Google Slides", destination: slidesURL)
        } else if slidesInProgress {
            let stageText: String = {
                if let stage = liveReport.googleSlidesStage?.trimmingCharacters(in: .whitespacesAndNewlines), !stage.isEmpty {
                    return stage
                }
                if let status = liveReport.googleSlidesStatus {
                    return "Creating Google Slides (\(status.rawValue))…"
                }
                return "Creating recap slides in Google Slides…"
            }()
            ProgressView(stageText)
        } else if slidesFailed {
            let errText = liveReport.googleSlidesError?.trimmingCharacters(in: .whitespacesAndNewlines)
            Text((errText?.isEmpty == false ? errText : nil) ?? "Couldn’t create Google Slides recap.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private func exportMeetingDoc(_ report: WhitePaperReport) {
        isExportingDoc = true
        exportError = nil
        Task {
            defer { isExportingDoc = false }
            do {
                let res = try await model.exportMeetingReportToGoogleDocs(report)
                if let url = ExternalWebURL.validated(res.googleDocUrl) {
                    exportedDocURL = url
                }
                model.showToast("Meeting Minutes saved to Google Docs!")
            } catch {
                exportError = error.localizedDescription
            }
        }
    }

    private func startMeetingSlides(_ report: WhitePaperReport) {
        isStartingSlides = true
        slidesStarted = false
        exportError = nil
        Task {
            defer { isStartingSlides = false }
            do {
                try await model.startMeetingRecapGoogleSlides(report)
                slidesStarted = true
                model.showToast("Building Executive Recap Slides in Google Slides...")
            } catch {
                exportError = error.localizedDescription
            }
        }
    }
}

private struct MeetingRecordingPulseDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isLive: Bool
    @State private var pulsing = false

    var body: some View {
        ZStack {
            if isLive && !reduceMotion {
                Circle()
                    .fill(Color.red.opacity(pulsing ? 0.0 : 0.45))
                    .frame(width: 10, height: 10)
                    .scaleEffect(pulsing ? 1.85 : 1.0)
                    .onAppear {
                        withAnimation(.easeOut(duration: 1.3).repeatForever(autoreverses: false)) {
                            pulsing = true
                        }
                    }
                    .onDisappear {
                        var t = Transaction()
                        t.disablesAnimations = true
                        withTransaction(t) { pulsing = false }
                    }
            }
            Circle()
                .fill(isLive ? Color.red : MeekerTheme.amber)
                .frame(width: 10, height: 10)
        }
        .frame(width: 12, height: 12)
        .accessibilityHidden(true)
    }
}
