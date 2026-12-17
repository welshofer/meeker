import Foundation
import Testing
import MeekerCore

struct WorkspaceAccentTests {
    private func luminance(_ rgb: (Double, Double, Double)) -> Double {
        func linear(_ s: Double) -> Double {
            s <= 0.04045 ? s / 12.92 : pow((s + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.0) + 0.7152 * linear(rgb.1) + 0.0722 * linear(rgb.2)
    }

    private func ratio(_ a: Double, _ b: Double) -> Double {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    @Test(arguments: WorkspaceAccent.allCases)
    func readableForegroundAndFill(_ accent: WorkspaceAccent) {
        for dark in [false, true] {
            // Representative light grouped background and dark raised surface.
            let surface = dark ? luminance((44/255, 44/255, 46/255)) : luminance((242/255, 242/255, 247/255))
            let ink = dark ? 0.0 : 1.0
            let standard = luminance(accent.components(dark: dark, increasedContrast: false))
            let stronger = luminance(accent.components(dark: dark, increasedContrast: true))
            #expect(ratio(surface, standard) >= 4.5)
            #expect(ratio(ink, standard) >= 4.5)
            #expect(ratio(surface, stronger) >= 7)
            #expect(ratio(ink, stronger) >= 7)
            #expect(ratio(surface, stronger) > ratio(surface, standard))
        }
    }
}
