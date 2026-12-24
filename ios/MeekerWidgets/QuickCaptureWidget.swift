import AppIntents
import MeekerCore
import SwiftUI
import WidgetKit

private struct QuickCaptureWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: QuickCaptureWidgetSnapshot

    static var placeholder: QuickCaptureWidgetEntry {
        QuickCaptureWidgetEntry(date: Date(), snapshot: .placeholder)
    }
}

private struct QuickCaptureTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> QuickCaptureWidgetEntry {
        .placeholder
    }

    func getSnapshot(in context: Context, completion: @escaping (QuickCaptureWidgetEntry) -> Void) {
        if context.isPreview {
            completion(.placeholder)
            return
        }
        let state = SharedStore.shared.seedStarterDataIfNeeded()
        completion(QuickCaptureWidgetEntry(date: Date(), snapshot: QuickCaptureWidgetSnapshot(state: state)))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<QuickCaptureWidgetEntry>) -> Void) {
        let state = SharedStore.shared.seedStarterDataIfNeeded()
        let entry = QuickCaptureWidgetEntry(date: Date(), snapshot: QuickCaptureWidgetSnapshot(state: state))
        // QuickCaptureWidget only displays local autonomy mode and pending suggestion count;
        // both the main app and CycleAutonomyModeIntent explicitly reload widget timelines on change.
        completion(Timeline(entries: [entry], policy: .never))
    }
}

struct QuickCaptureWidget: Widget {
    let kind = "MeekerQuickCaptureWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: QuickCaptureTimelineProvider()) { entry in
            QuickCaptureWidgetView(entry: entry)
                .containerBackground(.fill.tertiary, for: .widget)
        }
        .configurationDisplayName("Quick Capture")
        .description("Speak, ask Memory, change automation or return to a suggestion in its conversation.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct QuickCaptureWidgetView: View {
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.showsWidgetContainerBackground) private var showsBackground
    let entry: QuickCaptureWidgetEntry

    private var surface: WidgetSurfaceProfile {
        WidgetSurfaceProfile(isFullColor: renderingMode == .fullColor, showsBackground: showsBackground)
    }

    private var accentInk: Color { colorScheme == .dark ? .orange : WidgetPalette.amber }

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("Capture").font(.headline).widgetAccentable()
                Spacer()
                Button(intent: CycleAutonomyModeIntent()) {
                    HStack(spacing: 4) {
                        Image(systemName: entry.snapshot.autonomyMode.iconName)
                        if family != .systemSmall { Text(entry.snapshot.autonomyMode.displayName) }
                    }
                    .font(.caption.weight(.medium))
                    .padding(.horizontal, 9)
                    .frame(minHeight: 28)
                    .background(Color.primary.opacity(surface.secondaryFillOpacity), in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Change automation, currently \(entry.snapshot.autonomyMode.displayName)")
            }
            HStack {
                Link(destination: URL(string: "meeker://capture?autostart=true")!) {
                    Label("Speak", systemImage: "waveform")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(
                            WidgetPalette.amber.opacity(surface.primaryFillOpacity),
                            in: RoundedRectangle(cornerRadius: 14)
                        )
                        .overlay {
                            if surface.usesTranslucentAccentFill {
                                RoundedRectangle(cornerRadius: 14)
                                    .strokeBorder(.primary.opacity(0.35), lineWidth: 1)
                            }
                        }
                        .foregroundStyle(surface.usesTranslucentAccentFill ? Color.primary : Color.white)
                        .widgetAccentable()
                }
                if family != .systemSmall {
                    Link(destination: URL(string: "meeker://memory")!) {
                        Label("Ask Memory", systemImage: "bubble.left.and.bubble.right")
                            .font(.caption.weight(.semibold))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.primary.opacity(surface.secondaryFillOpacity), in: RoundedRectangle(cornerRadius: 14))
                    }
                }
            }
            if entry.snapshot.suggestionCount > 0 {
                Link(destination: URL(string: "meeker://capture?bucket=review")!) {
                    HStack(spacing: 4) {
                        Text("\(entry.snapshot.suggestionCount) suggestion\(entry.snapshot.suggestionCount == 1 ? "" : "s") waiting")
                            .lineLimit(1).minimumScaleFactor(0.8)
                            .privacySensitive()
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(accentInk)
                }
                .accessibilityHint("Opens the suggestion in its Capture conversation")
            } else {
                Link(destination: URL(string: "meeker://capture")!) {
                    Label("Type a message", systemImage: "keyboard")
                        .font(.caption.weight(.medium))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .widgetURL(URL(string: "meeker://capture"))
    }
}
