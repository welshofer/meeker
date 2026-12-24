import MeekerCore
import SwiftUI

// MARK: - Hex Color Helper

extension Color {
    /// Parses 6-digit `#RRGGBB` (as well as `#RGB` / `#RRGGBBAA`) hex color strings cleanly.
    init(meekerHex hex: String) {
        let cleaned = hex
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "#", with: "")
        guard let value = UInt64(cleaned, radix: 16) else {
            self.init(red: 0.55, green: 0.55, blue: 0.58)
            return
        }
        switch cleaned.count {
        case 6:
            let r = Double((value >> 16) & 0xFF) / 255.0
            let g = Double((value >> 8) & 0xFF) / 255.0
            let b = Double(value & 0xFF) / 255.0
            self.init(red: r, green: g, blue: b)
        case 8:
            let r = Double((value >> 24) & 0xFF) / 255.0
            let g = Double((value >> 16) & 0xFF) / 255.0
            let b = Double((value >> 8) & 0xFF) / 255.0
            let a = Double(value & 0xFF) / 255.0
            self.init(red: r, green: g, blue: b, opacity: a)
        case 3:
            let r = Double(((value >> 8) & 0xF) * 17) / 255.0
            let g = Double(((value >> 4) & 0xF) * 17) / 255.0
            let b = Double((value & 0xF) * 17) / 255.0
            self.init(red: r, green: g, blue: b)
        default:
            self.init(red: 0.55, green: 0.55, blue: 0.58)
        }
    }
}

// MARK: - Overlapping Palette Swatch Stack

private struct VisualThemeSwatchStack: View {
    let canvasBgHex: String
    let accentHex: String
    let secondaryHex: String
    let dotSize: CGFloat

    var body: some View {
        HStack(spacing: -(dotSize * 0.32)) {
            swatchDot(hex: canvasBgHex)
                .zIndex(1)
            swatchDot(hex: accentHex)
                .zIndex(2)
            swatchDot(hex: secondaryHex)
                .zIndex(3)
        }
    }

    private func swatchDot(hex: String) -> some View {
        Circle()
            .fill(Color(meekerHex: hex))
            .frame(width: dotSize, height: dotSize)
            .overlay(
                Circle()
                    .stroke(Color.primary.opacity(0.22), lineWidth: 0.85)
            )
            .shadow(color: Color.black.opacity(0.10), radius: 1, y: 0.5)
    }
}

// MARK: - Tappable Swatch Chip

/// Sleek tappable pill showing a VisualThemePreset's overlapping color palette,
/// optional prefix, theme name, light/dark cue, and chevron.
struct VisualThemeSwatchChip: View {
    let theme: VisualThemePreset
    var labelPrefix: String? = nil
    var compact: Bool = false
    let action: () -> Void

    init(
        theme: VisualThemePreset,
        labelPrefix: String? = nil,
        compact: Bool = false,
        action: @escaping () -> Void
    ) {
        self.theme = theme
        self.labelPrefix = labelPrefix
        self.compact = compact
        self.action = action
    }

    private var accentColor: Color {
        Color(meekerHex: theme.accentHex)
    }

    private var accessibilityText: String {
        let modeText = theme.isDark ? "Dark" : "Light"
        if let prefix = labelPrefix?.trimmingCharacters(in: .whitespacesAndNewlines), !prefix.isEmpty {
            return "\(prefix): \(theme.name), \(modeText) theme"
        }
        return "\(theme.name), \(modeText) theme"
    }

