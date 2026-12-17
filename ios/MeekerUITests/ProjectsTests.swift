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

    private func openKelpProject() {
        let projects = app.tabBars.buttons["Projects"]
        XCTAssertTrue(projects.waitForExistence(timeout: 10))
        projects.tap()

        let row = app.buttons.matching(NSPredicate(
            format: "label CONTAINS %@ AND NOT (label BEGINSWITH %@)", "Kelp recovery", "Actions for"
        )).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
    }

    func testImmersivePodcastStudio() {
        openKelpProject()
        XCTAssertTrue(app.buttons["Studio"].waitForExistence(timeout: 5))
        app.buttons["Studio"].tap()
        app.buttons["Create"].tap()
        XCTAssertTrue(app.navigationBars["Create"].waitForExistence(timeout: 5))
        let audio = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Audio")).firstMatch
        XCTAssertTrue(audio.waitForExistence(timeout: 5))
        audio.tap()

        let formats = app.segmentedControls.firstMatch
        XCTAssertTrue(formats.buttons["Immersive"].waitForExistence(timeout: 5))
        formats.buttons["Immersive"].tap()
        let suggestion = app.buttons["podcast.suggestion.educational"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        suggestion.tap()
        XCTAssertTrue(suggestion.isSelected)
        XCTAssertTrue(app.buttons["Play 30-second preview"].exists)
        XCTAssertTrue(app.buttons["Create full podcast"].exists)
        snapshot("Immersive suggestions")

        // The fixture intentionally has no cloud URL. A failed preview must leave
        // the editor open and clear its error when the production settings change.
        app.buttons["Play 30-second preview"].tap()
        let previewError = app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Could not create the preview."
        )).firstMatch
        XCTAssertTrue(previewError.waitForExistence(timeout: 5))
        let addGuest = app.buttons["Add a guest"]
        for _ in 0..<4 where !addGuest.isHittable { app.swipeUp() }
        XCTAssertTrue(addGuest.isHittable)
        addGuest.tap()
        XCTAssertTrue(previewError.waitForNonExistence(timeout: 5))
        let removeGuest = app.buttons["Remove guest"]
        for _ in 0..<3 where !removeGuest.isHittable { app.swipeUp() }
        XCTAssertTrue(removeGuest.isHittable)
        snapshot("Immersive cast")
        removeGuest.tap()
        XCTAssertTrue(addGuest.waitForExistence(timeout: 5))
        let effects = app.switches["podcast.effects"]
        for _ in 0..<3 where !effects.isHittable { app.swipeUp() }
        XCTAssertTrue(effects.isHittable)
        let before = effects.value as? String
        effects.tap()
        XCTAssertNotEqual(before, effects.value as? String)
        app.navigationBars["Audio"].buttons["Cancel"].tap()
    }

    func testStudyCards() {
        openKelpProject()
        let entry = app.buttons["study.open"]
        XCTAssertTrue(entry.waitForExistence(timeout: 6))
        entry.tap()
        let reveal = app.buttons["study.reveal"]
        let answer = app.staticTexts["study.answer"]
        let again = app.buttons["study.again"]
        XCTAssertTrue(reveal.waitForExistence(timeout: 5))
        XCTAssertFalse(answer.exists)
        XCTAssertFalse(again.exists)
        reveal.tap()
        XCTAssertTrue(again.waitForExistence(timeout: 5))
        XCTAssertEqual(answer.label, "The north site recovered first.")
        again.tap()
        let retry = app.buttons["study.retry"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        retry.tap()
        XCTAssertTrue(reveal.waitForExistence(timeout: 5))
        XCTAssertFalse(answer.exists)
        reveal.tap()
        app.buttons["study.gotIt"].tap()
        XCTAssertTrue(app.buttons["study.restart"].waitForExistence(timeout: 5))
        XCTAssertFalse(retry.exists)
        app.buttons["study.restart"].tap()
        XCTAssertTrue(reveal.waitForExistence(timeout: 5))
        app.navigationBars["Study cards"].buttons["Done"].tap()
        XCTAssertTrue(entry.waitForExistence(timeout: 5))
    }

    func testProjectQuestionAndStudio() {
        openKelpProject()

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
