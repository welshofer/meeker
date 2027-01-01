import Foundation

/// Canonical command routing shared across macOS Menu Bar `Commands`, iPadOS hardware
/// keyboard shortcuts, Home Screen Quick Actions, Handoff, and Control Center intents.
public enum AppleCommandRoute: String, CaseIterable, Codable, Sendable, Equatable {
    case openCapture
    case openToday
    case openProjects
    case openMemory
    case newCaptureSession
    case toggleVoiceCapture
    case openLiveCompanion
    case openSnapTutor
    case openMeetingMode
    case toggleFocusTimer
    case searchMemory
    case openQuickSwitcher
    case openSettings

    public var url: URL {
        switch self {
        case .openCapture: URL(string: "meeker://capture")!
        case .openToday: URL(string: "meeker://today")!
        case .openProjects: URL(string: "meeker://projects")!
        case .openMemory: URL(string: "meeker://memory")!
        case .newCaptureSession: URL(string: "meeker://capture?action=new")!
        case .toggleVoiceCapture: URL(string: "meeker://capture?action=toggle-voice")!
        case .openLiveCompanion: URL(string: "meeker://capture?action=live")!
        case .openSnapTutor: URL(string: "meeker://capture?action=snap-tutor")!
        case .openMeetingMode: URL(string: "meeker://capture?action=meeting")!
        case .toggleFocusTimer: URL(string: "meeker://focus?action=toggle")!
        case .searchMemory: URL(string: "meeker://memory?focus=search")!
        case .openQuickSwitcher: URL(string: "meeker://quick-switcher")!
        case .openSettings: URL(string: "meeker://settings")!
        }
    }

    public var menuTitle: String {
        switch self {
        case .openCapture: "Capture"
        case .openToday: "Today"
        case .openProjects: "Projects"
        case .openMemory: "Memory"
        case .newCaptureSession: "New Capture"
        case .toggleVoiceCapture: "Start or Stop Dictation"
        case .openLiveCompanion: "Talk Live"
        case .openSnapTutor: "Snap & Tutor"
        case .openMeetingMode: "Start Meeting Mode"
        case .toggleFocusTimer: "Pause or Resume Focus"
        case .searchMemory: "Search Memory"
        case .openQuickSwitcher: "Quick Switcher…"
        case .openSettings: "Settings…"
        }
    }

    /// Whether invoking this command should dismiss presented context (Settings, deep-linked
    /// project sheet, etc.). Toggling the Focus timer (`Cmd+Shift+F` / Control Center) is a
    /// background state toggle and must preserve whatever screen the user is actively viewing.
    public var clearsPresentedContext: Bool {
        self != .toggleFocusTimer && self != .openQuickSwitcher
    }

    /// Resolves whether a `meeker://` deep link URL should clear presented modals/project context.
    public static func clearsPresentedContext(for url: URL) -> Bool {
        parse(url)?.clearsPresentedContext ?? true
    }

    public static func parse(_ url: URL) -> AppleCommandRoute? {
        guard url.scheme?.lowercased() == "meeker" else { return nil }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let action = items.first { $0.name == "action" }?.value?.lowercased()
        let focus = items.first { $0.name == "focus" }?.value?.lowercased()
        let id = items.first { $0.name == "id" }?.value
        let bucket = items.first { $0.name == "bucket" }?.value
        switch url.host?.lowercased() {
        case "capture":
            guard id == nil, bucket == nil else { return nil }
            switch action {
            case "new": return .newCaptureSession
            case "toggle-voice": return .toggleVoiceCapture
            case "live": return .openLiveCompanion
            case "snap-tutor": return .openSnapTutor
            case "meeting": return .openMeetingMode
            case nil: return .openCapture
            default: return nil
            }
        case "today":
            return (id == nil && bucket == nil && action == nil) ? .openToday : nil
        case "projects":
            return (id == nil && action == nil) ? .openProjects : nil
        case "memory":
            return focus == "search" ? .searchMemory : (id == nil ? .openMemory : nil)
        case "focus":
            return action == "toggle" ? .toggleFocusTimer : nil
        case "quick-switcher":
            return .openQuickSwitcher
        case "settings":
            return .openSettings
        default:
            return nil
        }
    }

