import Foundation

/// Capture the values shown when Share was tapped, without scanning the archive.
public struct ArchiveMarkdownExport: Sendable {
    private let render: @Sendable () -> String

    public init(
        sessions: [MeekerSession],
        actionItems: [ActionItem],
        exportedAt: Date = Date(),
        formatter: @escaping @Sendable ([MeekerSession], [ActionItem], Date) -> String = MemoryTopicExtractor.formatFullArchiveMarkdown
    ) {
        render = { formatter(sessions, actionItems, exportedAt) }
    }

    public func markdown() -> String { render() }
}
