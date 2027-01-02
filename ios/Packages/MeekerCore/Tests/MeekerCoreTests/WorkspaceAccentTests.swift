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

    private func iosRootDirectory() -> URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }

    private func extractBlock(in source: String, from startIndex: String.Index, label: String) -> String {
        var index = startIndex
        var depth = 0
        var sawOpenBrace = false
        var inString = false
        var escaped = false

        while index < source.endIndex {
            let ch = source[index]
            if inString {
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                let next = source.index(after: index)
                if ch == "/", next < source.endIndex, source[next] == "/" {
                    while index < source.endIndex, source[index] != "\n" {
                        index = source.index(after: index)
                    }
                    continue
                }
                if ch == "\"" {
                    inString = true
                } else if ch == "{" {
                    depth += 1
                    sawOpenBrace = true
                } else if ch == "}" {
                    depth -= 1
                    if sawOpenBrace && depth == 0 {
                        return String(source[startIndex..<next])
                    }
                }
            }
            index = source.index(after: index)
        }
        Issue.record("Unbalanced braces while extracting '\(label)'")
        return String(source[startIndex...])
    }

    private func extractDeclarationBlock(in source: String, startingWith marker: String) throws -> String {
        let startRange = try #require(
            source.range(of: marker),
            "Could not find declaration marker '\(marker)'"
        )
        return extractBlock(in: source, from: startRange.lowerBound, label: marker)
    }

    private func extractMenuLabelBlock(in source: String, startingWith menuMarker: String) throws -> String {
        let menuRange = try #require(
            source.range(of: menuMarker),
            "Could not find menu marker '\(menuMarker)'"
        )
        let labelRange = try #require(
            source.range(of: "label: {", range: menuRange.lowerBound..<source.endIndex),
            "Could not find 'label: {' after '\(menuMarker)'"
        )
        return extractBlock(in: source, from: labelRange.lowerBound, label: "\(menuMarker) -> label")
    }

    @Test func projectsAndWorkspaceViewTogglesAndRowMenusMeetDarkContrastA11yAndHIGContracts() throws {
        let black: (red: Double, green: Double, blue: Double) = (0, 0, 0)
        let white: (red: Double, green: Double, blue: Double) = (1, 1, 1)

        // 1. Contrast contract across all WorkspaceAccent presets for active Grid/List toggle pills:
        //    MeekerTheme.onAccent (black in Dark Mode, white in Light Mode) achieves >= 9.47:1 in Dark Mode,
        //    >= 12.24:1 in Dark + Increase Contrast, and >= 5.45:1 in Light Mode, whereas hardcoded .white
        //    drops below even WCAG 3:1 non-text UI contrast in Dark Mode.
        for accent in WorkspaceAccent.allCases {
            let lightFill = accent.components(dark: false, increasedContrast: false)
            let darkFill = accent.components(dark: true, increasedContrast: false)
            let darkHighContrastFill = accent.components(dark: true, increasedContrast: true)

            #expect(WCAGColorContrast.contrastRatio(lightFill, white) >= 5.45)
            #expect(WCAGColorContrast.contrastRatio(darkFill, black) >= 9.47)
            // Minimum across all presets is 12.2393... (12.24:1 rounded to 2 d.p.), well above WCAG AAA 7.0:1.
            #expect(WCAGColorContrast.contrastRatio(darkHighContrastFill, black) >= 12.23)

            // Negative control: hardcoded white ink on dark WorkspaceAccent fills fails WCAG 2.1 (<= 2.25:1 / <= 1.75:1).
            #expect(WCAGColorContrast.contrastRatio(darkFill, white) < 3.0)
            #expect(WCAGColorContrast.contrastRatio(darkHighContrastFill, white) < 2.0)
        }

        // 2. View-source contract for ProjectWorkspaceViews.swift and TodayInboxView.swift.
        let iosRoot = iosRootDirectory()
        let workspaceSource = try String(
            contentsOf: iosRoot.appendingPathComponent("Meeker/Views/ProjectWorkspaceViews.swift"),
            encoding: .utf8
        )
        let todaySource = try String(
            contentsOf: iosRoot.appendingPathComponent("Meeker/Views/TodayInboxView.swift"),
            encoding: .utf8
        )

        // Preserve AppStorage persistence keys.
        #expect(workspaceSource.contains("@AppStorage(\"meeker.artifactsViewMode\")"))
        #expect(todaySource.contains("@AppStorage(\"meeker.projectsViewMode\")"))

        // StudioFilterChipBar: Dark/High-Contrast ink, VoiceOver .isSelected & filter value,
        // 44pt HIG targets on Sort/Filter/Toggle, compact inner pill, and ViewThatFits horizontal wrapping.
        let chipBar = try extractDeclarationBlock(
            in: workspaceSource,
            startingWith: "private struct StudioFilterChipBar: View {"
        )
        let sortMenuBlock = try extractDeclarationBlock(
            in: chipBar,
            startingWith: "private var sortMenu: some View {"
        )
        let filterMenuBlock = try extractDeclarationBlock(
            in: chipBar,
            startingWith: "private var filterMenu: some View {"
        )
        let viewModeToggleBlock = try extractDeclarationBlock(
            in: chipBar,
            startingWith: "private var viewModeToggle: some View {"
        )
        #expect(sortMenuBlock.contains(".higTouchTarget()"))
        #expect(filterMenuBlock.contains(".higTouchTarget()"))
        #expect(filterMenuBlock.contains(".accessibilityValue(selectedFilter?.projectLabel ?? \"All formats\")"))
        #expect(viewModeToggleBlock.contains(".foregroundStyle(selected ? MeekerTheme.onAccent : .secondary)"))
        #expect(!chipBar.contains("selected ? .white"))
        #expect(viewModeToggleBlock.contains("selected ? MeekerTheme.amber : Color.clear"))
        #expect(viewModeToggleBlock.contains(".accessibilityAddTraits(selected ? .isSelected : [])"))
        #expect(viewModeToggleBlock.contains(".frame(width: 32, height: 28)"))
        #expect(viewModeToggleBlock.contains(".higTouchTarget()"))
        #expect(chipBar.contains("ViewThatFits(in: .horizontal)"))

        // TodayInboxView.projectsViewModeToggle: MeekerTheme.onAccent, VoiceOver .isSelected,
        // 44pt HIG target wrapping compact inner highlight.
        let projectsToggle = try extractDeclarationBlock(
            in: todaySource,
            startingWith: "private func projectsViewModeToggle(wide: Bool) -> some View {"
        )
        #expect(projectsToggle.contains(".foregroundStyle(selected ? MeekerTheme.onAccent : .secondary)"))
        #expect(!projectsToggle.contains("selected ? .white"))
        #expect(projectsToggle.contains(".accessibilityAddTraits(selected ? .isSelected : [])"))
        #expect(projectsToggle.contains(".frame(width: wide ? 34 : 30, height: wide ? 34 : 28)"))
        #expect(projectsToggle.contains(".higTouchTarget()"))

        // StudioArtifactListRow trailing ellipsis menu upgraded from 30x30pt to .higTouchTarget().
        let artifactListRow = try extractDeclarationBlock(
            in: workspaceSource,
            startingWith: "private struct StudioArtifactListRow: View {"
        )
        let artifactListEllipsis = try extractMenuLabelBlock(
            in: artifactListRow,
            startingWith: "Menu {"
        )
        #expect(artifactListEllipsis.contains("Image(systemName: \"ellipsis\")"))
        #expect(artifactListEllipsis.contains(".higTouchTarget()"))
        #expect(!artifactListEllipsis.contains(".frame(width: 30, height: 30)"))

        // StudioArtifactGridCard top-trailing 46x46pt ellipsis menu has .contentShape(Rectangle()).
        let artifactGridCard = try extractDeclarationBlock(
            in: workspaceSource,
            startingWith: "private struct StudioArtifactGridCard: View {"
        )
        let artifactGridOverlay = try extractDeclarationBlock(
            in: artifactGridCard,
            startingWith: ".overlay(alignment: .topTrailing) {"
        )
        let artifactGridEllipsis = try extractMenuLabelBlock(
            in: artifactGridOverlay,
            startingWith: "Menu {"
        )
        #expect(artifactGridEllipsis.contains("Image(systemName: \"ellipsis\")"))
        #expect(artifactGridEllipsis.contains(".frame(width: 46, height: 46)"))
        #expect(artifactGridEllipsis.contains(".contentShape(Rectangle())"))

        // TodayInboxView.projectListRow trailing ellipsis menu upgraded from 32x32pt to .higTouchTarget().
        let projectListRow = try extractDeclarationBlock(
            in: todaySource,
            startingWith: "private func projectListRow("
        )
        let projectListEllipsis = try extractMenuLabelBlock(
            in: projectListRow,
            startingWith: "Menu { projectMenu(item) }"
        )
        #expect(projectListEllipsis.contains("Image(systemName: \"ellipsis\")"))
        #expect(projectListEllipsis.contains(".higTouchTarget()"))
        #expect(!projectListEllipsis.contains(".frame(width: 32, height: 32)"))
    }
}
