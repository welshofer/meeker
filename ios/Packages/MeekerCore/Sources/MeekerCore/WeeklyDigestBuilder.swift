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

        let window = windowStart..<windowEnd
        func activityDate(_ value: String) -> Date? {
            if value.count != 10, let instant = DateFormatting.parseISO(value) { return instant }
            // Floating dates belong to the report calendar, including on clock-change days.
            let day = String(value.prefix(10))
            let parts = day.split(separator: "-").compactMap { Int($0) }
            guard parts.count == 3,
                  let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])),
                  ymdString(date, calendar: calendar) == day else { return nil }
            return date
        }

        let recentSessions = sessions
            .compactMap { session -> (session: MeekerSession, activity: Date)? in
                guard let date = activityDate(session.updatedAt) ?? activityDate(session.createdAt),
                      window.contains(date) else { return nil }
                return (session, date)
            }
            .sorted { $0.activity > $1.activity }

        let visibleItems = actionItems.filter { $0.status != .dismissed && $0.status != .undone }

        let recentCompletedTasks = visibleItems.filter { item in
            item.kind == .task && item.status == .completed && activityDate(item.updatedAt).map(window.contains) == true
        }

        let openTasks = ActionSyncMerger.sortTasks(
            visibleItems.filter { $0.kind == .task && $0.status == .created }, by: .smart
        )

        let upcomingEvents = visibleItems
            .compactMap { item -> (ActionItem, Date)? in
                guard item.kind == .calendarEvent, item.status == .scheduled,
                      let start = item.start.flatMap(DateFormatting.parseISO), start >= windowStart else { return nil }
                return (item, start)
            }
            .sorted { $0.1 < $1.1 }
            .map(\.0)

        let researchBriefs = visibleItems.compactMap { item -> (brief: ActionItem, snippet: String)? in
            guard item.kind == .searchQuery, let date = activityDate(item.updatedAt),
                  window.contains(date) else { return nil }
            let short = item.condensedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if !short.isEmpty { return (item, short) }
            let detail = item.detailedAnswer?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return detail.isEmpty ? nil : (item, String(detail.prefix(220)))
        }

        let totalTrackedTasks = recentCompletedTasks.count + openTasks.count
        let completionPct = totalTrackedTasks > 0
            ? Int((Double(recentCompletedTasks.count) / Double(totalTrackedTasks) * 100.0).rounded())
            : 0

        let totalWords = recentSessions.reduce(0) { total, entry in
            let session = entry.session
            let words = MarkdownExporter.wordCount(session.memoryTranscript)
            // Stored counts can describe the original, uncorrected dictation.
            return total + (session.correctedText?.isEmpty == false ? words : max(session.wordCount, words))
        }
        let topTopics = MemoryTopicExtractor.extractTopTopics(from: recentSessions.map(\.session), limit: 6)

        var seenURIs = Set<String>()
        var allSources: [GroundingSource] = []
        for (brief, _) in researchBriefs {
            for src in brief.sources ?? [] where !src.uri.isEmpty && seenURIs.insert(src.uri).inserted {
                allSources.append(src)
            }
        }

        let executiveSummary: String
        if recentSessions.isEmpty && totalTrackedTasks == 0 && upcomingEvents.isEmpty && researchBriefs.isEmpty {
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
            for (brief, snippet) in researchBriefs.prefix(8) {
                lines.append("### \(brief.title)\n\(snippet)")
            }
            sections.append(lines.joined(separator: "\n\n"))
        }

        // 6. Key Session Takeaways
        if !recentSessions.isEmpty {
            var lines = ["## Key Session Takeaways"]
            for (session, activity) in recentSessions.prefix(10) {
                let note = !session.ideasSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? session.ideasSummary.trimmingCharacters(in: .whitespacesAndNewlines)
                    : (!session.shareableSummary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? session.shareableSummary.trimmingCharacters(in: .whitespacesAndNewlines)
                        : String(session.memoryTranscript.prefix(180)))
                lines.append("### \(session.title) *(\(ymdString(activity, calendar: calendar)))*\n\(note)")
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