    var body: some View {
        Button {
            MeekerHaptics.lightTap()
            action()
        } label: {
            HStack(spacing: compact ? 6 : 8) {
                VisualThemeSwatchStack(
                    canvasBgHex: theme.canvasBgHex,
                    accentHex: theme.accentHex,
                    secondaryHex: theme.secondaryHex,
                    dotSize: compact ? 12 : 14
                )

                if let prefix = labelPrefix?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !prefix.isEmpty {
                    Text(prefix)
                        .font(compact ? .caption2.weight(.medium) : .caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Text(compact ? theme.shortName : theme.name)
                    .font(compact ? .caption.weight(.semibold) : .subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                if theme.isDark || !compact {
                    Image(systemName: theme.isDark ? "moon.fill" : "sun.max.fill")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, compact ? 9 : 11)
            .padding(.vertical, compact ? 5 : 6.5)
            .background(
                Capsule()
                    .fill(MeekerTheme.cardBackground)
                    .overlay(
                        Capsule()
                            .fill(accentColor.opacity(0.08))
                    )
            )
            .overlay(
                Capsule()
                    .stroke(Color.primary.opacity(0.14), lineWidth: 0.85)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityText)
        .accessibilityHint("Opens visual theme gallery")
    }
}

// MARK: - Visual Theme Gallery Picker Sheet

/// Searchable, filterable 2-column gallery sheet of bespoke mini-poster previews for all 20 curated themes.
struct VisualThemePickerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var searchQuery = ""
    @State private var selectedCategory: VisualThemeCategory? = nil

    let title: String
    let subtitle: String
    let selectedThemeId: String
    let onSelect: (VisualThemePreset) -> Void

    init(
        title: String,
        subtitle: String,
        selectedThemeId: String,
        onSelect: @escaping (VisualThemePreset) -> Void
    ) {
        self.title = title
        self.subtitle = subtitle
        self.selectedThemeId = selectedThemeId
        self.onSelect = onSelect
    }

    private var canonicalSelectedId: String {
        VisualThemePreset.find(selectedThemeId)?.id ?? selectedThemeId
    }

    private var filteredThemes: [VisualThemePreset] {
        let base = selectedCategory.map { VisualThemePreset.themes(in: $0) } ?? VisualThemePreset.all
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return base }
        return base.filter { theme in
            if theme.name.lowercased().contains(query) { return true }
            if theme.shortName.lowercased().contains(query) { return true }
            if theme.tagline.lowercased().contains(query) { return true }
            if theme.category.displayName.lowercased().contains(query) { return true }
            if theme.id.lowercased().contains(query) { return true }
            if query == "dark" && theme.isDark { return true }
            if query == "light" && !theme.isDark { return true }
            return false
        }
    }

    private let columns: [GridItem] = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12),
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                headerControls

                ScrollView {
                    if filteredThemes.isEmpty {
                        emptySearchView
                    } else {
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(filteredThemes) { theme in
                                VisualThemeCard(
                                    theme: theme,
                                    isSelected: theme.id == canonicalSelectedId
                                ) {
                                    MeekerHaptics.lightTap()
                                    onSelect(theme)
                                    dismiss()
                                }
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 10)
                        .padding(.bottom, 24)
                    }
                }
            }
            .background(MeekerTheme.groupedBackground)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    private var headerControls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16)
            }

            // Inline search bar
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                TextField("Search themes (e.g. Blueprint, Noir, Swiss…)", text: $searchQuery)
                    .font(.subheadline)
                    .textInputAutocapitalization(.never)
                    .meekerPaste()
                    .autocorrectionDisabled()
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.primary.opacity(0.08), lineWidth: 1)
            )
            .padding(.horizontal, 16)

            VisualThemeCategoryBar(selectedCategory: $selectedCategory)
        }
        .padding(.top, 8)
        .padding(.bottom, 10)
        .background(MeekerTheme.groupedBackground)
    }

    private var emptySearchView: some View {
        VStack(spacing: 12) {
            ContentUnavailableView(
                "No Matching Themes",
                systemImage: "paintpalette",
                description: Text("No themes match \"\(searchQuery)\". Try searching by mood, style, or Dark / Light.")
            )
            Button("Reset Filters") {
                searchQuery = ""
                selectedCategory = nil
            }
            .buttonStyle(.bordered)
            .tint(MeekerTheme.amber)
        }
        .padding(.top, 36)
    }
}

// MARK: - Category Filter Bar

