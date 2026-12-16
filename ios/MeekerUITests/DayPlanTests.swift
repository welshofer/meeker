import XCTest

@MainActor
final class DayPlanTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing"]
        app.launch()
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

    func testCaptureAndDayPagingUseConfirmedEvents() {
        send("Schedule site visit tomorrow at 2pm.")
        XCTAssertTrue(app.buttons["Schedule"].waitForExistence(timeout: 10))
        app.buttons["Schedule"].tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 10))
        send("Tell me about my day tomorrow.")
        XCTAssertTrue(containing("turn on sync").waitForExistence(timeout: 8))
        XCTAssertTrue(containing("Tomorrow").exists)
        app.buttons["Today"].firstMatch.tap()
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
        send("Remind me to call Maya tomorrow.")
        XCTAssertTrue(app.buttons["Add reminder"].waitForExistence(timeout: 10))
        app.buttons["Add reminder"].tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 10))
        app.buttons["Today"].firstMatch.tap()
        let reminders = app.buttons["Reminders"].firstMatch
        XCTAssertTrue(reminders.waitForExistence(timeout: 10))
        reminders.tap()
        XCTAssertTrue(app.staticTexts["Nothing due today"].waitForExistence(timeout: 8))
        app.buttons["See all open reminders"].firstMatch.tap()
        XCTAssertTrue(containing("call Maya").waitForExistence(timeout: 5))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        reminders.tap()
        XCTAssertTrue(app.staticTexts["Nothing due today"].waitForExistence(timeout: 8))
    }
}
