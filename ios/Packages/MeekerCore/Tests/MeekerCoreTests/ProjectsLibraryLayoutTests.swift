import Foundation
import Testing
@testable import MeekerCore

struct ProjectsLibraryLayoutTests {
    @Test func compactIphoneUsesTwoColumnVerticalLayout() {
        let layout = ProjectsLibraryLayout(containerWidth: 393)
        #expect(layout.columnCount == 2)
        #expect(!layout.usesWideHeader)
        #expect(!layout.usesHorizontalHero)
        #expect(layout.horizontalPadding == 16)
        #expect(layout.thumbnailHeight >= 108)
    }

    @Test func wideMacWindowScalesColumnsDynamicallyWithoutWastedMargins() {
        let narrowMac = ProjectsLibraryLayout(containerWidth: 820)
        let standardMac = ProjectsLibraryLayout(containerWidth: 1120)
        let wideMac = ProjectsLibraryLayout(containerWidth: 1440)
        let ultrawideMac = ProjectsLibraryLayout(containerWidth: 2100)

        #expect(narrowMac.usesWideHeader)
        #expect(narrowMac.usesHorizontalHero)
        #expect(narrowMac.columnCount == 3)
        #expect(standardMac.columnCount == 4)
        #expect(wideMac.columnCount == 5)
        #expect(ultrawideMac.columnCount >= 7)

        // Every desktop width uses the full inner width with readable card widths.
        for layout in [narrowMac, standardMac, wideMac, ultrawideMac] {
            let occupied = Double(layout.columnCount) * layout.cardWidth
                + Double(layout.columnCount - 1) * layout.cardSpacing
            #expect(abs(occupied - layout.innerWidth) < 1.0)
            #expect(layout.cardWidth >= 220 && layout.cardWidth <= 320)
            #expect(layout.heroCoverWidth >= 280 && layout.heroCoverWidth <= 460)
            #expect(layout.heroCoverHeight >= 180 && layout.heroCoverHeight <= 228)
        }
    }

    @Test func accessibilitySizesStayReadableWithFewerColumns() {
        let phone = ProjectsLibraryLayout(containerWidth: 393, isAccessibilitySize: true)
        let wide = ProjectsLibraryLayout(containerWidth: 1440, isAccessibilitySize: true)
        #expect(phone.columnCount == 1)
        #expect(wide.columnCount == 2)
        #expect(!wide.usesWideHeader)
        #expect(!wide.usesHorizontalHero)
    }

    @Test func shelfCardSizeScalesWithinBoundsAndClampsInvalidInputs() {
        // Default Dynamic Type (.large) preserves compact 132x80 footprint.
        let base = ProjectsLibraryLayout.shelfCardSize(scaledWidth: 132, scaledHeight: 80)
        #expect(base == ProjectsLibraryLayout.ShelfCardSize(width: 132, height: 80))

        // Larger Dynamic Type grows smoothly within bounds.
        let mediumAX = ProjectsLibraryLayout.shelfCardSize(scaledWidth: 168.4, scaledHeight: 102.6)
        #expect(mediumAX == ProjectsLibraryLayout.ShelfCardSize(width: 168, height: 103))

        // Negative controls: NaN, +/-infinity, zero, negative, and oversized dimensions clamp safely.
        #expect(ProjectsLibraryLayout.shelfCardSize(scaledWidth: .nan, scaledHeight: .infinity)
                == ProjectsLibraryLayout.ShelfCardSize(width: 132, height: 80))
        #expect(ProjectsLibraryLayout.shelfCardSize(scaledWidth: -40, scaledHeight: 0)
                == ProjectsLibraryLayout.ShelfCardSize(width: 132, height: 80))
        #expect(ProjectsLibraryLayout.shelfCardSize(scaledWidth: 999, scaledHeight: 500)
                == ProjectsLibraryLayout.ShelfCardSize(width: 210, height: 128))
    }

    @Test func unifiedArtifactsSortByDateNewestAndOldestDeterministically() {
        let older = UnifiedArtifactDescriptor(
            id: "a1",
            reportId: "r1",
            actionItemId: "act1",
            projectTitle: "Math",
            kind: .whitePaper,
            variantId: "v1",
            title: "First",
            createdAt: "2026-12-20T10:00:00Z"
        )
        let middle = UnifiedArtifactDescriptor(
            id: "a2",
            reportId: "r1",
            actionItemId: "act1",
            projectTitle: "Math",
            kind: .tutorial,
            variantId: "v2",
            title: "Second",
            createdAt: "2026-12-25T14:30:00.500Z"
        )
        let newest = UnifiedArtifactDescriptor(
            id: "a3",
            reportId: "r1",
            actionItemId: "act1",
            projectTitle: "Math",
            kind: .slides,
            variantId: "v3",
            title: "Third",
            createdAt: "2026-12-27T09:15:00Z"
        )

        let newestFirst = UnifiedArtifactDescriptor.sortedByDate([older, newest, middle], order: .newestFirst)
        #expect(newestFirst.map(\.id) == ["a3", "a2", "a1"])

        let oldestFirst = UnifiedArtifactDescriptor.sortedByDate([newest, middle, older], order: .oldestFirst)
        #expect(oldestFirst.map(\.id) == ["a1", "a2", "a3"])
    }

    @Test func compactRelativeDateFormatsTodayYesterdaySameYearAndPriorYear() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let locale = Locale(identifier: "en_US_POSIX")
        let now = DateFormatting.parseISO("2026-12-27T18:00:00Z")!

        let todayText = DateFormatting.compactRelativeDate("2026-12-27T15:15:00Z", now: now, calendar: cal, locale: locale)
        #expect(!todayText.isEmpty && todayText != "Yesterday")

        let yesterdayText = DateFormatting.compactRelativeDate("2026-12-26T10:00:00Z", now: now, calendar: cal, locale: locale)
        #expect(yesterdayText == "Yesterday")

        let sameYearText = DateFormatting.compactRelativeDate("2026-11-04T10:00:00Z", now: now, calendar: cal, locale: locale)
        #expect(sameYearText == "Nov 4")

        let priorYearText = DateFormatting.compactRelativeDate("2025-11-04T10:00:00Z", now: now, calendar: cal, locale: locale)
        #expect(priorYearText == "Nov 4, 2025")
    }
}
