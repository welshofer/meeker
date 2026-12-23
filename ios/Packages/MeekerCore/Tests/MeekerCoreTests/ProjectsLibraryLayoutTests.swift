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
}
