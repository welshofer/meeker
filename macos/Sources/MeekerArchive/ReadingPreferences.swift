import Foundation
import Observation
import SwiftUI

/// Only presentation preferences are stored. This model has no access to
/// archives, search terms or the current conversation.
@Observable @MainActor
final class ReadingPreferences {
    enum Paper: String, CaseIterable {
        case system = "System"
        case paper = "Paper"
        case midnight = "Midnight"

        var scheme: ColorScheme? {
            switch self {
            case .system: nil
            case .paper: .light
            case .midnight: .dark
            }
        }

        var background: Color {
            switch self {
            case .system: Color(nsColor: .textBackgroundColor)
            case .paper: Color(red: 0.987, green: 0.958, blue: 0.889)
            case .midnight: Color(red: 0.061, green: 0.089, blue: 0.148)
            }
        }

        var ink: Color {
            switch self {
            case .system: .primary
            case .paper: Color(red: 0.18, green: 0.126, blue: 0.075)
            case .midnight: Color(red: 0.907, green: 0.931, blue: 0.993)
            }
        }
    }

    enum Face: String, CaseIterable {
        case system = "System"
        case serif = "Serif"
        case rounded = "Rounded"
        case monospaced = "Monospaced"

        var design: Font.Design {
            switch self {
            case .system: .default
            case .serif: .serif
            case .rounded: .rounded
            case .monospaced: .monospaced
            }
        }
    }

    enum Width: String, CaseIterable {
        case compact = "Narrow"
        case standard = "Standard"
        case wide = "Wide"

        var points: CGFloat {
            switch self {
            case .compact: 520
            case .standard: 680
            case .wide: 860
            }
        }
    }

    private enum Key {
        static let paper = "reading.page"
        static let face = "reading.face"
        static let width = "reading.width"
        static let size = "reading.size"
    }

    static let range = 13...28
    static let defaultSize = 16

    private let defaults: UserDefaults
    var paper: Paper { didSet { defaults.set(paper.rawValue, forKey: Key.paper) } }
    var face: Face { didSet { defaults.set(face.rawValue, forKey: Key.face) } }
    var width: Width { didSet { defaults.set(width.rawValue, forKey: Key.width) } }
    private(set) var pointSize: Int { didSet { defaults.set(pointSize, forKey: Key.size) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        paper = Paper(rawValue: defaults.string(forKey: Key.paper) ?? "") ?? .system
        face = Face(rawValue: defaults.string(forKey: Key.face) ?? "") ?? .system
        width = Width(rawValue: defaults.string(forKey: Key.width) ?? "") ?? .standard
        let size = defaults.integer(forKey: Key.size)
        pointSize = Self.range.contains(size) ? size : Self.defaultSize
    }

    var bodyFont: Font { .system(size: CGFloat(pointSize), design: face.design) }
    var titleFont: Font {
        .system(size: CGFloat(max(26, pointSize + 9)), weight: .bold, design: face == .system ? .rounded : face.design)
    }
    var leading: CGFloat { CGFloat(pointSize) * 0.375 }
    var canIncrease: Bool { pointSize < Self.range.upperBound }
    var canDecrease: Bool { pointSize > Self.range.lowerBound }
    var isDefault: Bool {
        pointSize == Self.defaultSize && paper == .system && face == .system && width == .standard
    }

    func setSize(_ size: Int) {
        pointSize = min(Self.range.upperBound, max(Self.range.lowerBound, size))
    }

    func restoreDefaults() {
        pointSize = Self.defaultSize
        paper = .system
        width = .standard
        face = .system
    }
}

struct ReadingSettings: View {
    @Bindable var reading: ReadingPreferences

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Page") {
                    HStack(spacing: 12) {
                        ForEach(ReadingPreferences.Paper.allCases, id: \.self) { paper in
                            swatch(paper)
                        }
                    }
                    .padding(.vertical, 5)
                }
                Section("Reading") {
                    Picker("Typeface", selection: $reading.face) {
                        ForEach(ReadingPreferences.Face.allCases, id: \.self) { face in
                            Text(face.rawValue).font(.system(.body, design: face.design)).tag(face)
                        }
                    }
                    LabeledContent("Text size") {
                        HStack(spacing: 8) {
                            Text("\(reading.pointSize) pt").monospacedDigit()
                            Stepper("Text size", value: Binding(
                                get: { reading.pointSize }, set: { reading.setSize($0) }
                            ), in: ReadingPreferences.range)
                            .labelsHidden()
                            .accessibilityValue("\(reading.pointSize) points")
                        }
                    }
                    Picker("Line width", selection: $reading.width) {
                        ForEach(ReadingPreferences.Width.allCases, id: \.self) { width in
                            Text(width.rawValue).tag(width)
                        }
                    }
                    .pickerStyle(.segmented)
                }
                Section("Preview") {
                    Text("At low tide, the pools reflect the sky.")
                        .font(reading.bodyFont)
                        .lineSpacing(reading.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
                        .padding(.horizontal, 16).padding(.vertical, 8)
                        .foregroundStyle(reading.paper.ink)
                        .background(reading.paper.background, in: RoundedRectangle(cornerRadius: 8))
                        .padding(.vertical, 4)
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                Button("Restore Defaults") { reading.restoreDefaults() }
                    .disabled(reading.isDefault)
                Spacer()
                Text("Use ⌘+ and ⌘− to resize text.").font(.callout).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
        }
        .frame(width: 500, height: 592)
        .navigationTitle("Reading")
    }

    private func swatch(_ paper: ReadingPreferences.Paper) -> some View {
        let selected = paper == reading.paper
        return Button {
            reading.paper = paper
        } label: {
            VStack(spacing: 7) {
                Text("Aa")
                    .font(.system(size: 28, weight: .medium, design: reading.face.design))
                    .foregroundStyle(paper.ink)
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .background(paper.background, in: RoundedRectangle(cornerRadius: 9))
                    .overlay {
                        RoundedRectangle(cornerRadius: 9)
                            .strokeBorder(selected ? Color.accentColor : Color.secondary.opacity(0.35),
                                          lineWidth: selected ? 3 : 1)
                    }
                HStack(spacing: 4) {
                    if selected { Image(systemName: "checkmark").fontWeight(.bold) }
                    Text(paper.rawValue)
                }
                .font(.callout.weight(selected ? .semibold : .regular))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(paper.rawValue) page")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
