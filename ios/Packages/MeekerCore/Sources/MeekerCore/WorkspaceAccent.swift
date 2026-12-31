import Foundation

/// Device-local tint choices. Both app shells can use the same sRGB palette
/// without encoding UI preferences into an exported document or account.
public enum WorkspaceAccent: String, CaseIterable, Sendable {
    case amber, ocean, pine, iris, rose, graphite

    public func components(dark: Bool, increasedContrast: Bool) -> (red: Double, green: Double, blue: Double) {
        let tones: (light: UInt32, dark: UInt32, strongLight: UInt32, strongDark: UInt32)
        switch self {
        case .amber:    tones = (0xBB4008, 0xFF924D, 0x872700, 0xFFB67D)
        case .ocean:    tones = (0x055CBC, 0x52BAFF, 0x003D88, 0x89D3FF)
        case .pine:     tones = (0x05704F, 0x4FD6A3, 0x004E34, 0x72EBBF)
        case .iris:     tones = (0x6938C4, 0xBFA1FF, 0x4D219A, 0xD0BFFF)
        case .rose:     tones = (0xB52458, 0xFF95AF, 0x870737, 0xFFB7C7)
        case .graphite: tones = (0x50545F, 0xC1C5D5, 0x323848, 0xE0E5F2)
        }
        let value = increasedContrast
            ? (dark ? tones.strongDark : tones.strongLight)
            : (dark ? tones.dark : tones.light)
        return (Double(value >> 16) / 255, Double((value >> 8) & 255) / 255, Double(value & 255) / 255)
    }
}

/// Adaptive WCAG 2.1 AA/AAA semantic palette tokens matching Apple Light Mode, Dark Mode,
/// and Increase Contrast surfaces (including 14%-tinted `PillBadge` capsules).
public enum WorkspaceSemanticColor: String, CaseIterable, Sendable {
    case sage
    case coral
    case cobalt
    case sheetsGreen
    case slidesGold

    public func components(dark: Bool, increasedContrast: Bool) -> (red: Double, green: Double, blue: Double) {
        let tones: (light: UInt32, dark: UInt32, strongLight: UInt32, strongDark: UInt32)
        switch self {
        case .sage:        tones = (0x0B6649, 0x4ED8A8, 0x004930, 0x7AEEC6)
        case .coral:       tones = (0xB42220, 0xFF8880, 0x820D0C, 0xFFB5B0)
        case .cobalt:      tones = (0x1653A8, 0x6BB0FF, 0x0B387A, 0xA3CFFF)
        case .sheetsGreen: tones = (0x0B6B38, 0x4AD987, 0x004B24, 0x79ECA8)
        case .slidesGold:  tones = (0x824F00, 0xF5B53B, 0x5E3800, 0xFFCF6B)
        }
        let value = increasedContrast
            ? (dark ? tones.strongDark : tones.strongLight)
            : (dark ? tones.dark : tones.light)
        return (Double(value >> 16) / 255, Double((value >> 8) & 255) / 255, Double(value & 255) / 255)
    }
}

/// Pure WCAG 2.1 sRGB luminance, alpha compositing, and contrast-ratio calculations.
public enum WCAGColorContrast: Sendable {
    public static func clampedChannel(_ value: Double) -> Double {
        guard value.isFinite else { return 0 }
        return min(1, max(0, value))
    }

    public static func relativeLuminance(_ rgb: (red: Double, green: Double, blue: Double)) -> Double {
        func linearize(_ channel: Double) -> Double {
            let s = clampedChannel(channel)
            return s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(rgb.red) + 0.7152 * linearize(rgb.green) + 0.0722 * linearize(rgb.blue)
    }

    /// Standard source-over alpha composite in sRGB matching UIKit/SwiftUI translucent fills.
    public static func alphaBlended(
        foreground: (red: Double, green: Double, blue: Double),
        alpha: Double,
        over background: (red: Double, green: Double, blue: Double)
    ) -> (red: Double, green: Double, blue: Double) {
        let a = clampedChannel(alpha)
        let inv = 1 - a
        return (
            red: clampedChannel(foreground.red) * a + clampedChannel(background.red) * inv,
            green: clampedChannel(foreground.green) * a + clampedChannel(background.green) * inv,
            blue: clampedChannel(foreground.blue) * a + clampedChannel(background.blue) * inv
        )
    }

    public static func contrastRatio(
        _ first: (red: Double, green: Double, blue: Double),
        _ second: (red: Double, green: Double, blue: Double)
    ) -> Double {
        let l1 = relativeLuminance(first)
        let l2 = relativeLuminance(second)
        return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
    }

    /// Returns `true` when pure black foreground ink achieves strictly higher WCAG 2.1 contrast
    /// than pure white against `background`.
    public static func prefersDarkForeground(
        on background: (red: Double, green: Double, blue: Double)
    ) -> Bool {
        let black: (red: Double, green: Double, blue: Double) = (0, 0, 0)
        let white: (red: Double, green: Double, blue: Double) = (1, 1, 1)
        return contrastRatio(background, black) > contrastRatio(background, white)
    }

    /// Returns pure black `(0,0,0)` or pure white `(1,1,1)` maximizing WCAG 2.1 contrast on `background`.
    public static func preferredForegroundInk(
        on background: (red: Double, green: Double, blue: Double)
    ) -> (red: Double, green: Double, blue: Double) {
        prefersDarkForeground(on: background) ? (0, 0, 0) : (1, 1, 1)
    }
}
