import XCTest

@MainActor
final class DayPlanTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
    }

    private func launch(opening url: String? = nil) {
        app.launchArguments = ["--ui-testing"]
        if let url { app.launchArguments += ["--open-url", url] }
        app.launch()
    }

    private func tapTab(_ name: String) {
        // iPad can present the tabs as buttons in the top toolbar.
        let tab = app.tabBars.buttons[name].firstMatch
        let button = tab.exists ? tab : app.buttons[name].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        button.tap()
    }

    private func assertTodayOverview() {
        XCTAssertTrue(app.buttons["Schedule"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertTrue(app.descendants(matching: .any)["day.timeline"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["Reminders"].firstMatch.waitForExistence(timeout: 10))
    }

    private func openReminders() {
        let reminders = app.buttons["Reminders"].firstMatch
        XCTAssertTrue(reminders.waitForExistence(timeout: 10))
        if !reminders.isHittable { app.swipeUp() }
        reminders.tap()
    }

    private func send(_ text: String) {
        let composer = app.descendants(matching: .any)["capture.composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 12))
        composer.tap()
        composer.typeText(text)
        app.buttons["capture.send"].tap()
    }

    private func containing(_ text: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[cd] %@", text)).firstMatch
    }

    func testReturningToTodayFromRemindersShowsOverview() {
        launch()
        tapTab("Today")
        assertTodayOverview()
        openReminders()
        let filter = app.buttons["Sort and filter reminders"].firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 8))
        tapTab("Capture")
        XCTAssertTrue(app.descendants(matching: .any)["capture.composer"].firstMatch.waitForExistence(timeout: 8))
        tapTab("Today")
        assertTodayOverview()
        XCTAssertTrue(filter.waitForNonExistence(timeout: 5))
    }

    func testTodayWidgetLinkShowsOverview() {
        launch(opening: "meeker://today")
        assertTodayOverview()
    }

    func testTaskLinkOpensReminders() {
        launch(opening: "meeker://today?bucket=tasks")
        XCTAssertTrue(app.buttons["Sort and filter reminders"].firstMatch.waitForExistence(timeout: 10))
        let overview = app.buttons["reminders.todayOverview"]
        XCTAssertTrue(overview.waitForExistence(timeout: 5))
        overview.tap()
        assertTodayOverview()
    }

    func testMorningBriefLinkOpensBrief() {
        launch(opening: "meeker://today?bucket=brief")
        XCTAssertTrue(app.navigationBars["Morning brief"].waitForExistence(timeout: 10))
    }

    func testRemindersActionOpensReminders() {
        launch(opening: "meeker://today?bucket=reminders")
        XCTAssertTrue(app.buttons["Sort and filter reminders"].firstMatch.waitForExistence(timeout: 10))
    }

    #if targetEnvironment(simulator)
    /// Exercise the system delegate completion, which a direct URL launch skips.
    func testMorningBriefNotificationAction() {
        launch(opening: "meeker://settings")
        let notifications = app.buttons["Notifications"].firstMatch
        XCTAssertTrue(notifications.waitForExistence(timeout: 10))
        if !notifications.isHittable { app.swipeUp() }
        notifications.tap()
        let morning = app.switches.matching(NSPredicate(format: "label CONTAINS[c] 'Morning brief'")).firstMatch
        XCTAssertTrue(morning.waitForExistence(timeout: 6))
        if morning.value as? String != "1" { morning.switches.firstMatch.tap() }
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let prompt = system.alerts.firstMatch
        if prompt.waitForExistence(timeout: 4), prompt.label.contains("Meeker"), prompt.label.contains("Notifications") {
            prompt.buttons["Allow"].tap()
        }
        let send = app.buttons["Send test"].firstMatch
        XCTAssertTrue(send.waitForExistence(timeout: 6))
        send.tap()
        let banner = system.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS[c] 'Meeker Briefing'")).firstMatch
        XCTAssertTrue(banner.waitForExistence(timeout: 8))
        // Pull down to expand on either device. A long press can leave
        // the short banner collapsed on iPad.
        let handle = banner.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        handle.press(forDuration: 0.12, thenDragTo: handle.withOffset(CGVector(dx: 0, dy: 210)))
        let schedule = system.buttons["View schedule"].firstMatch
        XCTAssertTrue(schedule.waitForExistence(timeout: 5))
        schedule.tap()
        XCTAssertTrue(app.buttons["Next day"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(app.state, .runningForeground)
    }
    #endif

    func testScheduleLinkOpensCalendar() {
        launch(opening: "meeker://today?bucket=schedule")
        XCTAssertTrue(app.buttons["Next day"].firstMatch.waitForExistence(timeout: 10))
    }

    func testCaptureAndDayPagingUseConfirmedEvents() {
        launch()
        send("Schedule site visit tomorrow at 2pm.")
        XCTAssertTrue(app.buttons["Schedule"].waitForExistence(timeout: 10))
        app.buttons["Schedule"].tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 10))
        send("Tell me about my day tomorrow.")
        XCTAssertTrue(containing("turn on sync").waitForExistence(timeout: 8))
        XCTAssertTrue(containing("Tomorrow").exists)
        tapTab("Today")
        XCTAssertTrue(app.buttons["Schedule"].firstMatch.waitForExistence(timeout: 10))
        app.buttons["Schedule"].firstMatch.tap()
        let next = app.buttons["Next day"].firstMatch
        XCTAssertTrue(next.waitForExistence(timeout: 8))
        XCTAssertFalse(containing("site visit").exists)
        next.tap()
        XCTAssertTrue(containing("site visit").waitForExistence(timeout: 6))
        app.buttons["Previous day"].firstMatch.tap()
        XCTAssertTrue(containing("site visit").waitForNonExistence(timeout: 6))
    }

    func testTodayIsTheDefaultReminderView() {
        launch()
        send("Remind me to call Maya tomorrow.")
        XCTAssertTrue(app.buttons["Add reminder"].waitForExistence(timeout: 10))
        app.buttons["Add reminder"].tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 10))
        tapTab("Today")
        openReminders()
        XCTAssertTrue(app.staticTexts["Nothing due today"].waitForExistence(timeout: 8))
        app.buttons["See all open reminders"].firstMatch.tap()
        XCTAssertTrue(containing("call Maya").waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        openReminders()
        XCTAssertTrue(app.staticTexts["Nothing due today"].waitForExistence(timeout: 8))
    }
}
