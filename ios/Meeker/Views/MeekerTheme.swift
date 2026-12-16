import SwiftUI
import UIKit

@MainActor
enum MeekerHaptics {
    static var isEnabled: Bool = true

    static func recordingStarted() {
        guard isEnabled else { return }
        let gen = UIImpactFeedbackGenerator(style: .medium)
        gen.prepare()
        gen.impactOccurred()
    }

    static func recordingStopped() {
        guard isEnabled else { return }
        let gen = UIImpactFeedbackGenerator(style: .soft)
        gen.prepare()
        gen.impactOccurred()
    }

    static func actionApproved() {
        guard isEnabled else { return }
        let gen = UINotificationFeedbackGenerator()
        gen.prepare()
        gen.notificationOccurred(.success)
    }

    static func taskCompleted() {
        guard isEnabled else { return }
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.prepare()
        gen.impactOccurred()
    }

    static func warning() {
        guard isEnabled else { return }
        let gen = UINotificationFeedbackGenerator()
        gen.prepare()
        gen.notificationOccurred(.warning)
    }

    static func lightTap() {
        guard isEnabled else { return }
        let gen = UIImpactFeedbackGenerator(style: .light)
        gen.prepare()
        gen.impactOccurred()
    }
}

enum WorkspaceAppearance: String, CaseIterable {
    case system, light, dark

    var scheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

enum WorkspaceType: String, CaseIterable {
    case system, rounded, serif

    var design: Font.Design? {
        switch self {
        case .system: nil
        case .rounded: .rounded
        case .serif: .serif
        }
    }
}

enum WorkspaceAccent: String, CaseIterable, Sendable {
    case amber, ocean, pine, iris

    func color(dark: Bool) -> UIColor {
        let rgb: (CGFloat, CGFloat, CGFloat)
        switch self {
        case .amber: rgb = dark ? (1, 0.55, 0.28) : (0.79, 0.27, 0.04)
        case .ocean: rgb = dark ? (0.32, 0.73, 1) : (0.02, 0.36, 0.74)
        case .pine: rgb = dark ? (0.31, 0.84, 0.64) : (0.02, 0.44, 0.31)
        case .iris: rgb = dark ? (0.75, 0.63, 1) : (0.41, 0.22, 0.77)
        }
        return UIColor(red: rgb.0, green: rgb.1, blue: rgb.2, alpha: 1)
    }

    var swatch: Color {
        Color(uiColor: UIColor { traits in self.color(dark: traits.userInterfaceStyle == .dark) })
    }
}

// Propagate the preference to existing dynamic UIColors as well as SwiftUI.
// A trait change invalidates the colors without recreating the tab hierarchy.
private struct AccentTrait: UITraitDefinition {
    static let defaultValue = WorkspaceAccent.amber
    static let affectsColorAppearance = true
}

private struct AccentKey: UITraitBridgedEnvironmentKey {
    static let defaultValue = WorkspaceAccent.amber

    static func read(from traitCollection: UITraitCollection) -> WorkspaceAccent {
        traitCollection[AccentTrait.self]
    }

    static func write(to mutableTraits: inout any UIMutableTraits, value: WorkspaceAccent) {
        mutableTraits[AccentTrait.self] = value
    }
}

extension EnvironmentValues {
    var workspaceAccent: WorkspaceAccent {
        get { self[AccentKey.self] }
        set { self[AccentKey.self] = newValue }
    }
}

struct WorkspaceStyle: ViewModifier {
    @AppStorage("meeker.appearance") private var appearance = WorkspaceAppearance.system
    @AppStorage("meeker.accent") private var accent = WorkspaceAccent.amber
    @AppStorage("meeker.type") private var type = WorkspaceType.system

    func body(content: Content) -> some View {
        content
            .tint(accent.swatch)
            .fontDesign(type.design)
            .environment(\.workspaceAccent, accent)
            .preferredColorScheme(appearance.scheme)
    }
}

/// Limit glass to the control layer. Keep a defined edge against white and
/// black canvases when the user requests less transparency or more contrast.
struct ComposerSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 25, style: .continuous)
        if opaque || contrast == .increased {
            content
                .background(Color(uiColor: .secondarySystemBackground), in: shape)
                .overlay { shape.strokeBorder(.primary.opacity(0.35)).allowsHitTesting(false) }
        } else {
            #if compiler(>=6.2)
            if #available(iOS 26, *) {
                content.glassEffect(.regular, in: shape)
            } else {
                content.background(.regularMaterial, in: shape)
            }
            #else
            content.background(.regularMaterial, in: shape)
            #endif
        }
    }
}

