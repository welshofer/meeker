import Combine
import MeekerCore
import SwiftUI
import UIKit

@MainActor
enum MeekerHaptics {
    static var isEnabled: Bool = true

    static func recordingStarted() {
        guard isEnabled else {
            AppleHapticsEngine.shared.stopEngine()
            return
        }
        guard !AppleHapticsEngine.shared.play(.voiceStart) else { return }
        let gen = UIImpactFeedbackGenerator(style: .medium)
        gen.prepare()
        gen.impactOccurred()
    }

    static func recordingStopped() {
        guard isEnabled else {
            AppleHapticsEngine.shared.stopEngine()
            return
        }
        guard !AppleHapticsEngine.shared.play(.voiceStop) else { return }
        let gen = UIImpactFeedbackGenerator(style: .soft)
        gen.prepare()
        gen.impactOccurred()
    }

    static func actionApproved() {
        guard isEnabled else {
            AppleHapticsEngine.shared.stopEngine()
            return
        }
        guard !AppleHapticsEngine.shared.play(.actionApproved) else { return }
        let gen = UINotificationFeedbackGenerator()
        gen.prepare()
        gen.notificationOccurred(.success)
    }

    static func focusCompleted() {
        guard isEnabled else {
            AppleHapticsEngine.shared.stopEngine()
            return
        }
        guard !AppleHapticsEngine.shared.play(.focusComplete) else { return }
        let gen = UINotificationFeedbackGenerator()
        gen.prepare()
        gen.notificationOccurred(.success)
    }

