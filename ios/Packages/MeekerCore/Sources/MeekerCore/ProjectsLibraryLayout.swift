import Foundation

/// Pure responsive layout math for the Projects library across iPhone, iPad Split View,
/// iPad full screen, and resizable macOS Catalyst windows (including ultrawide displays).
public struct ProjectsLibraryLayout: Equatable, Sendable {
    public let containerWidth: Double
    public let horizontalPadding: Double
    public let innerWidth: Double
    public let columnCount: Int
    public let cardSpacing: Double
    public let cardWidth: Double
    public let thumbnailHeight: Double
    public let usesWideHeader: Bool
    public let usesHorizontalHero: Bool
    public let heroCoverWidth: Double
    public let heroCoverHeight: Double
    public let searchFieldWidth: Double

    public init(containerWidth: Double, isAccessibilitySize: Bool = false) {
        let clampedContainer = max(280, containerWidth.isFinite ? containerWidth : 390)
        self.containerWidth = clampedContainer

        if clampedContainer >= 1024 {
            horizontalPadding = 32
        } else if clampedContainer >= 640 {
            horizontalPadding = 24
        } else {
            horizontalPadding = 16
        }

        let available = max(240, clampedContainer - horizontalPadding * 2)
        innerWidth = available

        usesWideHeader = clampedContainer >= 760 && !isAccessibilitySize
        usesHorizontalHero = available >= 680 && !isAccessibilitySize
        cardSpacing = available >= 760 ? 16 : 12

        if isAccessibilitySize {
            columnCount = available >= 720 ? 2 : 1
        } else if available < 520 {
            columnCount = 2
        } else {
            let targetMinWidth: Double = available >= 900 ? 236 : 205
            let raw = Int(((available + cardSpacing) / (targetMinWidth + cardSpacing)).rounded(.down))
            columnCount = max(2, min(8, raw))
        }

        let totalGap = Double(max(0, columnCount - 1)) * cardSpacing
        let computedCardWidth = max(140, (available - totalGap) / Double(columnCount))
        cardWidth = computedCardWidth

        let rawThumbHeight = computedCardWidth * 0.58
        thumbnailHeight = min(164, max(108, rawThumbHeight.rounded()))

        if usesHorizontalHero {
            let coverW = min(460, max(280, (available * 0.36).rounded()))
            heroCoverWidth = coverW
            heroCoverHeight = min(228, max(192, (coverW * 0.56).rounded()))
        } else {
            heroCoverWidth = available
            heroCoverHeight = 172
        }

        searchFieldWidth = min(360, max(220, (available * 0.28).rounded()))
    }

    public struct ShelfCardSize: Equatable, Sendable {
        public let width: Double
        public let height: Double

        public init(width: Double, height: Double) {
            self.width = width
            self.height = height
        }
    }

    /// Clamps Dynamic Type-scaled recent artifact shelf card dimensions so text scales smoothly
    /// without clipping at Accessibility sizes or overflowing the horizontal shelf.
    public static func shelfCardSize(scaledWidth: Double, scaledHeight: Double) -> ShelfCardSize {
        let safeW = scaledWidth.isFinite ? scaledWidth : 132
        let safeH = scaledHeight.isFinite ? scaledHeight : 80
        return ShelfCardSize(
            width: min(210, max(132, safeW.rounded())),
            height: min(128, max(80, safeH.rounded()))
        )
    }
}
