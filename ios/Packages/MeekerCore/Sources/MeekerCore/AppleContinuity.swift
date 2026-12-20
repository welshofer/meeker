import Foundation

/// Apple Continuity Handoff (`NSUserActivity`) definitions and privacy-safe codecs
/// allowing seamless cross-device handoff between iPhone, iPad, and Mac.
public enum AppleHandoffActivity: String, CaseIterable, Sendable, Equatable {
    case capture = "com.meeker.activity.capture"
    case today = "com.meeker.activity.today"
    case project = "com.meeker.activity.project"
    case memory = "com.meeker.activity.memory"

    public static let deepLinkKey = "meekerDeepLink"
    public static let targetIDKey = "meekerTargetId"

    public var defaultTitle: String {
        switch self {
        case .capture: "Capture in Meeker"
        case .today: "Today in Meeker"
        case .project: "Project in Meeker"
        case .memory: "Memory in Meeker"
        }
    }

    public func userInfo(targetId: String? = nil) -> [String: String] {
        let trimmed = targetId?.trimmingCharacters(in: .whitespacesAndNewlines)
        let validId = (trimmed?.isEmpty == false) ? trimmed : nil
        let urlString: String
        switch self {
        case .capture:
            urlString = "meeker://capture"
        case .today:
            urlString = validId.map { "meeker://today?id=\($0)" } ?? "meeker://today"
        case .project:
            urlString = validId.map { "meeker://projects?id=\($0)" } ?? "meeker://projects"
        case .memory:
            urlString = validId.flatMap(AppleCommandRoute.memorySessionURL)?.absoluteString ?? "meeker://memory"
        }
        var info = [Self.deepLinkKey: urlString]
        if let validId {
            info[Self.targetIDKey] = validId
        }
        return info
    }

    public static func resolveURL(activityType: String, userInfo: [AnyHashable: Any]?) -> URL? {
        guard let kind = AppleHandoffActivity(rawValue: activityType) else { return nil }
        if let raw = userInfo?[deepLinkKey] as? String,
           let url = URL(string: raw),
           url.scheme?.lowercased() == "meeker" {
            return url
        }
        let targetId = userInfo?[targetIDKey] as? String
        if let fallback = kind.userInfo(targetId: targetId)[deepLinkKey] {
            return URL(string: fallback)
        }
        return nil
    }
}