    static func scheduleConflict() {
        guard isEnabled else {
            AppleHapticsEngine.shared.stopEngine()
            return
        }
        guard !AppleHapticsEngine.shared.play(.scheduleConflict) else { return }
        let gen = UINotificationFeedbackGenerator()
        gen.prepare()
        gen.notificationOccurred(.warning)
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

extension WorkspaceAccent {
    func color(for traits: UITraitCollection) -> UIColor {
        let rgb = components(dark: traits.userInterfaceStyle == .dark,
                             increasedContrast: traits.accessibilityContrast == .high)
        return UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
    }

    var swatch: Color {
        Color(uiColor: UIColor { traits in self.color(for: traits) })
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

enum MeekerPlatform {
    /// True when this iOS/iPadOS binary runs natively on macOS ("Designed for iPad" or Mac Catalyst).
    static let isMac: Bool = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--simulate-mac") {
            return true
        }
        #endif
        return ProcessInfo.processInfo.isiOSAppOnMac || ProcessInfo.processInfo.isMacCatalystApp
    }()

    static var settingsAppName: String { ApplePlatformCopy.settingsAppName(isMac: isMac) }
    static var openSettingsTitle: String { ApplePlatformCopy.openSettingsTitle(isMac: isMac) }
    static var openSettingsHint: String { ApplePlatformCopy.openSettingsHint(isMac: isMac) }
}

extension View {
    /// Expands an interactive control's hit area to at least Apple's 44×44 pt HIG floor
    /// without altering the inner compact visual pill or glyph styling.
    func higTouchTarget(
        minWidth: CGFloat? = CGFloat(AppleHIGMetrics.minimumTouchTargetPt),
        minHeight: CGFloat = CGFloat(AppleHIGMetrics.minimumTouchTargetPt),
        alignment: Alignment = .center
    ) -> some View {
        let resolvedW = minWidth.map { CGFloat(AppleHIGMetrics.resolvedTargetDimension(Double($0))) }
        let resolvedH = CGFloat(AppleHIGMetrics.resolvedTargetDimension(Double(minHeight)))
        return frame(minWidth: resolvedW, minHeight: resolvedH, alignment: alignment)
            .contentShape(Rectangle())
    }

    /// Applies Apple's smooth `.numericText` content transition paired with an active
    /// Reduce-Motion-gated animation transaction keyed to `value` so live counters actually roll.
    func numericTransition<V: Equatable>(
        value: V,
        reduceMotion: Bool,
        countsDown: Bool = false
    ) -> some View {
        contentTransition(reduceMotion ? .identity : .numericText(countsDown: countsDown))
            .animation(reduceMotion ? nil : .snappy(duration: 0.24), value: value)
    }

    /// Presents a Project workspace filling the full parent window on macOS,
    /// and a page-sized sheet on iPadOS / standard modal sheet on iPhone.
    @ViewBuilder
    func projectWorkspacePresentation<Item: Identifiable, Content: View>(
        item: Binding<Item?>,
        onDismiss: (() -> Void)? = nil,
        @ViewBuilder content: @escaping (Item) -> Content
    ) -> some View {
        if MeekerPlatform.isMac {
            fullScreenCover(item: item, onDismiss: onDismiss) { value in
                content(value)
                    .modifier(WorkspaceStyle())
            }
        } else {
            sheet(item: item, onDismiss: onDismiss) { value in
                content(value)
                    .modifier(WorkspaceStyle())
                    .presentationSizing(.page)
            }
        }
    }

    /// Gives secondary modal sheets launched from a Project generous page sizing on macOS
    /// instead of tiny default form-sheet bounds.
    @ViewBuilder
    func macSpaciousSheetSizing() -> some View {
        if MeekerPlatform.isMac {
            presentationSizing(.page)
        } else {
            self
        }
    }
}

/// Reusable wrapping flow layout backed by `MeekerCore.WrappingRowLayoutPolicy` so metadata chip
/// rows wrap cleanly on compact iPhones and Accessibility Dynamic Type sizes without horizontal clipping.
struct MeekerFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 6
    var verticalSpacing: CGFloat = 6

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard !subviews.isEmpty else { return .zero }
        let childProposal = ProposedViewSize(width: proposal.width, height: nil)
        let sizes = subviews.map { subview -> WrappingRowLayoutPolicy.ItemSize in
            let measured = subview.sizeThatFits(childProposal)
            return WrappingRowLayoutPolicy.ItemSize(
                width: Double(measured.width),
                height: Double(measured.height)
            )
        }
        let maxWidth = proposal.width.map { Double($0) } ?? .infinity
        let solved = WrappingRowLayoutPolicy.layout(
            itemSizes: sizes,
            maxWidth: maxWidth,
            horizontalSpacing: Double(horizontalSpacing),
            verticalSpacing: Double(verticalSpacing)
        )
        return CGSize(width: CGFloat(solved.totalWidth), height: CGFloat(solved.totalHeight))
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard !subviews.isEmpty else { return }
        let childProposal = ProposedViewSize(width: bounds.width, height: nil)
        let sizes = subviews.map { subview -> WrappingRowLayoutPolicy.ItemSize in
            let measured = subview.sizeThatFits(childProposal)
            return WrappingRowLayoutPolicy.ItemSize(
                width: Double(measured.width),
                height: Double(measured.height)
            )
        }
        let solved = WrappingRowLayoutPolicy.layout(
            itemSizes: sizes,
            maxWidth: Double(bounds.width),
            horizontalSpacing: Double(horizontalSpacing),
            verticalSpacing: Double(verticalSpacing)
        )
        for (subview, placement) in zip(subviews, solved.placements) {
            subview.place(
                at: CGPoint(
                    x: bounds.minX + CGFloat(placement.x),
                    y: bounds.minY + CGFloat(placement.y)
                ),
                anchor: .topLeading,
                proposal: ProposedViewSize(
                    width: CGFloat(placement.width),
                    height: CGFloat(placement.height)
                )
            )
        }
    }
}

/// Render adjacent controls together, keeping their shapes separate at rest.
struct ComposerControls: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: 6) { content }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

struct ComposerSurface: ViewModifier {
    let isFocused: Bool
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.colorSchemeContrast) private var contrast

    private var solid: Bool { opaque || contrast == .increased }
    private let shape = RoundedRectangle(cornerRadius: 25, style: .continuous)

    func body(content: Content) -> some View {
        // Keep the field in the same structural position when an accessibility
        // setting changes. Only the background, glass and stroke need to vary.
        surface(content)
            .overlay {
                shape.strokeBorder(
                    isFocused ? MeekerTheme.amber.opacity(solid ? 1 : 0.6) : Color.primary.opacity(solid ? 0.5 : 0),
                    lineWidth: isFocused && solid ? 2 : 1
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }

    @ViewBuilder private func surface(_ content: Content) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            content
                .background {
                    if solid { shape.fill(Color(uiColor: .secondarySystemBackground)) }
                }
                .glassEffect(solid ? .identity : .regular, in: shape)
        } else {
            material(content)
        }
        #else
        material(content)
        #endif
    }

    private func material(_ content: Content) -> some View {
        content.background {
            if solid {
                shape.fill(Color(uiColor: .secondarySystemBackground))
            } else {
                shape.fill(.regularMaterial)
            }
        }
    }
}

