import Foundation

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

    public static func destination(category: String, action: String?, defaultLink: String?) -> URL? {
        guard let action else {
            guard let defaultLink, let url = URL(string: defaultLink), url.scheme == "meeker" else { return nil }
            return url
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
