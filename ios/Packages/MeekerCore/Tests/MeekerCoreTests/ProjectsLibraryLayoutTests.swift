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

    @Test func tutorialMasterySnapshotAggregatesProgressAndExcludesCramSheets() {
        let nowISO = "2026-12-27T12:00:00Z"
        let tut1 = TutorialVariant(
            id: "tut_1",
            title: "Homework 1",
            learnerName: "Alex",
            subject: "math",
            problemCount: 4,
            problemProgress: [
                "p1": TutorialProblemProgressEntry(status: .mastered, updatedAt: nowISO),
                "p2": TutorialProblemProgressEntry(status: .mastered, updatedAt: nowISO),
                "p3": TutorialProblemProgressEntry(status: .revisit, updatedAt: nowISO),
                "p4": TutorialProblemProgressEntry(status: .stuck, updatedAt: nowISO),
            ]
        )
        let tut2 = TutorialVariant(
            id: "tut_2",
            title: "Sample Exam",
            learnerName: "Alex",
            subject: "math",
            problemCount: 2,
            problemProgress: [
                "p1": TutorialProblemProgressEntry(status: .mastered, updatedAt: nowISO),
            ]
        )
        let cram = TutorialVariant(
            id: "cram_1",
            title: "Exam Cram Sheet",
            subject: "math",
            problemCount: 12,
            isCramSheet: true,
            cramSourceCount: 2
        )
        let report = WhitePaperReport(
            id: "wp_math",
            userId: "u1",
            actionItemId: "act1",
            query: "Math 22",
            title: "Math 22",
            abstract: "Course hub",
            markdown: "# Math 22",
            sources: [],
            assets: [],
            style: .academic,
            engine: "tutorial-standalone",
            status: .completed,
            stageLabel: "Complete",
            progressPercent: 100,
            wordCount: 50,
            estimatedReadMinutes: 1,
            tutorialVariants: [tut1, tut2, cram],
            createdAt: nowISO,
            updatedAt: nowISO
        )

        let snap = report.tutorialMasterySnapshot()
        #expect(snap != nil)
        #expect(snap?.tutorialCount == 2)
        #expect(snap?.totalProblems == 6)
        #expect(snap?.mastered == 3)
        #expect(snap?.revisit == 1)
        #expect(snap?.stuck == 1)
        #expect(snap?.unreviewed == 1)
        #expect(snap?.weakSpotCount == 2)
        #expect(snap?.readinessPercent == 50)
        #expect(snap?.hasCramSheet == true)
        #expect(snap?.learnerName == "Alex")
    }

    @Test func courseCollectionsRollUpMasteryAndExamCountdownsAcrossProjects() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 27, hour: 12))!
        let nowISO = "2026-12-27T12:00:00Z"

        let proj1 = ActionItem(
            id: "act_calc_1", kind: .searchQuery, title: "Integration Review", status: .completed,
            whitePaperId: "wp_c1", collectionName: "Math 22", targetDate: "2026-12-31", targetDateLabel: "Final Exam",
            updatedAt: "2026-12-27T10:00:00Z"
        )
        let proj2 = ActionItem(
            id: "act_calc_2", kind: .searchQuery, title: "Taylor Series", status: .completed,
            whitePaperId: "wp_c2", collectionName: "math 22", targetDate: "2027-01-03", targetDateLabel: "Quiz 4",
            updatedAt: "2026-12-27T11:00:00Z"
        )
        let rep1 = WhitePaperReport(
            id: "wp_c1", actionItemId: "act_calc_1", query: "Int", title: "Integration",
            status: .completed,
            tutorialVariants: [
                TutorialVariant(id: "t1", title: "T1", learnerName: "Alex", problemCount: 4, problemProgress: [
                    "p1": TutorialProblemProgressEntry(status: .mastered, updatedAt: nowISO),
                    "p2": TutorialProblemProgressEntry(status: .stuck, note: "Sign flip in u-sub", updatedAt: nowISO),
                ])
            ],
            createdAt: nowISO, updatedAt: nowISO
        )
        let rep2 = WhitePaperReport(
            id: "wp_c2", actionItemId: "act_calc_2", query: "Series", title: "Taylor",
            status: .completed,
            tutorialVariants: [
                TutorialVariant(id: "t2", title: "T2", learnerName: "Alex", problemCount: 2, problemProgress: [
                    "p1": TutorialProblemProgressEntry(status: .mastered, updatedAt: nowISO),
                    "p2": TutorialProblemProgressEntry(status: .revisit, updatedAt: nowISO),
                ], audioWalkthroughAssetId: "aud_1")
            ],
            createdAt: nowISO, updatedAt: nowISO
        )

        let collections = CourseCollectionSummary.summarize(
            projects: [proj1, proj2],
            reportsById: ["wp_c1": rep1, "wp_c2": rep2],
            now: now
        )
        #expect(collections.count == 1)
        #expect(collections[0].projectCount == 2)
        #expect(collections[0].totalProblems == 6)
        #expect(collections[0].mastered == 2)
        #expect(collections[0].weakSpotCount == 2)
        #expect(collections[0].nearestDaysRemaining == 4)
        #expect(collections[0].countdownBadgeText == "Final Exam · 4d")

        let nudges = StudyReviewNudge.compute(
            projects: [proj1, proj2],
            reportsById: ["wp_c1": rep1, "wp_c2": rep2],
            now: now
        )
        #expect(nudges.count == 2)
        #expect(nudges[0].actionItemId == "act_calc_1")
        #expect(nudges[0].topStudentNote == "Sign flip in u-sub")
        #expect(nudges[0].headline.contains("Final Exam in 4d"))
        #expect(nudges[1].hasAudioWalkthrough == true)
    }
}