struct CaptureActionSurface: ViewModifier {
    @Environment(\.workspaceAccent) private var accent
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var enabled

    func body(content: Content) -> some View {
        let icon = content.foregroundStyle(MeekerTheme.onAccent)
        #if compiler(>=6.2)
        if #available(iOS 26, *) {
            let solid = opaque || contrast == .increased
            icon
                .background { if solid { Circle().fill(accent.swatch) } }
                .glassEffect(solid ? .identity : .regular.tint(accent.swatch).interactive(enabled && !reduceMotion),
                             in: Circle())
        } else {
            icon.background(accent.swatch, in: Circle())
        }
        #else
        icon.background(accent.swatch, in: Circle())
        #endif
    }
}

extension WorkspaceSemanticColor {
    func color(for traits: UITraitCollection) -> UIColor {
        let rgb = components(
            dark: traits.userInterfaceStyle == .dark,
            increasedContrast: traits.accessibilityContrast == .high
        )
        return UIColor(red: rgb.red, green: rgb.green, blue: rgb.blue, alpha: 1)
    }

    var swatch: Color {
        Color(uiColor: UIColor { traits in self.color(for: traits) })
    }
}

enum MeekerTheme {
    static let amber = Color(uiColor: UIColor { traits in
        traits[AccentTrait.self].color(for: traits)
    })
    static let onAccent = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .black : .white
    })
    static let canvas = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .systemBackground : UIColor(red: 1, green: 0.993, blue: 0.986, alpha: 1)
    })
    static let field = Color.primary.opacity(0.055)
    static let slidesGold = WorkspaceSemanticColor.slidesGold.swatch
    static let sheetsGreen = WorkspaceSemanticColor.sheetsGreen.swatch
    static let warmGold = Color(red: 0.96, green: 0.68, blue: 0.25)
    static let sage = WorkspaceSemanticColor.sage.swatch
    static let cobalt = WorkspaceSemanticColor.cobalt.swatch
    static let coral = WorkspaceSemanticColor.coral.swatch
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

/// Renders Scribant's indented Markdown outline (headings, - bullets, 2-space sub-bullets,
/// 1. sequences, **bold**, *italic*, inline `$...$` MathML, and multi-line `$$...$$` display MathML).
/// Uses a single offline MathML WebView whenever renderable math is present so complex math notes
/// render instantaneously without spawning per-line WebViews.
struct MarkdownOutlineView: View {
    let markdown: String

    @Environment(\.colorScheme) private var colorScheme
    @State private var measuredHeight: CGFloat

    init(markdown: String) {
        self.markdown = markdown
        _measuredHeight = State(initialValue: CGFloat(MathMLRenderer.estimatedProseHeight(for: markdown, widthPt: 320, fontSizePt: 15)))
    }

    private var blocks: [(id: Int, block: MathMarkdownBlock)] {
        MathMLRenderer.parseMarkdownBlocks(markdown).enumerated().map { (id: $0.offset, block: $0.element) }
    }