struct CaptureActionSurface: ViewModifier {
    @Environment(\.workspaceAccent) private var accent
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let icon = content.foregroundStyle(scheme == .dark ? Color.black : .white)
        #if compiler(>=6.2)
        if #available(iOS 26, *), !opaque, contrast == .standard {
            icon.glassEffect(.regular.tint(accent.swatch).interactive(!reduceMotion), in: Circle())
        } else {
            icon.background(accent.swatch, in: Circle())
        }
        #else
        icon.background(accent.swatch, in: Circle())
        #endif
    }
}

enum MeekerTheme {
    static let amber = Color(uiColor: UIColor { traits in
        traits[AccentTrait.self].color(dark: traits.userInterfaceStyle == .dark)
    })
    static let canvas = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .systemBackground : UIColor(red: 1, green: 0.993, blue: 0.986, alpha: 1)
    })
    static let field = Color.primary.opacity(0.055)
    static let slidesGold = Color(red: 0.85, green: 0.56, blue: 0.04)
    static let sheetsGreen = Color(red: 0.09, green: 0.54, blue: 0.30)
    static let warmGold = Color(red: 0.96, green: 0.68, blue: 0.25)
    static let sage = Color(red: 0.16, green: 0.56, blue: 0.42)
    static let cobalt = Color(red: 0.18, green: 0.44, blue: 0.78)
    static let coral = Color(red: 0.84, green: 0.27, blue: 0.24)
    static let cardBackground = Color(uiColor: .secondarySystemGroupedBackground)
    static let groupedBackground = canvas

    static let orbGradient = LinearGradient(
        colors: [
            Color(red: 0.95, green: 0.55, blue: 0.16),
            Color(red: 0.80, green: 0.30, blue: 0.18),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let heroGradient = LinearGradient(
        colors: [
            Color(red: 0.14, green: 0.13, blue: 0.12),
            Color(red: 0.23, green: 0.18, blue: 0.13),
        ],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )
}

/// Renders Scribant's indented Markdown outline (- bullets, 2-space sub-bullets, 1. sequences, **bold**, *italic*).
struct MarkdownOutlineView: View {
    let markdown: String

    private struct Line: Identifiable {
        let id: Int
        let indent: Bool
        let marker: String
        let text: String
    }

    private var lines: [Line] {
        markdown
            .components(separatedBy: .newlines)
            .enumerated()
            .compactMap { idx, raw in
                guard !raw.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
                let indent = raw.hasPrefix("  ") || raw.hasPrefix("\t")
                let trimmed = raw.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") {
                    return Line(id: idx, indent: indent, marker: indent ? "◦" : "•", text: String(trimmed.dropFirst(2)))
                }
                if let range = trimmed.range(of: #"^\d+\.\s+"#, options: .regularExpression) {
                    let num = String(trimmed[range]).trimmingCharacters(in: .whitespaces)
                    return Line(id: idx, indent: indent, marker: num, text: String(trimmed[range.upperBound...]))
                }
                return Line(id: idx, indent: indent, marker: "•", text: trimmed)
            }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(lines) { line in
                HStack(alignment: .top, spacing: 8) {
                    Text(line.marker)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(line.indent ? Color.secondary : MeekerTheme.amber)
                        .frame(minWidth: 14, alignment: .leading)
                    Text((try? AttributedString(markdown: line.text)) ?? AttributedString(line.text))
                        .font(.subheadline)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.leading, line.indent ? 18 : 0)
            }
        }
    }
}

struct PillBadge: View {
    let text: String
    let systemImage: String?
    let color: Color

    init(_ text: String, systemImage: String? = nil, color: Color = MeekerTheme.amber) {
        self.text = text
        self.systemImage = systemImage
        self.color = color
    }

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
            }
            Text(text)
                .font(.caption2.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.14), in: Capsule())
        .foregroundStyle(color)
    }
}

/// Non-intrusive identity continuity banner shown whenever this device is running in an isolated
/// Guest / Anonymous session (or experienced a split-brain OAuth state), offering 1-tap Google
/// Sign-In so conversations, memory, tasks, and white papers sync seamlessly across devices.
struct GuestSyncBanner: View {
    @Bindable var model: MeekerAppModel
    var compactContext: String = "conversations, memory, and tasks"

    private var shouldShow: Bool {
        if model.cloudSettings.hasSplitBrainAuthMismatch { return true }
        return model.cloudReachable
            && model.cloudSettings.isGuestSession
            && !model.dismissedGuestSyncBanner
    }

