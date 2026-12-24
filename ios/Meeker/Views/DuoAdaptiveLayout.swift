import MeekerCore
import SwiftUI
import UIKit

// MARK: - iPhone Duo Hinge Posture Monitoring (iOS 27.1+ UIHingeInteraction)

/// Normalized foldable hinge posture exposed to SwiftUI views.
/// Drives ergonomic tabletop/half-folded adaptations without hardcoding device models or pixel widths.
enum DuoHingePosture: Equatable, Sendable {
    case unavailable
    case closed
    case partiallyOpen
    case fullyOpen
}

@MainActor
@Observable
final class DuoHingeState {
    var posture: DuoHingePosture = .unavailable
    var angleRadians: Double?

    var isTabletopPose: Bool {
        posture == .partiallyOpen
    }
}

private struct DuoHingeEnvironmentKey: EnvironmentKey {
    static let defaultValue: DuoHingePosture = .unavailable
}

extension EnvironmentValues {
    var duoHingePosture: DuoHingePosture {
        get { self[DuoHingeEnvironmentKey.self] }
        set { self[DuoHingeEnvironmentKey.self] = newValue }
    }
}

/// Zero-footprint UIKit bridge that attaches `UIHingeInteraction` on iOS 27.1+ to observe live hinge posture.
struct DuoHingeObserverModifier: ViewModifier {
    @State private var hingeState = DuoHingeState()

    func body(content: Content) -> some View {
        content
            .environment(\.duoHingePosture, hingeState.posture)
            .background(
                DuoHingeProbeRepresentable(state: hingeState)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            )
    }
}

extension View {
    func observeDuoHingePosture() -> some View {
        modifier(DuoHingeObserverModifier())
    }
}

private struct DuoHingeProbeRepresentable: UIViewRepresentable {
    let state: DuoHingeState

    func makeUIView(context: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false

        #if compiler(>=6.4) && !targetEnvironment(macCatalyst)
        if #available(iOS 27.1, *) {
            let interaction = UIHingeInteraction { [weak state] _, update in
                let angle = update.hinge.map { Double($0.angle) }
                let posture: DuoHingePosture = {
                    guard let hinge = update.hinge else { return .unavailable }
                    switch hinge.status {
                    case .closed: return .closed
                    case .partiallyOpen: return .partiallyOpen
                    case .fullyOpen: return .fullyOpen
                    case .unknown: return .unavailable
                    @unknown default: return .unavailable
                    }
                }()
                let apply: @MainActor () -> Void = {
                    guard let state else { return }
                    state.angleRadians = angle
                    state.posture = posture
                }
                if Thread.isMainThread {
                    MainActor.assumeIsolated { apply() }
                } else {
                    Task { @MainActor in apply() }
                }
            }
            view.addInteraction(interaction)
        }
        #endif
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {}
}

// MARK: - Native Adaptive Duo Split Container (iOS 27.1+ ArrangementView + iOS 18–26 Fallback)

private struct _DuoPaneHost<Content: View>: View {
    let build: () -> Content
    var body: some View { build() }
}

