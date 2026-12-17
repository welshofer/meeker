import Foundation

/// The system notification is deliberately anonymous. The request date and
/// the fixed route are sufficient, even when the device is locked.
public struct FocusFinishAlert: Equatable, Sendable {
    public static let category = "MEEKER_FOCUS"
    public static let identifier = "meeker-focus-finish"
    public static let title = "Focus timer finished"
    public static let body = "Open Meeker to wrap up or add five minutes."

    public let deadline: Date

    public init?(_ timer: FocusSessionState?, now: Date = .now) {
        guard let timer, timer.alertEnabled, !timer.isPaused else { return nil }
        let end = timer.startedAt.addingTimeInterval(Double(timer.totalDurationSeconds))
        guard end > now else { return nil }
        deadline = end
    }

    public func delay(at now: Date) -> TimeInterval? {
        let remaining = deadline.timeIntervalSince(now)
        return remaining > 0 ? max(1, remaining) : nil
    }
}

/// Category shared with the briefing payload sent by the cloud service.
public enum BriefingAction: String, CaseIterable, Sendable {
    public static let category = "MEEKER_BRIEFING"
    case brief = "MEEKER_OPEN_BRIEF"
    case schedule = "MEEKER_OPEN_SCHEDULE"
    case reminders = "MEEKER_OPEN_REMINDERS"

    public var title: String {
        switch self {
        case .brief: "Read brief"
        case .schedule: "View schedule"
        case .reminders: "View reminders"
        }
    }

    public var symbol: String {
        switch self {
        case .brief: "sunrise"
        case .schedule: "calendar"
        case .reminders: "checklist"
        }
    }

    public static func researchDestination(id: String) -> URL? {
        guard !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              id.rangeOfCharacter(from: .controlCharacters) == nil else { return nil }
        var parts = URLComponents()
        parts.scheme = "meeker"
        parts.host = "research"
        parts.queryItems = [URLQueryItem(name: "id", value: id)]
        return parts.url
    }

    public static func destination(category: String, action: String?, defaultLink: String?) -> URL? {
        if category == FocusFinishAlert.category {
            guard action == nil, defaultLink == FocusActivityState.destination.absoluteString else { return nil }
            return FocusActivityState.destination
        }
        guard let action else {
            // The app also handles voice capture commands. A notification may
            // only navigate to destinations that our notification producers use.
            guard let link = defaultLink else { return nil }
            if link == "meeker://today" { return URL(string: link) }
            guard link.hasPrefix("meeker://research?"),
                  let parts = URLComponents(string: link), parts.fragment == nil,
                  let items = parts.queryItems, items.count == 1, items[0].name == "id",
                  let id = items[0].value else { return nil }
            return researchDestination(id: id)
        }
        guard category == Self.category, let selected = Self(rawValue: action) else { return nil }
        let bucket = switch selected {
        case .brief: "brief"
        case .schedule: "schedule"
        case .reminders: "reminders"
        }
        return URL(string: "meeker://today?bucket=\(bucket)")
    }
}

/// A launch response can arrive before SwiftUI has a scene to navigate.
/// Only the last selection is relevant when the scene becomes ready.
@MainActor
public final class NotificationNavigation {
    private var pending: URL?
    private var handler: (@MainActor (URL) -> Void)?

    public init() {}

    public func bind(_ handler: @escaping @MainActor (URL) -> Void) {
        self.handler = handler
        if let url = pending {
            pending = nil
            handler(url)
        }
    }

    public func receive(_ url: URL) {
        if let handler { handler(url) }
        else { pending = url }
    }
}

/// Use a separate queue for each notification identifier. A submitted system
/// add can finish after cancellation, so removal must wait for it.
@MainActor
public final class BriefingSchedule {
    private var latest: Task<Bool, Never>?

    public init() {}

    public func replace(
        committed: Bool = false, _ operation: @escaping @MainActor () async -> Bool
    ) -> Task<Bool, Never> {
        // A saved timer change outlives the view or task that initiated it.
        guard committed || !Task.isCancelled else { return Task { false } }
        let previous = latest
        previous?.cancel()
        let work = Task { @MainActor in
            _ = await previous?.value
            guard !Task.isCancelled else { return false }
            let success = await operation()
            return success && !Task.isCancelled
        }
        latest = work
        return work
    }
}
