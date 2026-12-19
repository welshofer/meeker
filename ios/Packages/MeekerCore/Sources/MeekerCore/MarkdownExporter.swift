import Foundation

public extension MeekerSession {
    /// Old imports may have only the last update timestamp.
    var captureDate: Date? {
        DateFormatting.parseISO(createdAt) ?? DateFormatting.parseISO(updatedAt)
    }
}

/// Pure Markdown formatter for exporting voice sessions via iOS ShareLink, clipboard, or Drive.
public enum MarkdownExporter {
    /// Archived conversations keep their capture date when shared again later.
    public static func formatSession(
        _ session: MeekerSession,
        actionItems: [ActionItem],
        exportedAt: Date = Date()
    ) -> String {
        return formatSession(
            title: session.title,
            transcript: session.memoryTranscript,
            liveSummary: session.shareableSummary,
            ideasSummary: session.ideasSummary,
            actionItems: actionItems,
            exportedAt: session.captureDate ?? exportedAt
        )
    }

    public static func formatSession(
        title: String,
        transcript: String,
        liveSummary: String = "",
        ideasSummary: String = "",
        actionItems: [ActionItem] = [],
        compaction: CompactionMetrics? = nil,
        exportedAt: Date = Date()
    ) -> String {
        let cleanedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        var sections: [String] = []
        sections.append("# \(cleanedTitle.isEmpty ? "Meeker Voice Session" : cleanedTitle)")

        let words = wordCount(transcript)
        let tokens = TokenMetrics.estimateTokens(transcript)
        var metaParts = ["Captured \(DateFormatting.ymdString(exportedAt))"]
        if words > 0 {
            metaParts.append("\(words) words (~\(tokens) tokens)")
        }
        if let compaction, compaction.ratioPercent > 0 {
            metaParts.append("-\(Int(compaction.ratioPercent))% compacted")
        }
        sections.append("*\(metaParts.joined(separator: " · "))*")

        let trimmedIdeas = ideasSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedIdeas.isEmpty {
            sections.append("## Main Takeaways\n\(trimmedIdeas)")
        }

        let trimmedSummary = liveSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedSummary.isEmpty {
            sections.append("## Live Notes\n\(trimmedSummary)")
        }

        let visibleItems = actionItems.filter { $0.status != .dismissed && $0.status != .undone }
        if !visibleItems.isEmpty {
            var actionLines: [String] = ["## Extracted Actions"]

            let events = visibleItems.filter { $0.kind == .calendarEvent }
            if !events.isEmpty {
                actionLines.append("### Schedule")
                for e in events {
                    let when = e.formattedScheduleLabel.map { " (\($0))" } ?? ""
                    actionLines.append("- **\(e.title)**\(when) — *\(e.status.rawValue.capitalized)*")
                }
            }

            let tasks = visibleItems.filter { $0.kind == .task }
            if !tasks.isEmpty {
                actionLines.append("### Tasks")
                for t in tasks {
                    let box = t.status == .completed ? "[x]" : "[ ]"
                    let due = t.dueDate.map { " *(Due \($0))*" } ?? ""
                    actionLines.append("- \(box) \(t.title)\(due)")
                }
            }

            let queries = visibleItems.filter { $0.kind == .searchQuery }
            if !queries.isEmpty {
                actionLines.append("### Research")
                for q in queries {
                    if let ans = q.exportAnswer {
                        actionLines.append("- **\(q.title)**: \(ans)")
                    } else {
                        actionLines.append("- **\(q.title)**")
                    }
                }
            }

            sections.append(actionLines.joined(separator: "\n"))
        }

        let trimmedTranscript = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedTranscript.isEmpty {
            sections.append("## Full Transcript\n\(trimmedTranscript)")
        }

        return sections.joined(separator: "\n\n")
    }

    /// Keep the PDF subtitle and the Markdown metadata on the same calendar day.
    public static func sessionPDFContent(
        title: String, transcript: String, liveSummary: String, ideasSummary: String,
        actionItems: [ActionItem], compaction: CompactionMetrics?, capturedAt: Date
    ) -> (subtitle: String, body: String) {
        let markdown = formatSession(
            title: title, transcript: transcript, liveSummary: liveSummary, ideasSummary: ideasSummary,
            actionItems: actionItems, compaction: compaction, exportedAt: capturedAt
        )
        let subtitle = "Captured \(DateFormatting.ymdString(capturedAt)) · \(wordCount(transcript)) words"
        let rawBody = markdown.components(separatedBy: .newlines).dropFirst(2).joined(separator: "\n")
        return (subtitle, MathMLRenderer.prettyPlainText(for: rawBody))
    }

    public static func wordCount(_ text: String) -> Int {
        text.split(whereSeparator: \.isWhitespace).count
    }
}

extension ActionItem {
    /// Prefer the short answer and keep a detail-only report useful in conversation lists.
    var exportAnswer: String? {
        if let summary = condensedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty {
            return summary
        }
        guard let detail = detailedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty else {
            return nil
        }
        let excerpt = detail.prefix(220)
        let line = excerpt.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return excerpt.endIndex < detail.endIndex ? line + "…" : line
    }
}
