import XCTest

@MainActor
extension XCUIApplication {
    func tapMeekerTab(_ name: String, file: StaticString = #filePath, line: UInt = #line) {
        // Regular-width iPad navigation can expose buttons outside a tab bar.
        let tab = tabBars.buttons[name].firstMatch
        let button = tab.exists ? tab : buttons[name].firstMatch
        guard button.waitForExistence(timeout: 10) else {
            XCTFail("Could not find the \(name) tab", file: file, line: line)
            return
        }
        button.tap()
    }
}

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

    private func openNewFocusTimer() {
        app.launchEnvironment["MEEKER_TEST_WORKSPACE"] = UUID().uuidString
        launch()
        send("Remind me to sketch the garden today.")
        let add = app.buttons["Add reminder"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        XCTAssertTrue(app.buttons["Undo"].firstMatch.waitForExistence(timeout: 10))
        app.tapMeekerTab("Today")
        openReminders()
        let start = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'Focus on'")).firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 8))
        start.tap()
        XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 8))
    }

    private func timerSnapshot(_ title: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = title
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func relaunchToday() {
        app.terminate()
        launch(opening: "meeker://today")
        XCTAssertTrue(app.buttons["Schedule"].firstMatch.waitForExistence(timeout: 10))
    }

    func testFocusActivityLinkOpensOnlyAnExistingSession() {
        openNewFocusTimer()
        app.buttons["Pause"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Resume"].firstMatch.waitForExistence(timeout: 6))
        let clock = app.staticTexts["focus.time"].firstMatch
        let remaining = clock.label
        app.terminate()
        launch(opening: "meeker://today?bucket=focus")
        XCTAssertTrue(app.buttons["Resume"].firstMatch.waitForExistence(timeout: 10))
        XCTAssertEqual(clock.label, remaining)
        timerSnapshot("Activity destination")
        app.buttons["End session"].firstMatch.tap()
        XCTAssertTrue(clock.waitForNonExistence(timeout: 5))
        app.terminate()
        launch(opening: "meeker://today?bucket=focus")
        assertTodayOverview()
        XCTAssertFalse(clock.exists)
        XCTAssertFalse(app.buttons["focus.reopen"].firstMatch.exists)
    }

    #if targetEnvironment(simulator)
    func testFinishAlertIsScopedToOneSession() {
        openNewFocusTimer()
        let bell = app.buttons["focus.alert"].firstMatch
        XCTAssertTrue(bell.waitForExistence(timeout: 6))
        XCTAssertEqual(bell.label, "Notify when timer ends")
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertFalse(system.alerts.firstMatch.exists)
        bell.tap()
        let prompt = system.alerts.firstMatch
        if prompt.waitForExistence(timeout: 4), prompt.label.contains("Meeker"), prompt.label.contains("Notifications") {
            prompt.buttons["Allow"].tap()
        }
        func expectBell(_ label: String) {
            let expected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", label), object: bell)
            XCTAssertEqual(XCTWaiter.wait(for: [expected], timeout: 8), .completed)
        }
        expectBell("Turn off finish alert")
        app.buttons["Pause"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Resume"].firstMatch.waitForExistence(timeout: 6))
        app.terminate()
        launch(opening: "meeker://today?bucket=focus")
        XCTAssertTrue(app.buttons["Resume"].firstMatch.waitForExistence(timeout: 10))
        expectBell("Turn off finish alert")
        timerSnapshot("Paused with alert")
        bell.tap()
        expectBell("Notify when timer ends")
        bell.tap()
        expectBell("Turn off finish alert")
        app.buttons["focus.duration"].firstMatch.tap()
        let option = app.buttons["15 minutes"].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 6))
        option.tap()
        expectBell("Notify when timer ends")
        XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 6))
        timerSnapshot("New timer is quiet")
        let end = app.buttons["End session"].firstMatch
        if !end.isHittable { app.swipeUp() }
        end.tap()
        XCTAssertTrue(end.waitForNonExistence(timeout: 5))
    }
    #endif

    func testFocusRecovery() {
        openNewFocusTimer()
        let time = app.staticTexts["focus.time"].firstMatch
        XCTAssertTrue(time.waitForExistence(timeout: 5))
        timerSnapshot("Focus dial")
        app.buttons["Pause"].firstMatch.tap()
        let resume = app.buttons["Resume"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 5))
        let paused = time.label
        app.buttons["+5 min"].firstMatch.tap()
        let changed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", paused), object: time)
        XCTAssertEqual(XCTWaiter.wait(for: [changed], timeout: 6), .completed)
        let extended = time.label
        XCTAssertTrue(extended.hasPrefix("29:") || extended.hasPrefix("30:"))
        relaunchToday()
        let reopen = app.buttons["focus.reopen"].firstMatch
        XCTAssertTrue(reopen.waitForExistence(timeout: 7))
        timerSnapshot("Return to focus")
        reopen.tap()
        XCTAssertTrue(resume.waitForExistence(timeout: 6))
        XCTAssertEqual(time.label, extended)
        timerSnapshot("Restored paused timer")
        resume.tap()
        XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 5))
        let end = app.buttons["End session"].firstMatch
        if !end.isHittable { app.swipeUp() }
        end.tap()
        XCTAssertTrue(end.waitForNonExistence(timeout: 5))
        relaunchToday()
        XCTAssertFalse(reopen.exists)
        openReminders()
        XCTAssertTrue(containing("sketch the garden").waitForExistence(timeout: 8))
    }

    func testFocusDurationAndCompletion() {
        openNewFocusTimer()
        app.buttons["focus.duration"].firstMatch.tap()
        let option = app.buttons["45 minutes"].firstMatch
        XCTAssertTrue(option.waitForExistence(timeout: 5))
        timerSnapshot("Choose a duration")
        option.tap()
        let clock = app.staticTexts["focus.time"].firstMatch
        let reset = XCTNSPredicateExpectation(predicate: NSPredicate(
            format: "label BEGINSWITH '45:' OR label BEGINSWITH '44:'"), object: clock)
        XCTAssertEqual(XCTWaiter.wait(for: [reset], timeout: 6), .completed)
        let finish = app.buttons["Complete reminder"].firstMatch
        if !finish.isHittable { app.swipeUp() }
        finish.tap()
        XCTAssertTrue(finish.waitForNonExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["Nothing due today"].firstMatch.waitForExistence(timeout: 8))
        relaunchToday()
        XCTAssertFalse(app.buttons["focus.reopen"].firstMatch.exists)
    }

    func testReturningToTodayFromRemindersShowsOverview() {
        launch()
        app.tapMeekerTab("Today")
        assertTodayOverview()
        openReminders()
        let filter = app.buttons["Sort and filter reminders"].firstMatch
        XCTAssertTrue(filter.waitForExistence(timeout: 8))
        app.tapMeekerTab("Capture")
        XCTAssertTrue(app.descendants(matching: .any)["capture.composer"].firstMatch.waitForExistence(timeout: 8))
        app.tapMeekerTab("Today")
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
        app.tapMeekerTab("Today")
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
        app.tapMeekerTab("Today")
        openReminders()
        XCTAssertTrue(app.staticTexts["Nothing due today"].waitForExistence(timeout: 8))
        app.buttons["See all open reminders"].firstMatch.tap()
        XCTAssertTrue(containing("call Maya").waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        openReminders()
        XCTAssertTrue(app.staticTexts["Nothing due today"].waitForExistence(timeout: 8))
    }
}