    var body: some View {
        if shouldShow {
            let mismatch = model.cloudSettings.hasSplitBrainAuthMismatch
            HStack(spacing: 8) {
                Image(systemName: mismatch ? "exclamationmark.triangle" : "person")
                Text(mismatch ? "Reconnect to sync this account" : "Sign in to sync across devices")
                    .font(.footnote)
                Spacer(minLength: 0)
                if model.isSigningInWithGoogle {
                    ProgressView().controlSize(.small)
                } else {
                    Button(mismatch ? "Reconnect" : "Sign in") { Task { await model.signInWithGoogle() } }
                        .font(.footnote.weight(.semibold))
                        .fixedSize()
                        .frame(minHeight: 44)
                }
                if !mismatch {
                    Button {
                        model.dismissedGuestSyncBanner = true
                    } label: {
                        Image(systemName: "xmark").foregroundStyle(.secondary)
                            .frame(width: 36, height: 44).contentShape(Rectangle())
                    }
                    .accessibilityLabel("Dismiss sign-in prompt")
                }
            }
            .padding(.leading, 14).padding(.trailing, 4)
            .background(MeekerTheme.field, in: RoundedRectangle(cornerRadius: 16))
        }
    }
}

/// The account control is also the entrance to Settings when no Google account is connected.
struct AccountAvatar: View {
    let model: MeekerAppModel
    let size: CGFloat

    private var initials: String {
        let name = model.cloudSettings.userDisplayName ?? model.cloudSettings.userEmail ?? ""
        return name.split(separator: " ").prefix(2).compactMap(\.first).map(String.init).joined().uppercased()
    }

    var body: some View {
        AsyncImage(url: model.accountPictureURL) { phase in
            if let image = phase.image {
                image.resizable().scaledToFill()
            } else if model.cloudSettings.isGoogleConnected && !initials.isEmpty {
                Text(initials).font(.system(size: size * 0.37, weight: .semibold))
                    .foregroundStyle(MeekerTheme.amber)
                    .frame(width: size, height: size)
                    .background(MeekerTheme.amber.opacity(0.12))
            } else {
                Image(systemName: "person.crop.circle").resizable().scaledToFit()
                    .fontWeight(.light).foregroundStyle(.primary)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .accessibilityHidden(true)
    }
}

struct VoiceOrb: View {
    let diameter: CGFloat
    var level: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @Environment(\.scenePhase) private var scenePhase
    @State private var origin = Date()
    @State private var visible = false

    var body: some View {
        let side = diameter * 1.10
        let animated = visible && !reduceMotion && diameter > 48 && scenePhase == .active
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !animated)) { tick in
            let elapsed = tick.date.timeIntervalSince(origin)
            Image("VoiceOrb")
                .resizable()
                .scaledToFit()
                .frame(width: side, height: side)
                .distortionEffect(
                    ShaderLibrary.meekerCurrent(.float(Float(side)), .float(Float(elapsed)),
                        .float(Float(min(1, max(0, level))))),
                    maxSampleOffset: CGSize(width: side, height: side),
                    isEnabled: animated
                )
                .animation(.smooth(duration: 0.16), value: level)
        }
        .shadow(color: MeekerTheme.amber.opacity(0.19), radius: diameter * 0.07, y: diameter * 0.08)
        .accessibilityHidden(true)
        .onAppear { visible = true }
        .onDisappear { visible = false }
    }
}

// MARK: - Native text paste

extension View {
    /// Keep the system paste control next to the active input, including with a hardware keyboard.
    func meekerPaste() -> some View {
        modifier(EditingPasteControl())
    }
}

private struct EditingPasteControl: ViewModifier {
    @FocusState private var editing: Bool

    func body(content: Content) -> some View {
        HStack(spacing: 4) {
            content.focused($editing)
            if editing {
                PasteButton(payloadType: String.self) { strings in
                    let text = strings.joined(separator: "\n")
                    // Universal Clipboard may finish loading after focus moved.
                    guard editing, !text.isEmpty else { return }
                    UIApplication.shared.sendAction(#selector(UITextField.meekerInsertPaste(_:)),
                                                    to: nil, from: text as NSString, for: nil)
                }
                .labelStyle(.iconOnly)
                .buttonBorderShape(.circle)
                .accessibilityIdentifier("editing.paste")
            }
        }
    }
}

// Route the user-authorized text through the active editor so UIKit handles
// insertion at the cursor, selected text replacement, bindings and undo.
private extension UITextField {
    @objc func meekerInsertPaste(_ text: NSString) { insertText(text as String) }
}

private extension UITextView {
    @objc func meekerInsertPaste(_ text: NSString) { insertText(text as String) }
}
