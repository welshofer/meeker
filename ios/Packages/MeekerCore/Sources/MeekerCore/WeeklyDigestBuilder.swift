import Foundation

public struct WeeklyDigest: Equatable, Sendable {
    public let title: String
    public let subtitle: String
    public let executiveSummary: String
    public let markdownBody: String
    public let sources: [GroundingSource]
    public let sessionsCount: Int
    public let completedTasksCount: Int
    public let openTasksCount: Int
    public let upcomingEventsCount: Int
    public let researchBriefsCount: Int

    public init(
        title: String,
        subtitle: String,
        executiveSummary: String,
        markdownBody: String,
        sources: [GroundingSource],
        sessionsCount: Int,
        completedTasksCount: Int,
        openTasksCount: Int,
        upcomingEventsCount: Int,
        researchBriefsCount: Int
    ) {
        self.title = title
        self.subtitle = subtitle
        self.executiveSummary = executiveSummary
        self.markdownBody = markdownBody
        self.sources = sources
        self.sessionsCount = sessionsCount
        self.completedTasksCount = completedTasksCount
        self.openTasksCount = openTasksCount
        self.upcomingEventsCount = upcomingEventsCount
        self.researchBriefsCount = researchBriefsCount
    }
}

/// Deterministic 7-day executive rollup builder rendered as Markdown for multi-page vector PDF export.
public enum WeeklyDigestBuilder {
    public static func build(
        sessions: [MeekerSession],
        actionItems: [ActionItem],
        referenceDate: Date = Date(),
        calendar: Calendar = .current
    ) -> WeeklyDigest {
        let startOfToday = calendar.startOfDay(for: referenceDate)
        let windowStart = calendar.date(byAdding: .day, value: -6, to: startOfToday) ?? startOfToday.addingTimeInterval(-6 * 86_400)
        let windowEnd = calendar.date(byAdding: .day, value: 1, to: startOfToday) ?? referenceDate.addingTimeInterval(86_400)

        let startYMD = ymdString(windowStart, calendar: calendar)
        let endYMD = ymdString(startOfToday, calendar: calendar)

        let recentSessions = sessions
            .filter { s in
                if let d = DateFormatting.parseISO(s.updatedAt) ?? DateFormatting.parseISO(s.createdAt) {
                    return d >= windowStart && d <= windowEnd
                }
                let prefix = String(s.updatedAt.prefix(10))
                return prefix >= startYMD && prefix <= endYMD
            }
            .sorted { $0.updatedAt > $1.updatedAt }

        let visibleItems = actionItems.filter { $0.status != .dismissed && $0.status != .undone }

        let recentCompletedTasks = visibleItems.filter { item in
            guard item.kind == .task, item.status == .completed else { return false }
            if let d = DateFormatting.parseISO(item.updatedAt) {
                return d >= windowStart && d <= windowEnd
            }
            return String(item.updatedAt.prefix(10)) >= startYMD
        }

        let openTasks = visibleItems
            .filter { $0.kind == .task && $0.status == .created }
            .sorted { lhs, rhs in
                if (lhs.pinned ?? false) != (rhs.pinned ?? false) { return lhs.pinned == true }
                if lhs.effectivePriority != rhs.effectivePriority { return lhs.effectivePriority > rhs.effectivePriority }
                return (lhs.dueDate ?? "9999-99-99") < (rhs.dueDate ?? "9999-99-99")
            }

        let upcomingEvents = visibleItems
            .filter { item in
                guard item.kind == .calendarEvent, item.status == .scheduled,
                      let start = item.start.flatMap(DateFormatting.parseISO) else { return false }
                return start >= windowStart
            }
            .sorted { ($0.start ?? "9999") < ($1.start ?? "9999") }

        let researchBriefs = visibleItems.filter { item in
            guard item.kind == .searchQuery else { return false }
            let hasAnswer = !(item.condensedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                || !(item.detailedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
            guard hasAnswer else { return false }
            if let d = DateFormatting.parseISO(item.updatedAt) {
                return d >= windowStart && d <= windowEnd
            }
            return true
        }

        let totalTrackedTasks = recentCompletedTasks.count + openTasks.count
        let completionPct = totalTrackedTasks > 0
            ? Int((Double(recentCompletedTasks.count) / Double(totalTrackedTasks) * 100.0).rounded())
            : 0

        let totalWords = recentSessions.reduce(0) { total, session in
            let words = MarkdownExporter.wordCount(session.memoryTranscript)
            // Stored counts can describe the original, uncorrected dictation.
            return total + (session.correctedText?.isEmpty == false ? words : max(session.wordCount, words))
        }
        let topTopics = MemoryTopicExtractor.extractTopTopics(from: recentSessions, limit: 6)

        var seenURIs = Set<String>()
        var allSources: [GroundingSource] = []
        for brief in researchBriefs {
            for src in brief.sources ?? [] where !src.uri.isEmpty && seenURIs.insert(src.uri).inserted {
                allSources.append(src)
            }
        }

        let executiveSummary: String
        if recentSessions.isEmpty && visibleItems.isEmpty {
            executiveSummary = "Quiet week with no recorded voice captures or open actions yet. Tap the microphone in Meeker whenever thoughts strike to start building your weekly digest."
        } else {
            var summaryBits: [String] = [
                "Captured **\(recentSessions.count) session\(recentSessions.count == 1 ? "" : "s")** (\(totalWords) words)",
                "completed **\(recentCompletedTasks.count) task\(recentCompletedTasks.count == 1 ? "" : "s")**",
            ]
            if !openTasks.isEmpty {
                let urgentCount = openTasks.filter { $0.effectivePriority >= .high }.count
                let urgentSuffix = urgentCount > 0 ? " (\(urgentCount) high/urgent)" : ""
                summaryBits.append("**\(openTasks.count) open commitment\(openTasks.count == 1 ? "" : "s")**\(urgentSuffix)")
            }
            if !researchBriefs.isEmpty {
                summaryBits.append("**\(researchBriefs.count) grounded research brief\(researchBriefs.count == 1 ? "" : "s")**")
            }
            executiveSummary = summaryBits.joined(separator: ", ") + "."
        }

        var sections: [String] = []

        // 1. KPI Summary Table
        sections.append("""
        ## Week at a Glance

        | Metric | Count | Notes |
        | :--- | ---: | :--- |
        | Voice Captures | \(recentSessions.count) | \(totalWords) total words distilled |
        | Completed Tasks | \(recentCompletedTasks.count) | \(totalTrackedTasks > 0 ? "\(completionPct)% completion rate" : "No tracked tasks") |
        | Open Commitments | \(openTasks.count) | \(openTasks.filter { $0.effectivePriority == .urgent }.count) urgent · \(openTasks.filter { $0.effectivePriority == .high }.count) high |
        | Scheduled Events | \(upcomingEvents.count) | Active calendar blocks |
        | Research Briefs | \(researchBriefs.count) | \(allSources.count) grounded web source\(allSources.count == 1 ? "" : "s") |
        """)

        if !topTopics.isEmpty {
            let themes = topTopics.map { "**\($0.label)** (\($0.sessionCount))" }.joined(separator: " · ")
            sections.append("> **Recurring Themes:** \(themes)")
        }

        // 2. Priority & Open Commitments
        if !openTasks.isEmpty {
            var lines = ["## Priority & Open Commitments"]
            for task in openTasks.prefix(15) {
                let prioBadge = task.effectivePriority != .normal ? " `\(task.effectivePriority.displayName.uppercased())`" : ""
                let due = task.dueDate.map { " *(Due \($0))*" } ?? ""
                let tags = (task.tags ?? []).isEmpty ? "" : " " + (task.tags ?? []).map { "`#\($0)`" }.joined(separator: " ")
                lines.append("- [ ] **\(task.title)**\(prioBadge)\(due)\(tags)")
            }
            sections.append(lines.joined(separator: "\n"))
        }

        // 3. Completed Wins
        if !recentCompletedTasks.isEmpty {
            var lines = ["## Completed Wins"]
            for task in recentCompletedTasks.prefix(15) {
                lines.append("- [x] \(task.title)")
            }
            sections.append(lines.joined(separator: "\n"))
        }

        // 4. Schedule Overview
        if !upcomingEvents.isEmpty {
            var lines = ["## Schedule & Calendar"]
            for event in upcomingEvents.prefix(12) {
                let when = event.formattedScheduleLabel.map { " — \($0)" } ?? ""
                let conflict = event.conflictWarning.map { " *(Conflict: \($0))*" } ?? ""
                lines.append("- **\(event.title)**\(when)\(conflict)")
            }
            sections.append(lines.joined(separator: "\n"))
        }

        // 5. Grounded Research Highlights
        if !researchBriefs.isEmpty {
            var lines = ["## Grounded Research Highlights"]
            for brief in researchBriefs.prefix(8) {
                let snippet = brief.condensedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines)
                    ?? String((brief.detailedAnswer ?? "").prefix(220))
                lines.append("### \(brief.title)\n\(snippet)")
            }
            sections.append(lines.joined(separator: "\n\n"))
        }

        // 6. Key Session Takeaways
        if !recentSessions.isEmpty {
            var lines = ["## Key Session Takeaways"]
            for session in recentSessions.prefix(10) {
                let note = !session.ideasSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? session.ideasSummary.trimmingCharacters(in: .whitespacesAndNewlines)
                    : (!session.liveSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? session.liveSummary.trimmingCharacters(in: .whitespacesAndNewlines)
                        : String(session.memoryTranscript.prefix(180)))
                lines.append("### \(session.title) *(\(String(session.updatedAt.prefix(10))))*\n\(note)")
            }
            sections.append(lines.joined(separator: "\n\n"))
        }

        let subtitle = "\(startYMD) to \(endYMD) · \(recentSessions.count) session\(recentSessions.count == 1 ? "" : "s") · \(completionPct)% task completion"

        return WeeklyDigest(
            title: "Weekly Executive Digest",
            subtitle: subtitle,
            executiveSummary: executiveSummary,
            markdownBody: sections.joined(separator: "\n\n"),
            sources: allSources,
            sessionsCount: recentSessions.count,
            completedTasksCount: recentCompletedTasks.count,
            openTasksCount: openTasks.count,
            upcomingEventsCount: upcomingEvents.count,
            researchBriefsCount: researchBriefs.count
        )
    }

    private static func ymdString(_ date: Date, calendar: Calendar) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }
}
