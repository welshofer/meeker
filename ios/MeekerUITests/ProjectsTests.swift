import XCTest

@MainActor
final class ProjectsTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing", "--project-fixture"]
        app.launch()
    }

    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testProjectQuestionAndStudio() {
        let projects = app.tabBars.buttons["Projects"]
        XCTAssertTrue(projects.waitForExistence(timeout: 10))
        projects.tap()

        let row = app.buttons.matching(NSPredicate(
            format: "label CONTAINS %@ AND NOT (label BEGINSWITH %@)", "Kelp recovery", "Actions for"
        )).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()

        let ask = app.buttons["Ask this project"]
        XCTAssertTrue(ask.waitForExistence(timeout: 5))
        snapshot("Project brief")
        ask.tap()

        XCTAssertTrue(app.navigationBars["Project chat"].waitForExistence(timeout: 5))
        let composer = app.textViews.firstMatch.exists ? app.textViews.firstMatch : app.textFields.firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        composer.tap()
        composer.typeText("Which site recovered first?")
        let send = app.buttons["Send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        send.tap()

        XCTAssertTrue(app.staticTexts["Local project search"].waitForExistence(timeout: 5))
        let answer = app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@", "The north site recovered first."
        )).firstMatch
        XCTAssertTrue(answer.waitForExistence(timeout: 5))
        snapshot("Project conversation")

        app.buttons["View sources"].tap()
        let studio = app.buttons["Studio"]
        XCTAssertTrue(studio.waitForExistence(timeout: 5))
        studio.tap()
        XCTAssertTrue(studio.wait(for: \.isSelected, toEqual: true, timeout: 5))
        app.buttons["Create"].tap()
        XCTAssertTrue(app.navigationBars["Create"].waitForExistence(timeout: 5))
        snapshot("Studio formats")
    }
}
