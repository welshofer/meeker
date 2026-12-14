import AppIntents

struct MeekerShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: CaptureThoughtIntent(),
            phrases: [
                "Capture a thought in \(.applicationName)",
                "Brain dump in \(.applicationName)",
                "Tell \(.applicationName) to remember something",
            ],
            shortTitle: "Capture Thought",
            systemImageName: "mic.fill"
        )
        AppShortcut(
            intent: AskMemoryIntent(),
            phrases: [
                "Ask \(.applicationName) memory",
                "Search my \(.applicationName) memories",
            ],
            shortTitle: "Ask Memory",
            systemImageName: "brain.head.profile"
        )
        AppShortcut(
            intent: TodayBriefingIntent(),
            phrases: [
                "What's my \(.applicationName) briefing",
                "Read my \(.applicationName) schedule",
                "Check my \(.applicationName) agenda",
            ],
            shortTitle: "Daily Briefing",
            systemImageName: "sun.max.fill"
        )
        AppShortcut(
            intent: QuickAddTaskIntent(),
            phrases: [
                "Add a task in \(.applicationName)",
                "Remind me in \(.applicationName)",
            ],
            shortTitle: "Quick Add Task",
            systemImageName: "checklist"
        )
    }
}
