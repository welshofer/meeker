import MeekerCore
import SwiftUI

/// Miniature stylized white-paper page thumbnail visually previewing each ReportStyle's
/// header band, typography weight, chart palette, and layout geometry.
struct ReportStyleThumbnail: View {
    let style: ReportStyle
    var isSelected: Bool = false
    var size: CGSize = CGSize(width: 50, height: 66)

    private var accentColor: Color {
        switch style {
        case .editorial: return Color(red: 0.71, green: 0.33, blue: 0.04)
        case .consulting: return Color(red: 0.06, green: 0.16, blue: 0.26)
        case .academic: return Color(red: 0.12, green: 0.23, blue: 0.37)
        case .technical: return Color(red: 0.11, green: 0.31, blue: 0.85)
        case .minimalist: return Color(red: 0.09, green: 0.09, blue: 0.09)
        case .tufte: return Color(red: 0.65, green: 0.17, blue: 0.17)
        }
    }

    private var softTint: Color {
        switch style {
        case .editorial: return Color(red: 1.0, green: 0.97, blue: 0.91)
        case .consulting: return Color(red: 0.93, green: 0.96, blue: 0.99)
        case .academic: return Color(red: 0.96, green: 0.96, blue: 0.97)
        case .technical: return Color(red: 0.93, green: 0.95, blue: 1.0)
        case .minimalist: return Color(red: 0.95, green: 0.95, blue: 0.95)
        case .tufte: return Color(red: 0.97, green: 0.97, blue: 0.96)
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.white)

            VStack(alignment: style == .academic ? .center : .leading, spacing: 3) {
                headerPreview
                bodyPreview
            }
            .padding(style == .consulting || style == .technical ? 4 : 5)
        }
        .frame(width: size.width, height: size.height)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(
                    isSelected ? accentColor : Color.primary.opacity(0.16),
                    lineWidth: isSelected ? 2 : 0.8
                )
        )
        .shadow(color: Color.black.opacity(isSelected ? 0.14 : 0.07), radius: isSelected ? 4 : 2, y: 1)
    }

    @ViewBuilder
    private var headerPreview: some View {
        switch style {
        case .editorial:
            VStack(alignment: .leading, spacing: 2) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color(red: 0.98, green: 0.75, blue: 0.14))
                    .frame(width: size.width * 0.36, height: 2)
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.white.opacity(0.92))
                    .frame(width: size.width * 0.68, height: 3.5)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.12, green: 0.10, blue: 0.09), Color(red: 0.22, green: 0.18, blue: 0.16)],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                ),
                in: RoundedRectangle(cornerRadius: 3, style: .continuous)
            )

        case .consulting:
            VStack(alignment: .leading, spacing: 2) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color(red: 0.49, green: 0.83, blue: 0.99))
                    .frame(width: size.width * 0.34, height: 1.8)
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.white)
                    .frame(width: size.width * 0.72, height: 3.2)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(accentColor, in: RoundedRectangle(cornerRadius: 2.5, style: .continuous))

        case .academic:
            VStack(spacing: 2) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.black.opacity(0.85))
                    .frame(width: size.width * 0.64, height: 3)
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.gray.opacity(0.55))
                    .frame(width: size.width * 0.44, height: 1.8)
                Rectangle()
                    .fill(Color.black.opacity(0.8))
                    .frame(height: 1)
                    .padding(.top, 1)
            }

        case .technical:
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 2) {
                    Circle().fill(Color(red: 0.38, green: 0.65, blue: 0.98)).frame(width: 2.5, height: 2.5)
                    RoundedRectangle(cornerRadius: 1)
                        .fill(Color.white.opacity(0.9))
                        .frame(width: size.width * 0.54, height: 2.5)
                }
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color(red: 0.58, green: 0.75, blue: 0.99).opacity(0.75))
                    .frame(width: size.width * 0.42, height: 1.8)
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(red: 0.06, green: 0.09, blue: 0.16), in: RoundedRectangle(cornerRadius: 2.5, style: .continuous))

        case .minimalist:
            VStack(alignment: .leading, spacing: 2) {
                RoundedRectangle(cornerRadius: 0.5)
                    .fill(Color.black)
                    .frame(width: size.width * 0.70, height: 4)
                Rectangle()
                    .fill(Color.black)
                    .frame(height: 1.5)
            }

        case .tufte:
            VStack(alignment: .leading, spacing: 1.8) {
                RoundedRectangle(cornerRadius: 0.5)
                    .fill(Color(red: 0.07, green: 0.07, blue: 0.07))
                    .frame(width: size.width * 0.68, height: 2.6)
                RoundedRectangle(cornerRadius: 0.5)
                    .fill(Color.black.opacity(0.35))
                    .frame(width: size.width * 0.52, height: 1.4)
                Rectangle()
                    .fill(Color(red: 0.84, green: 0.83, blue: 0.78))
                    .frame(height: 0.6)
                    .padding(.top, 1)
            }
        }
    }

    @ViewBuilder
    private var bodyPreview: some View {
        switch style {
        case .editorial:
            // Warm hero graphic + abstract bar + mini chart
            RoundedRectangle(cornerRadius: 2.5, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [accentColor.opacity(0.85), Color(red: 0.95, green: 0.62, blue: 0.22).opacity(0.6)],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(height: size.height * 0.18)

            HStack(spacing: 2) {
                Rectangle().fill(accentColor).frame(width: 2)
                VStack(alignment: .leading, spacing: 1.5) {
                    textLine(width: 0.85, opacity: 0.45)
                    textLine(width: 0.65, opacity: 0.35)
                }
            }
            .padding(2.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(softTint, in: RoundedRectangle(cornerRadius: 2))

            miniBarChart(colors: [accentColor, Color(red: 0.15, green: 0.39, blue: 0.92), Color(red: 0.06, green: 0.46, blue: 0.43)])

        case .consulting:
            // 3 KPI tiles + navy table header + crisp bars
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { _ in
                    VStack(spacing: 1.5) {
                        Rectangle().fill(accentColor).frame(height: 1.5)
                        RoundedRectangle(cornerRadius: 1).fill(accentColor.opacity(0.75)).frame(height: 3)
                        RoundedRectangle(cornerRadius: 1).fill(Color.gray.opacity(0.35)).frame(height: 1.5)
                    }
                    .padding(2)
                    .background(softTint, in: RoundedRectangle(cornerRadius: 2))
                }
            }
            miniBarChart(colors: [accentColor, Color(red: 0.01, green: 0.52, blue: 0.78), accentColor.opacity(0.65)])
            VStack(spacing: 1.5) {
                Rectangle().fill(accentColor).frame(height: 3)
                textLine(width: 0.92, opacity: 0.25)
                textLine(width: 0.80, opacity: 0.25)
            }

        case .academic:
            // Formal centered abstract box + two-column feel + figure box
            VStack(spacing: 1.5) {
                textLine(width: 0.82, opacity: 0.42)
                textLine(width: 0.74, opacity: 0.35)
            }
            .padding(3)
            .frame(maxWidth: .infinity)
            .background(softTint)
            .overlay(Rectangle().stroke(Color.gray.opacity(0.35), lineWidth: 0.5))

            HStack(alignment: .top, spacing: 3) {
                VStack(alignment: .leading, spacing: 2) {
                    textLine(width: 1.0, opacity: 0.45)
                    textLine(width: 0.9, opacity: 0.35)
                    textLine(width: 0.95, opacity: 0.35)
                    textLine(width: 0.7, opacity: 0.35)
                }
                VStack(alignment: .leading, spacing: 2) {
                    RoundedRectangle(cornerRadius: 1.5)
                        .stroke(accentColor.opacity(0.7), lineWidth: 0.7)
                        .background(softTint)
                        .overlay(miniBarChart(colors: [accentColor, Color(red: 0.55, green: 0.15, blue: 0.21), Color(red: 0.18, green: 0.44, blue: 0.25)]).padding(1.5))
                        .frame(height: size.height * 0.24)
                    textLine(width: 0.85, opacity: 0.3)
                }
            }

        case .technical:
            // Architecture wireframe + spec lines
            HStack(spacing: 2.5) {
                RoundedRectangle(cornerRadius: 1.5)
                    .stroke(accentColor, lineWidth: 0.8)
                    .background(softTint)
                    .frame(height: size.height * 0.20)
                Image(systemName: "arrow.right")
                    .font(.system(size: 5, weight: .bold))
                    .foregroundStyle(accentColor)
                RoundedRectangle(cornerRadius: 1.5)
                    .stroke(Color(red: 0.05, green: 0.65, blue: 0.91), lineWidth: 0.8)
                    .background(softTint)
                    .frame(height: size.height * 0.20)
            }
            VStack(alignment: .leading, spacing: 2) {
                RoundedRectangle(cornerRadius: 1).fill(accentColor).frame(width: size.width * 0.42, height: 2)
                textLine(width: 0.95, opacity: 0.38)
                textLine(width: 0.82, opacity: 0.32)
            }
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(red: 0.95, green: 0.96, blue: 0.98))
                .overlay(
                    VStack(alignment: .leading, spacing: 1.5) {
                        textLine(width: 0.70, opacity: 0.5)
                        textLine(width: 0.55, opacity: 0.35)
                    }
                    .padding(2.5),
                    alignment: .leading
                )
                .frame(height: size.height * 0.18)

        case .minimalist:
            Spacer(minLength: 2)
            VStack(alignment: .leading, spacing: 2.5) {
                textLine(width: 0.88, opacity: 0.6)
                textLine(width: 0.68, opacity: 0.35)
            }
            miniBarChart(colors: [.black, Color.gray.opacity(0.65), Color.gray.opacity(0.35)])
            Rectangle().fill(Color.black.opacity(0.15)).frame(height: 0.6)
            VStack(alignment: .leading, spacing: 2) {
                textLine(width: 0.90, opacity: 0.35)
                textLine(width: 0.60, opacity: 0.35)
            }

        case .tufte:
            // Asymmetric 62/34 Tufte layout: prose + inline crimson sparkline dot on left, sidenote & mini plot on right
            HStack(alignment: .top, spacing: 3) {
                VStack(alignment: .leading, spacing: 2) {
                    textLine(width: 0.95, opacity: 0.55)
                    HStack(spacing: 1.5) {
                        RoundedRectangle(cornerRadius: 0.5)
                            .fill(Color.black.opacity(0.40))
                            .frame(width: size.width * 0.24, height: 1.6)
                        Circle()
                            .fill(accentColor)
                            .frame(width: 2.2, height: 2.2)
                    }
                    textLine(width: 0.85, opacity: 0.35)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                VStack(alignment: .leading, spacing: 1.5) {
                    RoundedRectangle(cornerRadius: 0.5)
                        .fill(Color.black.opacity(0.28))
                        .frame(width: size.width * 0.22, height: 1.3)
                    RoundedRectangle(cornerRadius: 0.5)
                        .fill(Color.black.opacity(0.22))
                        .frame(width: size.width * 0.18, height: 1.3)
                    HStack(alignment: .bottom, spacing: 1) {
                        Rectangle().fill(Color.black.opacity(0.45)).frame(width: 2, height: 4)
                        Rectangle().fill(Color(red: 0.21, green: 0.36, blue: 0.49)).frame(width: 2, height: 6)
                        Rectangle().fill(accentColor).frame(width: 2, height: 8)
                    }
                    .padding(.top, 1.5)
                }
                .frame(width: size.width * 0.28, alignment: .leading)
            }

            // Booktabs 3-rule miniature table
            VStack(spacing: 1.6) {
                Rectangle().fill(Color.black.opacity(0.75)).frame(height: 0.7)
                textLine(width: 0.92, opacity: 0.42)
                Rectangle().fill(Color.black.opacity(0.35)).frame(height: 0.4)
                textLine(width: 0.88, opacity: 0.28)
                Rectangle().fill(Color.black.opacity(0.75)).frame(height: 0.7)
            }
            .padding(.top, 2)
        }
    }

    private func textLine(width ratio: CGFloat, opacity: Double) -> some View {
        GeometryReader { geo in
            RoundedRectangle(cornerRadius: 0.8)
                .fill(Color.black.opacity(opacity))
                .frame(width: max(4, geo.size.width * ratio), height: 1.8)
        }
        .frame(height: 2)
    }

    private func miniBarChart(colors: [Color]) -> some View {
        HStack(alignment: .bottom, spacing: 2.5) {
            let heights: [CGFloat] = [0.45, 0.85, 0.65, 1.0]
            ForEach(heights.indices, id: \.self) { idx in
                RoundedRectangle(cornerRadius: 1)
                    .fill(colors[idx % colors.count])
                    .frame(maxWidth: .infinity)
                    .frame(height: max(4, size.height * 0.16 * heights[idx]))
            }
        }
        .padding(.horizontal, 2)
        .padding(.top, 2)
    }
}

