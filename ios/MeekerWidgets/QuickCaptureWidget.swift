import AppIntents
import MeekerCore
import SwiftUI
import WidgetKit

/// Fast-Capture & Autonomy Strip Widget (Small & Medium).
/// Launches voice capture, text dump, or memory recall in 1 tap, plus toggles Autonomy Mode inline.
struct QuickCaptureWidget: Widget {
    let kind: String = "MeekerQuickCaptureWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MeekerTimelineProvider()) { entry in
            QuickCaptureWidgetView(entry: entry)
                .containerBackground(WidgetPalette.darkSurface, for: .widget)
        }
        .configurationDisplayName("Quick Brain Dump")
        .description("1-tap voice capture, memory search, and interactive Autonomy toggle.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

private struct QuickCaptureWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: MeekerWidgetEntry

    var body: some View {
        if family == .systemSmall {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("MEEKER")
                        .font(.caption2.weight(.heavy))
                        .tracking(1.1)
                        .foregroundStyle(WidgetPalette.amber)
                    Spacer()
                    Button(intent: CycleAutonomyModeIntent()) {
                        Image(systemName: entry.snapshot.autonomyMode.iconName)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.white)
                            .frame(width: 26, height: 26)
                            .background(.white.opacity(0.16), in: Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Switch autonomy mode, currently \(entry.snapshot.autonomyMode.displayName)")
                }

                Spacer()

                Link(destination: URL(string: "meeker://capture?autostart=true")!) {
                    HStack {
                        Image(systemName: "mic.fill")
                        Text("Speak")
                            .font(.subheadline.weight(.bold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(WidgetPalette.amber, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(.white)
                }
                .accessibilityLabel("Start voice brain dump")

                HStack(spacing: 4) {
                    if entry.snapshot.overdueTasksCount > 0 {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 6, height: 6)
                        Text("\(entry.snapshot.overdueTasksCount) overdue · \(entry.snapshot.pendingApprovalsCount) pending")
                    } else {
                        Text("\(entry.snapshot.autonomyMode.displayName) · \(entry.snapshot.pendingApprovalsCount) pending")
                    }
                }
                .font(.caption2)
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(1)
            }
        } else {
            let reviewOrOverdueURL = (entry.snapshot.overdueTasksCount > 0 && entry.snapshot.pendingApprovalsCount == 0)
                ? URL(string: "meeker://today?bucket=tasks")!
                : URL(string: "meeker://today?bucket=review")!

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("MEEKER STUDIO")
                            .font(.caption2.weight(.heavy))
                            .tracking(1.2)
                            .foregroundStyle(WidgetPalette.amber)
                        Text(entry.snapshot.dailyHeadline)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    Spacer()
                    Button(intent: CycleAutonomyModeIntent()) {
                        Label(entry.snapshot.autonomyMode.displayName, systemImage: entry.snapshot.autonomyMode.iconName)
                            .font(.caption2.weight(.bold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(.white.opacity(0.15), in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Switch autonomy mode, currently \(entry.snapshot.autonomyMode.displayName)")
                }

                HStack(spacing: 10) {
                    Link(destination: URL(string: "meeker://capture?autostart=true")!) {
                        VStack(spacing: 5) {
                            Image(systemName: "mic.fill")
                                .font(.title3)
                            Text("Voice Dump")
                                .font(.caption2.weight(.bold))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(WidgetPalette.amber, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(.white)
                    }
                    .accessibilityLabel("Start voice brain dump")

                    Link(destination: URL(string: "meeker://memory")!) {
                        VStack(spacing: 5) {
                            Image(systemName: "brain.head.profile")
                                .font(.title3)
                            Text("Ask Memory")
                                .font(.caption2.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(.white)
                    }
                    .accessibilityLabel("Search Meeker Memory Bank")

                    Link(destination: reviewOrOverdueURL) {
                        VStack(spacing: 5) {
                            HStack(spacing: 3) {
                                Text("\(entry.snapshot.overdueTasksCount > 0 && entry.snapshot.pendingApprovalsCount == 0 ? entry.snapshot.overdueTasksCount : entry.snapshot.pendingApprovalsCount)")
                                    .font(.title3.weight(.bold))
                                if entry.snapshot.overdueTasksCount > 0 {
                                    Circle()
                                        .fill(Color.red)
                                        .frame(width: 7, height: 7)
                                }
                            }
                            Text(entry.snapshot.overdueTasksCount > 0 ? "\(entry.snapshot.overdueTasksCount) Overdue" : "To Review")
                                .font(.caption2.weight(.semibold))
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .foregroundStyle(.white)
                    }
                    .accessibilityLabel("Open Today queue, \(entry.snapshot.pendingApprovalsCount) pending, \(entry.snapshot.overdueTasksCount) overdue")
                }
            }
        }
    }
}
