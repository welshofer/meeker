import Foundation

/// Structured starter templates for rapid voice or keyboard brain dumps.
public struct CaptureTemplate: Identifiable, Hashable, Sendable {
    public let id: String
    public let title: String
    public let iconName: String
    public let subtitle: String
    public let starterText: String

    public init(id: String, title: String, iconName: String, subtitle: String, starterText: String) {
        self.id = id
        self.title = title
        self.iconName = iconName
        self.subtitle = subtitle
        self.starterText = starterText
    }

    public static let presets: [CaptureTemplate] = [
        CaptureTemplate(
            id: "brain-dump",
            title: "Brain Dump",
            iconName: "sparkles",
            subtitle: "Free-form tasks, events & questions",
            starterText: "Top priorities right now: "
        ),
        CaptureTemplate(
            id: "meeting-notes",
            title: "Meeting Notes",
            iconName: "person.2.fill",
            subtitle: "Decisions, follow-ups & owners",
            starterText: "Meeting notes — Decisions: \nAction items to schedule and follow up on: "
        ),
        CaptureTemplate(
            id: "daily-standup",
            title: "Daily Standup",
            iconName: "sun.max.fill",
            subtitle: "Yesterday, today & blockers",
            starterText: "Today I need to finish: \nRemind me to follow up on: \nBlockers: "
        ),
        CaptureTemplate(
            id: "research-brief",
            title: "Research Brief",
            iconName: "magnifyingglass.circle.fill",
            subtitle: "Grounded web answers & comparisons",
            starterText: "Look up and compare "
        ),
    ]
}

/// Non-destructive recovery buffer captured before clearing an active session in CaptureView.
public struct CaptureUndoSnapshot: Equatable, Sendable {
    public let id: String
    public let activeSessionId: String
    public let transcript: String
    public let liveSummary: String
    public let ideasSummary: String
    public let proofResult: ProofResult?
    public let compaction: CompactionMetrics?
    public let capturedAt: Date

    public static let defaultWindowSeconds: TimeInterval = 8

    public init(
        id: String = UUID().uuidString,
        activeSessionId: String,
        transcript: String,
        liveSummary: String = "",
        ideasSummary: String = "",
        proofResult: ProofResult? = nil,
        compaction: CompactionMetrics? = nil,
        capturedAt: Date = Date()
    ) {
        self.id = id
        self.activeSessionId = activeSessionId
        self.transcript = transcript
        self.liveSummary = liveSummary
        self.ideasSummary = ideasSummary
        self.proofResult = proofResult
        self.compaction = compaction
        self.capturedAt = capturedAt
    }

    public var hasContent: Bool {
        !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !liveSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !ideasSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public func isRestorable(now: Date = Date(), windowSeconds: TimeInterval = CaptureUndoSnapshot.defaultWindowSeconds) -> Bool {
        guard hasContent else { return false }
        let elapsed = now.timeIntervalSince(capturedAt)
        return elapsed >= 0 && elapsed <= windowSeconds
    }

    public var previewSnippet: String {
        let singleLine = transcript
            .replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if singleLine.count <= 48 { return singleLine }
        return String(singleLine.prefix(45)) + "…"
    }
}