/// Renders a two-pane adaptive layout tailored for unfolded iPhone Duo landscape (and wide iPad canvases)
/// while keeping a clean single-column stacked layout on compact cover screens and tall portrait layouts.
///
/// - **Unfolded Landscape / Wide (`width >= minSplitWidth` and compact height, or `width >= 760`):**
///   Side-by-side two-pane layout with a crease-safe center gutter so controls and content never straddle
///   the physical fold, while guaranteeing both primary and secondary panes are ALWAYS visible.
/// - **Half-Folded Tabletop Pose (`UIHinge.Status.partiallyOpen` in landscape):**
///   When `supportsTabletopFlip` is enabled, elevates the secondary content pane (transcript/actions) to
///   the upper half and places the primary control pane (orb/signal/buttons) on the lower half.
/// - **Compact / Tall Portrait:** Renders the single-column `compact` layout cleanly.
struct DuoSplitContainer<Primary: View, Secondary: View, Compact: View>: View {
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.duoHingePosture) private var hingePosture

    let primaryRatio: CGFloat
    let minSplitWidth: CGFloat
    let supportsTabletopFlip: Bool
    let spacing: CGFloat
    @ViewBuilder let primary: () -> Primary
    @ViewBuilder let secondary: () -> Secondary
    @ViewBuilder let compact: () -> Compact

    init(
        primaryRatio: CGFloat = 0.43,
        minSplitWidth: CGFloat = 680,
        supportsTabletopFlip: Bool = false,
        spacing: CGFloat = 20,
        @ViewBuilder primary: @escaping () -> Primary,
        @ViewBuilder secondary: @escaping () -> Secondary,
        @ViewBuilder compact: @escaping () -> Compact
    ) {
        self.primaryRatio = primaryRatio
        self.minSplitWidth = minSplitWidth
        self.supportsTabletopFlip = supportsTabletopFlip
        self.spacing = spacing
        self.primary = primary
        self.secondary = secondary
        self.compact = compact
    }

    var body: some View {
        GeometryReader { geo in
            // The keyboard can make a portrait Duo or iPad mini wider than the
            // remaining content height. Switching branches would drop the active editor.
            let useSplit = geo.size.width >= 760 ||
                (verticalSizeClass == .compact && geo.size.width >= minSplitWidth)

            if !useSplit {
                _DuoPaneHost(build: compact)
                    .frame(width: geo.size.width, height: geo.size.height)
            } else if supportsTabletopFlip && hingePosture == .partiallyOpen && geo.size.width > geo.size.height {
                // Ergonomic half-folded tabletop pose: visual content (transcript/actions) on upper half,
                // tactile studio controls (orb/signal/buttons) on lower half separated by a crease-safe gutter.
                tabletopSplit(size: geo.size)
            } else {
                sideBySideSplit(size: geo.size)
            }
        }
    }

    private func sideBySideSplit(size: CGSize) -> some View {
        let clampedRatio = min(0.48, max(0.35, primaryRatio))
        let leftWidth = max(290, floor((size.width - spacing) * clampedRatio))
        return HStack(alignment: .top, spacing: spacing) {
            _DuoPaneHost(build: primary)
                .frame(width: leftWidth, height: size.height)
            _DuoPaneHost(build: secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: size.width, height: size.height)
    }

    private func tabletopSplit(size: CGSize) -> some View {
        let lowerHeight = max(230, floor((size.height - spacing) * 0.46))
        return VStack(spacing: spacing) {
            _DuoPaneHost(build: secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            _DuoPaneHost(build: primary)
                .frame(maxWidth: .infinity)
                .frame(height: lowerHeight)
        }
        .frame(width: size.width, height: size.height)
    }
}

// MARK: - Studio Audio Signal Meter (iPhone Duo Side-by-Side Audio Pane)

/// Hardware-inspired live stereo-mirrored audio signal meter + dB readout rendered in the wide Capture Studio pane.
/// Displays a calm amber baseline when standby and responds smoothly to live PCM waveform buffers when recording.
struct DuoAudioSignalMeter: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let isRecording: Bool
    let isBusyTranscribing: Bool
    let audioLevel: Double
    let waveformSamples: [Double]
    let sampleRateHz: Int
    let receivedBuffers: Int
    let recordingStartDate: Date?

    private var dbEstimate: Int {
        guard isRecording else { return -60 }
        let clamped = max(0.001, min(1.0, audioLevel))
        return max(-60, min(0, Int((20.0 * log10(clamped)).rounded())))
    }

    private var normalizedBars: [CGFloat] {
        let count = 28
        if isRecording && !waveformSamples.isEmpty {
            return (0..<count).map { idx in
                let mirrorIdx = idx < count / 2 ? idx : (count - 1 - idx)
                let srcIdx = (mirrorIdx * waveformSamples.count) / max(1, count / 2)
                let sample = waveformSamples[min(srcIdx, waveformSamples.count - 1)]
                let shaped = max(0.10, min(1.0, CGFloat(sample) * 1.15))
                return shaped
            }
        }
        // Subtle symmetrical studio standby profile
        return (0..<count).map { idx in
            let dist = abs(Double(idx) - Double(count - 1) / 2.0) / Double(count / 2)
            return CGFloat(max(0.10, 0.28 * (1.0 - dist * 0.72)))
        }
    }

    var body: some View {
        VStack(spacing: 10) {
            HStack(spacing: 8) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(isRecording ? MeekerTheme.coral : isBusyTranscribing ? MeekerTheme.amber : MeekerTheme.sage.opacity(0.7))
                        .frame(width: 7, height: 7)
                    Text(isRecording ? "LIVE SIGNAL" : isBusyTranscribing ? "TRANSCRIBING" : "AUDIO MONITOR")
                        .font(.caption2.weight(.bold))
                        .tracking(1.0)
                        .foregroundStyle(isRecording ? MeekerTheme.coral : .secondary)
                }

                Spacer()

                if isRecording, let start = recordingStartDate {
                    TimelineView(.periodic(from: start, by: 1)) { ctx in
                        let elapsed = max(0, Int(ctx.date.timeIntervalSince(start)))
                        let label = MediaDurationFormatter.clockString(wholeSeconds: elapsed)
                        Text(label)
                            .font(.caption.monospacedDigit().weight(.bold))
                            .numericTransition(value: label, reduceMotion: reduceMotion)
                            .foregroundStyle(MeekerTheme.coral)
                    }
                } else {
                    Text("\(max(16, sampleRateHz / 1000)) kHz · Mono")
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(.tertiary)
                }
            }

            HStack(alignment: .center, spacing: 3.5) {
                ForEach(Array(normalizedBars.enumerated()), id: \.offset) { idx, amp in
                    let isHot = isRecording && amp > 0.76
                    let barColor: Color = isRecording
                        ? (isHot ? MeekerTheme.coral : MeekerTheme.amber)
                        : (isBusyTranscribing ? MeekerTheme.amber.opacity(0.55) : Color.primary.opacity(0.14))
                    Capsule()
                        .fill(barColor)
                        .frame(maxWidth: .infinity)
                        .frame(height: max(5, amp * 54))
                        .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: amp)
                }
            }
            .frame(height: 58)
            .accessibilityHidden(true)

            HStack(spacing: 10) {
                Label(
                    isRecording ? "\(dbEstimate) dBFS" : "Standby",
                    systemImage: isRecording ? "waveform" : "mic.badge.plus"
                )
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(isRecording ? MeekerTheme.amber : .secondary)

                Spacer()

                if isRecording && receivedBuffers > 0 {
                    Text("\(max(16, sampleRateHz / 1000))kHz · \(receivedBuffers) frames")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.secondary)
                } else {
                    Text("On-Device + Gemini Cloud STT")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .padding(14)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(isRecording ? MeekerTheme.amber.opacity(0.35) : Color.primary.opacity(0.06), lineWidth: 1)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isRecording ? "Live audio signal meter, \(dbEstimate) decibels" : "Audio monitor on standby")
    }
}