    /// Builds a canonical `meeker://memory?id=<sessionId>` deep link used by Spotlight,
    /// Handoff, and keyboard/command navigation.
    public static func memorySessionURL(id: String) -> URL? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var comps = URLComponents()
        comps.scheme = "meeker"
        comps.host = "memory"
        comps.queryItems = [URLQueryItem(name: "id", value: trimmed)]
        return comps.url
    }

    public static func memorySessionID(from url: URL) -> String? {
        guard url.scheme?.lowercased() == "meeker", url.host?.lowercased() == "memory" else { return nil }
        let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "id" })?.value?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let raw, !raw.isEmpty else { return nil }
        return raw
    }
}

/// Privacy-safe native macOS titlebar and iPadOS Stage Manager window chrome strings.
/// Deliberately omits private task titles or spoken transcript text from system chrome.
public struct WindowChromeState: Equatable, Sendable {
    public let title: String
    public let subtitle: String

    public init(
        tabTitle: String,
        isRecording: Bool,
        focusRunning: Bool,
        focusPaused: Bool,
        openTaskCount: Int,
        pendingSuggestionCount: Int
    ) {
        let normalizedTab = tabTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let tab = normalizedTab.isEmpty ? "Capture" : normalizedTab
        self.title = "Meeker — \(tab)"

        if isRecording {
            self.subtitle = "Listening…"
        } else if focusRunning {
            self.subtitle = "Focus active"
        } else if focusPaused {
            self.subtitle = "Focus paused"
        } else if pendingSuggestionCount > 0 {
            self.subtitle = pendingSuggestionCount == 1
                ? "1 suggestion waiting"
                : "\(pendingSuggestionCount) suggestions waiting"
        } else if openTaskCount > 0 {
            self.subtitle = openTaskCount == 1 ? "1 open task" : "\(openTaskCount) open tasks"
        } else {
            self.subtitle = "All clear"
        }
    }
}

/// Normalizes and bounds text payloads dropped from other macOS / iPadOS apps
/// (Safari, Mail, Apple Notes, Messages) into Meeker Capture.
public enum AppleDropPayload {
    public static let maxDroppedCharacters = 8_000

    public static func sanitize(_ droppedStrings: [String]) -> String? {
        let cleaned = droppedStrings
            .map { $0.replacingOccurrences(of: "\u{0000}", with: "").trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return nil }
        let joined = cleaned.joined(separator: "\n\n")
        if joined.count <= maxDroppedCharacters {
            return joined
        }
        return String(joined.prefix(maxDroppedCharacters))
    }

    public static func merge(existingDraft: String, droppedStrings: [String]) -> String? {
        guard let payload = sanitize(droppedStrings) else { return nil }
        let trimmedDraft = existingDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDraft.isEmpty else { return payload }
        let combined = "\(trimmedDraft)\n\n\(payload)"
        if combined.count <= maxDroppedCharacters {
            return combined
        }
        return String(combined.prefix(maxDroppedCharacters))
    }
}

/// Sanitizes document job metadata for AirPrint (`UIPrintInteractionController`) and
/// macOS Print (`NSPrintOperation`) so spooler job names never include control characters or path separators.
public struct ApplePrintJobDescriptor: Equatable, Sendable {
    public let jobName: String

    public init(rawTitle: String, fallback: String = "Meeker Note") {
        let stripped = rawTitle
            .replacingOccurrences(of: #"[\r\n\t/\\:]+"#, with: " ", options: .regularExpression)
            .unicodeScalars
            .filter { $0.value >= 0x20 && $0.value != 0x7F }
        let clean = String(String.UnicodeScalarView(stripped))
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if clean.isEmpty {
            self.jobName = fallback
        } else {
            self.jobName = String(clean.prefix(80))
        }
    }
}

/// Scene identifiers and payload validation for multi-window SwiftUI scenes
/// on iPadOS Stage Manager and macOS Catalyst.
public enum AppleWindowSceneID {
    public static let memoryConversation = "meeker.window.memory"

    public static func validatedSessionID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.count <= 128,
              !trimmed.contains(where: \.isNewline) else {
            return nil
        }
        return trimmed
    }
}