/// Interactive dropdown row for Settings that displays the selected style's miniature thumbnail
/// and expands smoothly to show all 6 publication styles with stylized visual previews.
struct ReportStyleDropdownPicker: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var selection: ReportStyle
    @State private var isExpanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                MeekerHaptics.lightTap()
                withAnimation(reduceMotion ? nil : .snappy(duration: 0.24)) {
                    isExpanded.toggle()
                }
            } label: {
                HStack(spacing: 12) {
                    ReportStyleThumbnail(style: selection, isSelected: true, size: CGSize(width: 42, height: 56))

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("Publication Style")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(selection.badgeLabel)
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(MeekerTheme.amber.opacity(0.14), in: Capsule())
                                .foregroundStyle(MeekerTheme.amber)
                        }
                        Text(selection.displayName)
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.primary)
                        Text(selection.tagline)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: isExpanded ? "chevron.up.circle.fill" : "chevron.down.circle.fill")
                        .font(.title3)
                        .foregroundStyle(MeekerTheme.amber)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityLabel("Publication Style: \(selection.displayName)")
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityHint("Double-tap to choose a publication style")

            if isExpanded {
                VStack(spacing: 8) {
                    ForEach(ReportStyle.allCases) { style in
                        let isSelected = selection == style
                        Button {
                            MeekerHaptics.lightTap()
                            selection = style
                            withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                                isExpanded = false
                            }
                        } label: {
                            HStack(spacing: 12) {
                                ReportStyleThumbnail(style: style, isSelected: isSelected, size: CGSize(width: 44, height: 58))

                                VStack(alignment: .leading, spacing: 2.5) {
                                    HStack(spacing: 6) {
                                        Text(style.displayName)
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundStyle(.primary)
                                        Text(style.badgeLabel)
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1.5)
                                            .background(Color.primary.opacity(0.07), in: Capsule())
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(style.tagline)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }

                                Spacer()

                                if isSelected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(MeekerTheme.amber)
                                        .font(.body)
                                }
                            }
                            .padding(10)
                            .background(
                                isSelected ? MeekerTheme.amber.opacity(0.10) : Color.primary.opacity(0.03),
                                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .stroke(isSelected ? MeekerTheme.amber.opacity(0.45) : Color.primary.opacity(0.08), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        .accessibilityLabel(
                            SelectionAccessibilityFormatter.combinedLabel(
                                title: style.displayName,
                                detail: style.tagline
                            )
                        )
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(.top, 4)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, 4)
    }
}

/// Compact sheet picker used inside ResearchReportSheet to export a PDF in any of the 6 styles on demand.
struct ReportStyleChooserSheet: View {
    @Environment(\.dismiss) private var dismiss
    let selectedStyle: ReportStyle
    let onChoose: (ReportStyle) -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 12) {
                    ForEach(ReportStyle.allCases) { style in
                        let isSelected = style == selectedStyle
                        Button {
                            MeekerHaptics.lightTap()
                            onChoose(style)
                            dismiss()
                        } label: {
                            HStack(spacing: 14) {
                                ReportStyleThumbnail(style: style, isSelected: isSelected, size: CGSize(width: 56, height: 74))

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 6) {
                                        Text(style.displayName)
                                            .font(.headline)
                                            .foregroundStyle(.primary)
                                        Text(style.badgeLabel)
                                            .font(.caption2.weight(.bold))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(MeekerTheme.amber.opacity(0.14), in: Capsule())
                                            .foregroundStyle(MeekerTheme.amber)
                                    }
                                    Text(style.tagline)
                                        .font(.subheadline)
                                        .foregroundStyle(.secondary)
                                        .multilineTextAlignment(.leading)
                                }

                                Spacer()

                                Image(systemName: isSelected ? "checkmark.circle.fill" : "chevron.right")
                                    .foregroundStyle(isSelected ? MeekerTheme.amber : .secondary)
                            }
                            .padding(14)
                            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(isSelected ? MeekerTheme.amber.opacity(0.55) : Color.primary.opacity(0.08), lineWidth: isSelected ? 1.5 : 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .hoverEffect(.highlight)
                        .accessibilityLabel(
                            SelectionAccessibilityFormatter.combinedLabel(
                                title: style.displayName,
                                detail: style.tagline
                            )
                        )
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                    }
                }
                .padding(16)
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle("Choose PDF Style")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }
}
