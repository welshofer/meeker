import MeekerCore
import SwiftUI

/// Full-featured Diarized Live Meeting Mode cockpit:
/// rolling 25s cloud diarization, tap-to-rename speakers, live Decisions & Action Items by owner,
/// and one-tap post-meeting Google Docs Minutes + Google Slides Recap deck.
struct MeetingModeSheet: View {
    @Environment(\.dismiss) private var dismiss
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

    private var speakerPalette: [Color] {
        [MeekerTheme.amber, MeekerTheme.cobalt, MeekerTheme.sage, MeekerTheme.coral, .purple, .teal]
    }

    private func colorForSpeaker(_ speakerId: String) -> Color {
        let ids = engine.meeting?.distinctSpeakerIds ?? []
        let idx = ids.firstIndex(of: speakerId) ?? abs(speakerId.hashValue)
        return speakerPalette[idx % speakerPalette.count]
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    meetingControlCard

                    if let mtg = engine.meeting, !mtg.distinctSpeakerIds.isEmpty {
                        speakerDirectoryCard(mtg)
                    }

                    if let report = engine.finalizedReport {
                        postMeetingExportsCard(report)
                    }

                    if let mtg = engine.meeting, (!mtg.decisions.isEmpty || !engine.extractedActions.isEmpty || !mtg.openQuestions.isEmpty) {
                        highlightsCard(mtg)
                    }

                    transcriptFeedCard
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Live Meeting Mode")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") {
                        if engine.isRecording {
                            showDiscardConfirmation = true
                        } else {
                            dismiss()
                        }
                    }
                    .disabled(engine.isFinalizing)
                }
            }
            .interactiveDismissDisabled(engine.isRecording || engine.isFinalizing)
            .confirmationDialog(
                "Discard Active Meeting Recording?",
                isPresented: $showDiscardConfirmation,
                titleVisibility: .visible
            ) {
                Button("End & Save Minutes") {
                    Task { await engine.finishAndSynthesize(titleOverride: meetingTitle.isEmpty ? nil : meetingTitle, model: model) }
                }
                Button("Discard Recording", role: .destructive) {
                    engine.cancelAndCleanup()
                    dismiss()
                }
                Button("Keep Recording", role: .cancel) {}
            } message: {
                Text("You can save structured Minutes now or discard this live meeting capture.")
            }
            .alert("Rename Speaker", isPresented: Binding(
                get: { renamingSpeakerId != nil },
                set: { if !$0 { renamingSpeakerId = nil } }
            )) {
                TextField("Participant name (e.g. Maya)", text: $renameDraft)
                Button("Save") {
                    if let spk = renamingSpeakerId {
                        let name = renameDraft
                        renamingSpeakerId = nil
                        Task { await engine.renameSpeaker(speakerId: spk, newName: name, model: model) }
                    }
                }
                Button("Cancel", role: .cancel) { renamingSpeakerId = nil }
            } message: {
                Text("Updates speaker labels across the transcript and extracted task owners.")
            }
            .onDisappear {
                if engine.isRecording {
                    engine.cancelAndCleanup()
                }
            }
        }
    }

    private var meetingControlCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                HStack(spacing: 6) {
                    Circle()
                        .fill(engine.isRecording ? (engine.isPaused ? MeekerTheme.amber : MeekerTheme.coral) : MeekerTheme.sage)
                        .frame(width: 9, height: 9)
                    Text(
                        engine.isFinalizing ? "Synthesizing Minutes…"
                        : engine.isRecording ? (engine.isPaused ? "Paused" : "Recording Live")
                        : engine.finalizedReport != nil ? "Minutes Ready"
                        : "Diarized Meeting Studio"
                    )
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if engine.uploadingChunksCount > 0 {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.mini)
                        Text("Diarizing")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(MeekerTheme.cobalt)
                    }
                }
                Text(engine.formattedElapsed)
                    .font(.subheadline.monospacedDigit().weight(.bold))
                    .foregroundStyle(.primary)
            }

            if !engine.isRecording && engine.finalizedReport == nil {
                TextField("Meeting title (e.g. Q2 Architecture Review)", text: $meetingTitle)
                    .textFieldStyle(.roundedBorder)
                    .font(.subheadline)
            } else if let title = engine.meeting?.title {
                Text(title)
                    .font(.headline)
            }

            // Live audio waveform bars
            HStack(alignment: .center, spacing: 4) {
                ForEach(Array(engine.waveformSamples.enumerated()), id: \.offset) { _, level in
                    Capsule()
                        .fill(engine.isRecording && !engine.isPaused ? MeekerTheme.amber : Color.secondary.opacity(0.28))
                        .frame(maxWidth: .infinity)
                        .frame(height: max(5, CGFloat(level) * 34))
                }
            }
            .frame(height: 36)

            Text(engine.statusMessage)
                .font(.caption)
                .foregroundStyle(.secondary)

            if let err = engine.lastError {
                Text(err)
                    .font(.caption2)
                    .foregroundStyle(MeekerTheme.coral)
            }

            if engine.failedChunksCount > 0 {
                Button {
                    Task { await engine.retryFailedChunks(model: model) }
                } label: {
                    HStack(spacing: 6) {
                        if engine.isRetryingFailedChunks {
                            ProgressView().controlSize(.mini)
                        } else {
                            Image(systemName: "arrow.clockwise.circle.fill")
                        }
                        Text(
                            engine.isRetryingFailedChunks
                                ? "Retrying queued audio..."
                                : "Retry \(engine.failedChunksCount) Queued Segment\(engine.failedChunksCount == 1 ? "" : "s")"
                        )
                        .font(.caption.weight(.semibold))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .background(MeekerTheme.amber.opacity(0.14), in: Capsule())
                    .foregroundStyle(MeekerTheme.amber)
                }
                .buttonStyle(.plain)
                .disabled(engine.isRetryingFailedChunks)
            }

            HStack(spacing: 10) {
                if !engine.isRecording && engine.finalizedReport == nil {
                    Button {
                        Task { await engine.startMeeting(title: meetingTitle, model: model) }
                    } label: {
                        HStack(spacing: 6) {
                            if engine.isStarting { ProgressView().tint(.white) }
                            Image(systemName: "record.circle.fill")
                            Text(engine.isStarting ? "Starting…" : "Start Live Meeting")
                        }
                        .font(.subheadline.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(MeekerTheme.orbGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(engine.isStarting)
                } else if engine.isRecording {
                    Button {
                        engine.togglePause()
                    } label: {
                        Label(engine.isPaused ? "Resume" : "Pause", systemImage: engine.isPaused ? "play.fill" : "pause.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                            .foregroundStyle(.primary)
                    }
                    .buttonStyle(.plain)

                    Button {
                        Task { await engine.finishAndSynthesize(titleOverride: meetingTitle.isEmpty ? nil : meetingTitle, model: model) }
                    } label: {
                        Label("End & Minutes", systemImage: "checkmark.seal.fill")
                            .font(.subheadline.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(MeekerTheme.sage, in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(engine.isFinalizing)
                }
            }
        }
        .padding(16)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func speakerDirectoryCard(_ mtg: MeetingSession) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("PARTICIPANTS — TAP TO RENAME")
                .font(.caption2.weight(.bold))
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(mtg.distinctSpeakerIds, id: \.self) { spkId in
                        let label = mtg.speakerNames[spkId] ?? spkId
                        let tint = colorForSpeaker(spkId)
                        Button {
                            renamingSpeakerId = spkId
                            renameDraft = label
                        } label: {
                            HStack(spacing: 5) {
                                Circle().fill(tint).frame(width: 8, height: 8)
                                Text(label)
                                    .font(.caption.weight(.semibold))
                                Image(systemName: "pencil")
                                    .font(.system(size: 9))
                                    .opacity(0.65)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(tint.opacity(0.12), in: Capsule())
                            .foregroundStyle(tint)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func postMeetingExportsCard(_ report: WhitePaperReport) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Post-Meeting Recap Actions", systemImage: "sparkles.rectangle.stack.fill")
                .font(.caption.weight(.bold))
                .foregroundStyle(MeekerTheme.amber)

            Text("Minutes are saved to Memory and Tasks. One-tap export into Google Docs or an Executive Slides Recap:")
                .font(.caption2)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                if let exportedDocURL {
                    Link(destination: exportedDocURL) {
                        Label("Open Google Doc", systemImage: "arrow.up.right.square.fill")
                            .font(.caption.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(MeekerTheme.cobalt, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                            .foregroundStyle(.white)
                    }
                } else {
                    Button {
                        exportMeetingDoc(report)
                    } label: {
                        HStack(spacing: 5) {
                            if isExportingDoc { ProgressView().tint(.white).controlSize(.mini) }
                            Image(systemName: "doc.text.fill")
                            Text(isExportingDoc ? "Saving…" : "Minutes → Google Doc")
                        }
                        .font(.caption.weight(.bold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 10)
                        .background(MeekerTheme.cobalt, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                        .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .disabled(isExportingDoc)
                }

                Button {
                    startMeetingSlides(report)
                } label: {
                    HStack(spacing: 5) {
                        if isStartingSlides { ProgressView().tint(.white).controlSize(.mini) }
                        Image(systemName: "play.rectangle.on.rectangle.fill")
                        Text(slidesStarted ? "Building Slides…" : "Recap → Slides")
                    }
                    .font(.caption.weight(.bold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background(MeekerTheme.amber, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                    .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .disabled(isStartingSlides || slidesStarted)
            }

            if let exportError {
                Text(exportError)
                    .font(.caption2)
                    .foregroundStyle(MeekerTheme.coral)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(MeekerTheme.amber.opacity(0.32), lineWidth: 1)
        )
    }

    private func highlightsCard(_ mtg: MeetingSession) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if !mtg.decisions.isEmpty {
                Label("Key Decisions (\(mtg.decisions.count))", systemImage: "checkmark.circle.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.sage)
                ForEach(mtg.decisions, id: \.self) { decision in
                    Text("• \(decision)")
                        .font(.caption)
                }
            }

            if !engine.extractedActions.isEmpty {
                Label("Action Items by Speaker (\(engine.extractedActions.count))", systemImage: "checklist")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.amber)
                    .padding(.top, mtg.decisions.isEmpty ? 0 : 4)
                ForEach(engine.extractedActions) { item in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "circle")
                            .font(.caption2)
                            .foregroundStyle(MeekerTheme.amber)
                            .padding(.top, 2)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.title).font(.caption.weight(.semibold))
                            if let owner = item.assignee ?? item.speaker {
                                Text("Owner: \(owner)\(item.dueDate.map { " · Due \($0)" } ?? "")")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }

            if !mtg.openQuestions.isEmpty {
                Label("Open Questions", systemImage: "questionmark.circle")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(MeekerTheme.cobalt)
                    .padding(.top, 4)
                ForEach(mtg.openQuestions, id: \.self) { q in
                    Text("• \(q)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var transcriptFeedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Diarized Transcript", systemImage: "text.bubble.fill")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(engine.meeting?.segments.count ?? 0) turns")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }

            if let segments = engine.meeting?.segments, !segments.isEmpty {
                ForEach(segments) { seg in
                    let tint = colorForSpeaker(seg.speakerId)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text(seg.speakerLabel)
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(tint)
                            Text(seg.formattedTimestamp)
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                        Text(seg.text)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.vertical, 4)
                }
            } else {
                Text("Segments appear here automatically every 25 seconds with speaker labels, decisions, and per-owner action items.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func exportMeetingDoc(_ report: WhitePaperReport) {
        isExportingDoc = true
        exportError = nil
        Task {
            defer { isExportingDoc = false }
            do {
                let res = try await model.exportMeetingReportToGoogleDocs(report)
                if let url = URL(string: res.googleDocUrl) {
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
