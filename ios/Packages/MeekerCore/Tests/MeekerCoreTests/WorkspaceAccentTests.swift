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

    @Test(arguments: WorkspaceSemanticColor.allCases)
    func semanticColorsMeetWCAGAAOnSurfacesAndTintedPills(_ semantic: WorkspaceSemanticColor) {
        let lightSurface: (red: Double, green: Double, blue: Double) = (242.0 / 255.0, 242.0 / 255.0, 247.0 / 255.0)
        let darkSurface: (red: Double, green: Double, blue: Double) = (44.0 / 255.0, 44.0 / 255.0, 46.0 / 255.0)
        let whiteInk: (red: Double, green: Double, blue: Double) = (1, 1, 1)
        let blackInk: (red: Double, green: Double, blue: Double) = (0, 0, 0)

        for dark in [false, true] {
            let surface = dark ? darkSurface : lightSurface
            let ink = dark ? blackInk : whiteInk

            let standard = semantic.components(dark: dark, increasedContrast: false)
            let stronger = semantic.components(dark: dark, increasedContrast: true)

            let standardBaseCR = WCAGColorContrast.contrastRatio(standard, surface)
            let standardPillBG = WCAGColorContrast.alphaBlended(foreground: standard, alpha: 0.14, over: surface)
            let standardPillCR = WCAGColorContrast.contrastRatio(standard, standardPillBG)
            let standardInkCR = WCAGColorContrast.contrastRatio(standard, ink)

            let strongerBaseCR = WCAGColorContrast.contrastRatio(stronger, surface)
            let strongerPillBG = WCAGColorContrast.alphaBlended(foreground: stronger, alpha: 0.14, over: surface)
            let strongerPillCR = WCAGColorContrast.contrastRatio(stronger, strongerPillBG)
            let strongerInkCR = WCAGColorContrast.contrastRatio(stronger, ink)

            // WCAG AA (>= 4.5:1) even inside 14%-tinted PillBadge capsules and on solid fills.
            #expect(standardBaseCR >= 4.5)
            #expect(standardPillCR >= 4.5)
            #expect(standardInkCR >= 4.5)

            // Increased Contrast hits WCAG AAA (>= 7.0:1) on base surfaces and strictly improves both base and pill contrast.
            #expect(strongerBaseCR >= 7.0)
            #expect(strongerPillCR >= 6.0)
            #expect(strongerInkCR >= 7.0)
            #expect(strongerBaseCR > standardBaseCR)
            #expect(strongerPillCR > standardPillCR)
        }
    }

    @Test func wcagContrastUtilityHandlesBoundsAndDetectsLegacyFailures() {
        // Boundary & negative controls: black/white == 21.0, identical == 1.0, NaN/out-of-range channels clamp cleanly.
        let black: (red: Double, green: Double, blue: Double) = (0, 0, 0)
        let white: (red: Double, green: Double, blue: Double) = (1, 1, 1)
        #expect(abs(WCAGColorContrast.contrastRatio(black, white) - 21.0) < 0.001)
        #expect(abs(WCAGColorContrast.contrastRatio(white, white) - 1.0) < 0.001)
        #expect(WCAGColorContrast.relativeLuminance((red: .nan, green: -2.0, blue: .infinity)) == 0.0)
        #expect(WCAGColorContrast.relativeLuminance((red: 2.0, green: 2.0, blue: 2.0)) == 1.0)

        // Regression guard proving the legacy static slidesGold & dark cobalt failed WCAG AA.
        let lightSurface: (red: Double, green: Double, blue: Double) = (242 / 255, 242 / 255, 247 / 255)
        let darkSurface: (red: Double, green: Double, blue: Double) = (44 / 255, 44 / 255, 46 / 255)
        let legacySlidesGold: (red: Double, green: Double, blue: Double) = (0.85, 0.56, 0.04)
        let legacyCobalt: (red: Double, green: Double, blue: Double) = (0.18, 0.44, 0.78)
        #expect(WCAGColorContrast.contrastRatio(legacySlidesGold, lightSurface) < 4.5)
        #expect(WCAGColorContrast.contrastRatio(legacyCobalt, darkSurface) < 4.5)
    }

    @Test func actionItemCardApprovePillsMeetWCAGAAAcrossAllAppearancesAndStudioFills() {
        let white: (red: Double, green: Double, blue: Double) = (1, 1, 1)

        // All adaptive WorkspaceAccent & WorkspaceSemanticColor fills align with MeekerTheme.onAccent
        // (white in Light Mode, black in Dark Mode) and achieve >= 4.5:1 (>= 7.0:1 Increase Contrast).
        for dark in [false, true] {
            for increasedContrast in [false, true] {
                let minRequired = increasedContrast ? 7.0 : 4.5
                for accent in WorkspaceAccent.allCases {
                    let fill = accent.components(dark: dark, increasedContrast: increasedContrast)
                    #expect(WCAGColorContrast.prefersDarkForeground(on: fill) == dark)
                    let ink = WCAGColorContrast.preferredForegroundInk(on: fill)
                    #expect(WCAGColorContrast.contrastRatio(fill, ink) >= minRequired)
                }
                for semantic in WorkspaceSemanticColor.allCases {
                    let fill = semantic.components(dark: dark, increasedContrast: increasedContrast)
                    #expect(WCAGColorContrast.prefersDarkForeground(on: fill) == dark)
                    let ink = WCAGColorContrast.preferredForegroundInk(on: fill)
                    #expect(WCAGColorContrast.contrastRatio(fill, ink) >= minRequired)
                }
            }
        }

        // Negative controls: hardcoded white ink fails WCAG AA (< 4.5:1) on Dark / Dark Increase Contrast fills.
        #expect(WCAGColorContrast.contrastRatio(WorkspaceSemanticColor.sage.components(dark: true, increasedContrast: true), white) < 2.0)
        #expect(WCAGColorContrast.contrastRatio(WorkspaceSemanticColor.slidesGold.components(dark: true, increasedContrast: true), white) < 2.0)
        #expect(WCAGColorContrast.contrastRatio(WorkspaceAccent.amber.components(dark: true, increasedContrast: true), white) < 2.0)

        // Fixed studio fills in ActionItemCard achieve >= 4.5:1 with luminance-aware foreground ink.
        let fixedStudioFills: [(name: String, rgb: (red: Double, green: Double, blue: Double), expectDarkInk: Bool)] = [
            ("infographicIndigo", (0.42, 0.30, 0.84), false),
            ("videoRose", (0.78, 0.22, 0.44), false),
            ("tutorialTeal", (0.09, 0.43, 0.45), false),
            ("studyDeckIndigo", (0.39, 0.40, 0.95), true),
        ]
        for entry in fixedStudioFills {
            #expect(WCAGColorContrast.prefersDarkForeground(on: entry.rgb) == entry.expectDarkInk)
            let ink = WCAGColorContrast.preferredForegroundInk(on: entry.rgb)
            #expect(WCAGColorContrast.contrastRatio(entry.rgb, ink) >= 4.5)
        }
    }
}