private struct VisualThemeCategoryBar: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var selectedCategory: VisualThemeCategory?

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                categoryPill(title: "All", iconName: "square.grid.2x2.fill", isSelected: selectedCategory == nil) {
                    withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                        selectedCategory = nil
                    }
                }

                ForEach(VisualThemeCategory.allCases) { category in
                    categoryPill(
                        title: category.displayName,
                        iconName: category.iconName,
                        isSelected: selectedCategory == category
                    ) {
                        withAnimation(reduceMotion ? nil : .snappy(duration: 0.2)) {
                            selectedCategory = (selectedCategory == category) ? nil : category
                        }
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 2)
        }
    }

    private func categoryPill(
        title: String,
        iconName: String,
        isSelected: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button {
            MeekerHaptics.lightTap()
            action()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: iconName)
                    .font(.caption2.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .foregroundStyle(isSelected ? MeekerTheme.onAccent : Color.primary)
            .background(
                Capsule()
                    .fill(isSelected ? MeekerTheme.amber : MeekerTheme.cardBackground)
            )
            .overlay(
                Capsule()
                    .stroke(isSelected ? Color.clear : Color.primary.opacity(0.10), lineWidth: 0.85)
            )
            .higTouchTarget(minWidth: nil)
        }
        .buttonStyle(.plain)
        .hoverEffect(.highlight)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Mini-Poster Theme Card

private struct VisualThemeCard: View {
    let theme: VisualThemePreset
    let isSelected: Bool
    let onTap: () -> Void

    private var accentColor: Color {
        Color(meekerHex: theme.accentHex)
    }

    private var selectionBorderColor: Color {
        // Ensure near-black monochrome accents still pop crisply in Dark Mode.
        if theme.id == "carbon_mono" {
            return Color(meekerHex: theme.secondaryHex)
        }
        return accentColor
    }

    var body: some View {
        Button(action: onTap) {
            VStack(alignment: .leading, spacing: 8) {
                VisualThemePosterPreview(theme: theme, isSelected: isSelected)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .center, spacing: 4) {
                        Text(theme.name)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Spacer(minLength: 2)
                        modeBadge
                    }

                    Text(theme.tagline)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(minHeight: 28, alignment: .topLeading)

                    HStack(spacing: 6) {
                        VisualThemeSwatchStack(
                            canvasBgHex: theme.canvasBgHex,
                            accentHex: theme.accentHex,
                            secondaryHex: theme.secondaryHex,
                            dotSize: 10
                        )
                        Text(theme.category.displayName)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if isSelected {
                            Text("Selected")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(selectionBorderColor)
                        }
                    }
                    .padding(.top, 1)
                }
                .padding(.horizontal, 9)
                .padding(.bottom, 9)
            }
            .background(MeekerTheme.cardBackground, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 15, style: .continuous)
                    .stroke(
                        isSelected ? selectionBorderColor : Color.primary.opacity(0.09),
                        lineWidth: isSelected ? 2 : 0.9
                    )
            )
            .shadow(
                color: isSelected ? selectionBorderColor.opacity(0.22) : Color.black.opacity(0.05),
                radius: isSelected ? 6 : 2,
                y: isSelected ? 2 : 1
            )
            .contentShape(RoundedRectangle(cornerRadius: 15, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(theme.name), \(theme.isDark ? "Dark" : "Light") \(theme.category.displayName) theme. \(theme.tagline)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : [.isButton])
    }

    private var modeBadge: some View {
        HStack(spacing: 2.5) {
            Image(systemName: theme.isDark ? "moon.fill" : "sun.max.fill")
                .font(.caption2.weight(.bold))
            Text(theme.isDark ? "Dark" : "Light")
                .font(.caption2.weight(.bold))
        }
        .padding(.horizontal, 5.5)
        .padding(.vertical, 2)
        .foregroundStyle(theme.isDark ? Color.white.opacity(0.92) : Color.primary.opacity(0.75))
        .background(
            Capsule()
                .fill(theme.isDark ? Color(meekerHex: theme.darkBgHex) : Color.primary.opacity(0.07))
        )
        .overlay(
            Capsule()
                .stroke(theme.isDark ? Color(meekerHex: theme.accentHex).opacity(0.45) : Color.clear, lineWidth: 0.6)
        )
    }
}

// MARK: - Bespoke Miniature Poster Mockup

private struct VisualThemePosterPreview: View {
    let theme: VisualThemePreset
    let isSelected: Bool

    private var canvasColor: Color { Color(meekerHex: theme.canvasBgHex) }
    private var surfaceColor: Color { Color(meekerHex: theme.surfaceBgHex) }
    private var darkColor: Color { Color(meekerHex: theme.darkBgHex) }
    private var accentColor: Color { Color(meekerHex: theme.accentHex) }
    private var secondaryColor: Color { Color(meekerHex: theme.secondaryHex) }

    /// Contrasting text/line ink color on the poster canvas.
    private var inkColor: Color {
        theme.isDark ? Color.white : darkColor
    }