    var body: some View {
        if MathMLRenderer.containsRenderableMath(markdown) {
            MathDocumentWebView(
                html: MathMLRenderer.buildMarkdownOutlineHTML(
                    markdown,
                    isDark: colorScheme == .dark,
                    fontSizePt: 15,
                    pagePaddingPx: 0
                ),
                scrollable: false,
                measuredHeight: $measuredHeight
            )
            .frame(height: measuredHeight)
            .accessibilityElement(children: .ignore)
            .accessibilityIdentifier("live.math.prose")
            .accessibilityLabel(MathMLRenderer.prettyPlainText(for: markdown))
        } else {
            VStack(alignment: .leading, spacing: 7) {
                ForEach(blocks, id: \.id) { item in
                    switch item.block {
                    case .heading(let level, let text):
                        let headingFont: Font = switch level {
                        case 1: .title3.weight(.bold)
                        case 2: .headline
                        case 3: .subheadline.weight(.semibold)
                        case 4: .footnote.weight(.semibold)
                        default: .caption.weight(.semibold)
                        }
                        Text(Self.inlineAttributed(text))
                            .font(headingFont)
                            .foregroundStyle(level >= 5 ? .secondary : .primary)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.top, item.id == 0 ? 0 : (level <= 2 ? 6 : 4))

                    case .displayMath(let latex):
                        MathDisplayBlockView(latex: latex, fontSizePt: 18)
                            .padding(.vertical, 2)

                    case .listItem(let indent, let marker, let text):
                        HStack(alignment: .top, spacing: 8) {
                            Text(marker)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(indent ? Color.secondary : MeekerTheme.amber)
                                .frame(minWidth: 16, alignment: .leading)
                                .padding(.top, 1)
                            Text(Self.inlineAttributed(text))
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.leading, indent ? 18 : 0)

                    case .paragraph(let text):
                        Text(Self.inlineAttributed(text))
                            .font(.subheadline)
                            .foregroundStyle(.primary)
                            .fixedSize(horizontal: false, vertical: true)

                    case .table(let headers, let alignments, let rows):
                        tableView(headers: headers, alignments: alignments, rows: rows)

                    case .codeBlock(let language, let code):
                        VStack(alignment: .leading, spacing: 4) {
                            if let language, !language.isEmpty {
                                Text(language.uppercased())
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                            }
                            ScrollView(.horizontal, showsIndicators: false) {
                                Text(code)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.primary)
                                    .fixedSize(horizontal: true, vertical: true)
                                    .textSelection(.enabled)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(Color.primary.opacity(0.10), lineWidth: 1)
                        )

                    case .blockquote(let lines):
                        let paragraphs = Self.blockquoteParagraphs(lines)
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in
                                Text(Self.inlineAttributed(paragraph))
                                    .font(.subheadline)
                                    .foregroundStyle(.primary.opacity(0.88))
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 8)
                        .padding(.leading, 14)
                        .padding(.trailing, 12)
                        .background(MeekerTheme.amber.opacity(0.08))
                        .overlay(alignment: .leading) {
                            Rectangle()
                                .fill(MeekerTheme.amber)
                                .frame(width: 3.5)
                        }
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    case .horizontalRule:
                        Divider()
                            .padding(.vertical, 4)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func tableView(
        headers: [String],
        alignments: [MathMarkdownBlock.TableAlignment],
        rows: [[String]]
    ) -> some View {
        if !headers.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                    GridRow {
                        ForEach(Array(headers.enumerated()), id: \.offset) { colIdx, header in
                            let colAlign = colIdx < alignments.count ? alignments[colIdx] : .left
                            Text(Self.inlineAttributed(header))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.primary)
                                .multilineTextAlignment(Self.textAlignment(colAlign))
                                .fixedSize(horizontal: false, vertical: true)
                                .frame(maxWidth: .infinity, alignment: Self.frameAlignment(colAlign))
                                .padding(.vertical, 7)
                                .padding(.horizontal, 10)
                        }
                    }
                    .background(MeekerTheme.amber.opacity(0.14))

                    ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                        Divider()
                            .gridCellUnsizedAxes(.horizontal)
                        GridRow {
                            ForEach(0..<headers.count, id: \.self) { colIdx in
                                let cell = colIdx < row.count ? row[colIdx] : ""
                                let colAlign = colIdx < alignments.count ? alignments[colIdx] : .left
                                Text(Self.inlineAttributed(cell))
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .multilineTextAlignment(Self.textAlignment(colAlign))
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: Self.frameAlignment(colAlign))
                                    .padding(.vertical, 6)
                                    .padding(.horizontal, 10)
                            }
                        }
                        .background(rowIdx.isMultiple(of: 2) ? Color.clear : MeekerTheme.amber.opacity(0.05))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                )
            }
        }
    }

    private static func inlineAttributed(_ text: String) -> AttributedString {
        (try? AttributedString(
            markdown: text,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        )) ?? AttributedString(text)
    }

    private static func blockquoteParagraphs(_ lines: [String]) -> [String] {
        var paragraphs: [String] = []
        var current: [String] = []
        for line in lines {
            if line.isEmpty {
                if !current.isEmpty {
                    paragraphs.append(current.joined(separator: "\n"))
                    current = []
                }
            } else {
                current.append(line)
            }
        }
        if !current.isEmpty {
            paragraphs.append(current.joined(separator: "\n"))
        }
        return paragraphs
    }

    private static func textAlignment(_ alignment: MathMarkdownBlock.TableAlignment) -> TextAlignment {
        switch alignment {
        case .left: .leading
        case .center: .center
        case .right: .trailing
        }
    }

    private static func frameAlignment(_ alignment: MathMarkdownBlock.TableAlignment) -> Alignment {
        switch alignment {
        case .left: .leading
        case .center: .center
        case .right: .trailing
        }
    }
}

