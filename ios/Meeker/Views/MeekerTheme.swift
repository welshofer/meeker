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

enum MeekerTheme {
    static let amber = Color(red: 0.85, green: 0.47, blue: 0.08)
    static let slidesGold = Color(red: 0.85, green: 0.56, blue: 0.04)
    static let sheetsGreen = Color(red: 0.09, green: 0.54, blue: 0.30)
    static let warmGold = Color(red: 0.96, green: 0.68, blue: 0.25)
    static let sage = Color(red: 0.16, green: 0.56, blue: 0.42)
    static let cobalt = Color(red: 0.18, green: 0.44, blue: 0.78)
    static let coral = Color(red: 0.84, green: 0.27, blue: 0.24)
    static let cardBackground = Color(uiColor: .secondarySystemGroupedBackground)
    static let groupedBackground = Color(uiColor: .systemGroupedBackground)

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
            let isMismatch = model.cloudSettings.hasSplitBrainAuthMismatch
            let accent = isMismatch ? MeekerTheme.coral : MeekerTheme.amber
            HStack(alignment: .center, spacing: 12) {
                Image(systemName: isMismatch ? "exclamationmark.triangle.fill" : "person.crop.circle.badge.plus")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(accent)

                VStack(alignment: .leading, spacing: 2) {
                    Text(isMismatch ? "Reconnect to Sync Cloud Account" : "Guest Session · This Device Only")
                        .font(.subheadline.weight(.semibold))
                    Text(
                        isMismatch
                            ? "Re-sign in with Google so this device shares your cloud memory and tasks."
                            : "Sign in with Google to sync your \(compactContext) across all your devices."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                Button {
                    Task { await model.signInWithGoogle() }
                } label: {
                    if model.isSigningInWithGoogle {
                        ProgressView()
                            .controlSize(.small)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                    } else {
                        Text(isMismatch ? "Reconnect" : "Sign In")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
                .disabled(model.isSigningInWithGoogle)

                if !isMismatch {
                    Button {
                        withAnimation(.snappy) {
                            model.dismissedGuestSyncBanner = true
                        }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.secondary)
                            .padding(6)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Dismiss sign-in prompt")
                }
            }
            .padding(12)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(MeekerTheme.cardBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(accent.opacity(0.28), lineWidth: 1)
                    )
            )
        }
    }
}