    /// Ensures the masthead badge pops even when `accentHex` matches `darkBgHex`.
    private var mastheadBadgeColor: Color {
        if theme.accentHex.caseInsensitiveCompare(theme.darkBgHex) == .orderedSame {
            return secondaryColor
        }
        return accentColor
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            posterCanvas
                .frame(height: 108)
                .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .stroke(
                            theme.isDark ? accentColor.opacity(0.28) : Color.black.opacity(0.08),
                            lineWidth: 0.8
                        )
                )

            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 18, weight: .bold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(Color.white, theme.id == "carbon_mono" ? secondaryColor : accentColor)
                    .shadow(color: Color.black.opacity(0.25), radius: 2, y: 1)
                    .padding(6)
            }
        }
        .padding(.horizontal, 6)
        .padding(.top, 6)
    }

    private var posterCanvas: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(
                colors: [canvasColor, canvasColor, surfaceColor.opacity(theme.isDark ? 0.88 : 0.65)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

            // Subtle atmospheric / category backdrop accent
            if theme.isDark {
                Circle()
                    .fill(accentColor.opacity(0.16))
                    .frame(width: 82, height: 82)
                    .blur(radius: 16)
                    .offset(x: 90, y: 42)
            } else if theme.category == .illustrated {
                Circle()
                    .fill(secondaryColor.opacity(0.11))
                    .frame(width: 66, height: 66)
                    .offset(x: 104, y: 54)
            }

            VStack(alignment: .leading, spacing: 6) {
                mastheadBar
                kpiRow
                footerChartRow
            }
            .padding(7)
        }
    }

    private var mastheadBar: some View {
        HStack(spacing: 6) {
            ZStack {
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(mastheadBadgeColor.opacity(theme.isDark ? 0.25 : 0.92))
                    .frame(width: 17, height: 17)
                Image(systemName: theme.iconName)
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(theme.isDark ? mastheadBadgeColor : Color.white)
            }

            VStack(alignment: .leading, spacing: 2.5) {
                RoundedRectangle(cornerRadius: 1.2)
                    .fill(Color.white.opacity(0.92))
                    .frame(width: 62, height: 3.5)
                RoundedRectangle(cornerRadius: 1)
                    .fill(mastheadBadgeColor.opacity(0.85))
                    .frame(width: 34, height: 2)
            }

            Spacer(minLength: 0)

            RoundedRectangle(cornerRadius: 2)
                .fill(secondaryColor.opacity(0.9))
                .frame(width: 14, height: 5)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(darkColor)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(theme.isDark ? accentColor.opacity(0.28) : Color.clear, lineWidth: 0.6)
        )
    }

    private var kpiRow: some View {
        HStack(spacing: 5) {
            // Left KPI tile
            VStack(alignment: .leading, spacing: 3) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(accentColor)
                    .frame(height: 2.2)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(accentColor.opacity(0.92))
                    .frame(width: 28, height: 6)
                RoundedRectangle(cornerRadius: 1)
                    .fill(inkColor.opacity(0.28))
                    .frame(width: 40, height: 2)
                RoundedRectangle(cornerRadius: 1)
                    .fill(inkColor.opacity(0.18))
                    .frame(width: 28, height: 2)
            }
            .padding(5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(surfaceColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(inkColor.opacity(theme.isDark ? 0.12 : 0.08), lineWidth: 0.6)
            )

            // Right KPI / visual tile
            VStack(alignment: .leading, spacing: 3) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(secondaryColor)
                    .frame(height: 2.2)
                HStack(alignment: .bottom, spacing: 2.5) {
                    RoundedRectangle(cornerRadius: 1)
                        .fill(accentColor.opacity(0.75))
                        .frame(width: 6, height: 7)
                    RoundedRectangle(cornerRadius: 1)
                        .fill(secondaryColor)
                        .frame(width: 6, height: 12)
                    RoundedRectangle(cornerRadius: 1)
                        .fill(accentColor)
                        .frame(width: 6, height: 15)
                    RoundedRectangle(cornerRadius: 1)
                        .fill(secondaryColor.opacity(0.7))
                        .frame(width: 6, height: 10)
                    Spacer(minLength: 0)
                }
                .frame(height: 15, alignment: .bottom)
            }
            .padding(5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(surfaceColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(inkColor.opacity(theme.isDark ? 0.12 : 0.08), lineWidth: 0.6)
            )
        }
    }

    private var footerChartRow: some View {
        HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 2.5) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(inkColor.opacity(0.45))
                    .frame(width: 58, height: 2.4)
                RoundedRectangle(cornerRadius: 1)
                    .fill(inkColor.opacity(0.22))
                    .frame(width: 42, height: 2)
            }

            Spacer(minLength: 0)

            // Signature accent progress strip
            HStack(spacing: 3) {
                Capsule().fill(accentColor).frame(width: 18, height: 4)
                Capsule().fill(secondaryColor).frame(width: 10, height: 4)
            }
        }
        .padding(.horizontal, 2)
    }
}