struct PillBadge: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let text: String
    let systemImage: String?
    let color: Color
    let monospacedDigits: Bool

    init(
        _ text: String,
        systemImage: String? = nil,
        color: Color = MeekerTheme.amber,
        monospacedDigits: Bool = false
    ) {
        self.text = text
        self.systemImage = systemImage
        self.color = color
        self.monospacedDigits = monospacedDigits
    }

    var body: some View {
        HStack(spacing: 4) {
            if let systemImage {
                Image(systemName: systemImage)
                    .font(.caption2.weight(.semibold))
            }
            Text(text)
                .font(monospacedDigits ? .caption2.weight(.semibold).monospacedDigit() : .caption2.weight(.semibold))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(color.opacity(0.14), in: Capsule())
        .overlay {
            if contrast == .increased {
                Capsule().strokeBorder(color.opacity(0.45), lineWidth: 1)
            }
        }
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
                        Image(systemName: "xmark")
                            .foregroundStyle(.secondary)
                            .higTouchTarget()
                    }
                    .buttonStyle(.plain)
                    .hoverEffect(.highlight)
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
    var animated: Bool? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var origin = Date()
    @State private var visible = false
    @State private var lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled

    var body: some View {
        let side = diameter * 1.10
        let wantsAnimation = animated ?? (diameter > 48)
        let pausedForPower = lowPowerMode && level < 0.05
        let isAnimating = visible && !reduceMotion && wantsAnimation && !pausedForPower && scenePhase == .active
        let pad = ceil(side * 0.14)
        ZStack {
            // Static radial halo avoids a 30 FPS offscreen alpha-channel Gaussian shadow pass on the distorted PNG.
            Circle()
                .fill(
                    RadialGradient(
                        colors: [MeekerTheme.amber.opacity(0.24), MeekerTheme.amber.opacity(0.0)],
                        center: .center,
                        startRadius: diameter * 0.28,
                        endRadius: diameter * 0.62
                    )
                )
                .frame(width: diameter * 1.24, height: diameter * 1.24)
                .offset(y: diameter * 0.08)

            TimelineView(.animation(minimumInterval: 1 / 30, paused: !isAnimating)) { tick in
                let elapsed = max(0, tick.date.timeIntervalSince(origin)).truncatingRemainder(dividingBy: 3600)
                Image("VoiceOrb")
                    .resizable()
                    .scaledToFit()
                    .frame(width: side, height: side)
                    .distortionEffect(
                        ShaderLibrary.meekerCurrent(.float(Float(side)), .float(Float(elapsed)),
                            .float(Float(min(1, max(0, level))))),
                        maxSampleOffset: CGSize(width: pad, height: pad),
                        isEnabled: isAnimating
                    )
            }
        }
        .accessibilityHidden(true)
        .onAppear {
            visible = true
            lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
        .onDisappear { visible = false }
        .onReceive(
            NotificationCenter.default.publisher(for: .NSProcessInfoPowerStateDidChange)
                .receive(on: DispatchQueue.main)
        ) { _ in
            lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        }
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
                .foregroundStyle(MeekerTheme.onAccent)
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
