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
        app.tapMeekerTab("Projects")

        let row = app.buttons.matching(NSPredicate(
            format: "label CONTAINS %@ AND NOT (label BEGINSWITH %@)", "Kelp recovery", "Actions for"
        )).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
    }

    func testProjectsPlusButtonOpensComposer() {
        app.tapMeekerTab("Projects")

        let addButton = app.buttons["New project"].firstMatch
        XCTAssertTrue(addButton.waitForExistence(timeout: 6), app.debugDescription)
        XCTAssertTrue(addButton.isHittable, "Add button not hittable: frame=\(addButton.frame)\n\(app.debugDescription)")
        XCTAssertGreaterThanOrEqual(addButton.frame.width, 44, "Projects + button hit width must be >= 44pt, got \(addButton.frame)")
        XCTAssertGreaterThanOrEqual(addButton.frame.height, 44, "Projects + button hit height must be >= 44pt, got \(addButton.frame)")

        // 1. Tap near the left edge of the 44x44 touch target (outside the inner glyph)
        let composerNav = app.navigationBars["New project"].firstMatch
        addButton.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).tap()
        XCTAssertTrue(composerNav.waitForExistence(timeout: 4), "Left-edge tap (0.1, 0.5) on frame=\(addButton.frame) did not open New project composer.\n\(app.debugDescription)")
        XCTAssertTrue(app.buttons["Import a source"].waitForExistence(timeout: 5))
        composerNav.buttons["Cancel"].tap()
        XCTAssertTrue(composerNav.waitForNonExistence(timeout: 5))

        // 2. Open a project workspace sheet and dismiss it, then tap the bottom-right corner of +
        let row = app.buttons.matching(NSPredicate(
            format: "label CONTAINS %@ AND NOT (label BEGINSWITH %@)", "Kelp recovery", "Actions for"
        )).firstMatch
        if row.waitForExistence(timeout: 3) {
            row.tap()
            let closeBtn = app.buttons["Close"].firstMatch.exists ? app.buttons["Close"].firstMatch : app.buttons["Done"].firstMatch
            if closeBtn.waitForExistence(timeout: 4) {
                closeBtn.tap()
            } else {
                app.swipeDown(velocity: .fast)
            }
            XCTAssertTrue(addButton.waitForExistence(timeout: 5))
            addButton.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.9)).tap()
            XCTAssertTrue(composerNav.waitForExistence(timeout: 4), "After closing project workspace, tapping + did not open composer! frame=\(addButton.frame)\n\(app.debugDescription)")
            composerNav.buttons["Cancel"].tap()
            XCTAssertTrue(composerNav.waitForNonExistence(timeout: 5))
        }

        // 3. Chained transition: + -> Import a source -> Import source sheet -> Cancel -> + again
        addButton.tap()
        XCTAssertTrue(composerNav.waitForExistence(timeout: 4), "Third tap on + failed!")
        app.buttons["Import a source"].tap()
        let importNav = app.navigationBars["Import source"].firstMatch
        XCTAssertTrue(importNav.waitForExistence(timeout: 5), "Import source sheet did not appear after tapping Import a source in composer!\n\(app.debugDescription)")
        importNav.buttons["Cancel"].tap()
        XCTAssertTrue(importNav.waitForNonExistence(timeout: 5))

        addButton.tap()
        XCTAssertTrue(composerNav.waitForExistence(timeout: 4), "After closing Import source sheet, tapping + did not open composer!\n\(app.debugDescription)")
        composerNav.buttons["Cancel"].tap()
        XCTAssertTrue(composerNav.waitForNonExistence(timeout: 5))
    }

    func testImmersivePodcastStudio() {
        openKelpProject()
        XCTAssertTrue(app.buttons["Studio"].waitForExistence(timeout: 5))
        app.buttons["Studio"].tap()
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

    func testShareStudyCard() {
        openKelpProject()
        let entry = app.buttons["study.open"]
        XCTAssertTrue(entry.waitForExistence(timeout: 6))
        entry.tap()
        let reveal = app.buttons["study.reveal"]
        XCTAssertTrue(reveal.waitForExistence(timeout: 6))
        let share = app.buttons["study.export"]
        let toggle = app.switches["study.includeAnswer"]
        let preview = app.images["study.preview"]
        let done = app.navigationBars["Share card"].buttons["Done"]
        let answer = "The north site recovered first."

        share.tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertTrue(preview.label.contains("Kelp recovery"))
        XCTAssertFalse(preview.label.contains(answer))
        XCTAssertFalse(toggle.exists)
        done.tap()
        reveal.tap()
        XCTAssertTrue(app.buttons["study.again"].waitForExistence(timeout: 5))

        share.tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertFalse(preview.label.contains(answer))
        let control = toggle.switches.firstMatch
        (control.exists ? control : toggle).tap()
        XCTAssertTrue(app.images.matching(NSPredicate(format: "label CONTAINS %@", answer))
            .firstMatch.waitForExistence(timeout: 5))
        done.tap()
        share.tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertFalse(preview.label.contains(answer))
        XCTAssertEqual(toggle.value as? String, "0")
        done.tap()
        XCTAssertTrue(app.buttons["study.again"].waitForExistence(timeout: 5))
    }

    func testProjectQuestionAndStudio() {
        openKelpProject()

        let hideChat = app.buttons["Hide project chat"].firstMatch
        let ask = app.buttons["Ask this project"].firstMatch
        let hasSplitChat = hideChat.waitForExistence(timeout: 3)
        if !hasSplitChat {
            XCTAssertTrue(ask.waitForExistence(timeout: 5))
            snapshot("Project brief")
            ask.tap()
            XCTAssertTrue(app.navigationBars["Project chat"].waitForExistence(timeout: 5))
        } else {
            snapshot("Project brief split")
        }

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
        let artifacts = app.buttons["Artifacts"]
        XCTAssertTrue(artifacts.waitForExistence(timeout: 5))
        artifacts.tap()
        XCTAssertTrue(artifacts.wait(for: \.isSelected, toEqual: true, timeout: 5))

        let studio = app.buttons["Studio"]
        XCTAssertTrue(studio.waitForExistence(timeout: 5))
        studio.tap()
        XCTAssertTrue(studio.wait(for: \.isSelected, toEqual: true, timeout: 5))
        let audio = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Audio")).firstMatch
        XCTAssertTrue(audio.waitForExistence(timeout: 5))
        snapshot("Studio formats")
    }

    func testMacWideProjectWorkspace() throws {
        // Exercises the macOS full-window Project presentation and wide split layout on regular-width canvases.
        guard UIDevice.current.userInterfaceIdiom == .pad else {
            throw XCTSkip("Wide desktop Project layout requires a regular-width window.")
        }
        app.terminate()
        app.launchArguments = ["--ui-testing", "--project-fixture", "--simulate-mac"]
        app.launch()

        openKelpProject()

        let backButton = app.buttons["Projects"].firstMatch
        XCTAssertTrue(backButton.waitForExistence(timeout: 5))

        // On macOS full-window presentation (>= 900pt wide), Project chat opens side-by-side.
        let hideChat = app.buttons["Hide project chat"].firstMatch
        XCTAssertTrue(hideChat.waitForExistence(timeout: 5))
        let projectWindow = app.windows.firstMatch.frame
        let studioTab = app.buttons["Studio"].firstMatch
        XCTAssertTrue(studioTab.waitForExistence(timeout: 5))
        XCTAssertGreaterThan(projectWindow.width, 900)
        snapshot("Mac Project Brief Split")

        // Verify collapsing the chat inspector expands the workspace and shows the bottom Ask bar.
        hideChat.tap()
        let showChat = app.buttons["Show project chat"].firstMatch
        XCTAssertTrue(showChat.waitForExistence(timeout: 5))
        let ask = app.buttons["Ask this project"].firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 5))
        snapshot("Mac Project Brief Expanded")

        // Switch to Studio and capture wide multi-column Studio grid.
        studioTab.tap()
        let audio = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Audio")).firstMatch
        XCTAssertTrue(audio.waitForExistence(timeout: 5))
        snapshot("Mac Project Studio Wide")

        // Re-open Project chat via the bottom Ask bar and verify side-pane returns.
        ask.tap()
        XCTAssertTrue(hideChat.waitForExistence(timeout: 5))
        snapshot("Mac Project Studio Split")

        // Dismiss back to Projects.
        backButton.tap()
        XCTAssertTrue(app.staticTexts["Projects"].waitForExistence(timeout: 5))
    }

    func testArtifactsFilterSortGridListNotBlockedByTallPortraitThumbnail() {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--artifacts-hittest-fixture"]
        app.launch()

        app.tapMeekerTab("Projects")
        let row = app.buttons.matching(NSPredicate(
            format: "label CONTAINS %@ AND NOT (label BEGINSWITH %@)", "Portrait Poster Hit-Test", "Actions for"
        )).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), app.debugDescription)
        row.tap()

        let artifactsTab = app.buttons["Artifacts"].firstMatch
        XCTAssertTrue(artifactsTab.waitForExistence(timeout: 5))
        artifactsTab.tap()
        XCTAssertTrue(app.staticTexts["Your work"].waitForExistence(timeout: 5))

        // 1. Toggle to List view — must switch view without opening the top-right 3:4 portrait poster
        let listButton = app.buttons["List view"].firstMatch
        XCTAssertTrue(listButton.waitForExistence(timeout: 5))
        listButton.tap()
        XCTAssertTrue(app.staticTexts["Your work"].waitForExistence(timeout: 3), "Tapping List view opened an artifact instead of switching to List view!")

        // 2. Toggle back to Grid view — must stay on Artifacts tab
        let gridButton = app.buttons["Grid view"].firstMatch
        XCTAssertTrue(gridButton.waitForExistence(timeout: 5))
        gridButton.tap()
        XCTAssertTrue(app.staticTexts["Your work"].waitForExistence(timeout: 3), "Tapping Grid view opened an artifact instead of switching to Grid view!")

        // 3. Open Sort menu and choose Oldest first
        let sortMenu = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Sort artifacts by date")).firstMatch
        XCTAssertTrue(sortMenu.waitForExistence(timeout: 5))
        sortMenu.tap()
        let oldestOption = app.buttons["Oldest first"].firstMatch
        XCTAssertTrue(oldestOption.waitForExistence(timeout: 5), "Sort menu did not open (tall thumbnail likely stole the tap)!")
        oldestOption.tap()
        XCTAssertTrue(app.staticTexts["Your work"].waitForExistence(timeout: 3))

        // 4. Open Filter menu and filter by Infographic
        let filterMenu = app.buttons["Filter artifacts by type"].firstMatch
        XCTAssertTrue(filterMenu.waitForExistence(timeout: 5))
        filterMenu.tap()
        let posterFilter = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Infographic")).firstMatch
        XCTAssertTrue(posterFilter.waitForExistence(timeout: 5), "Filter menu did not open (tall thumbnail likely stole the tap)!")
        posterFilter.tap()
        XCTAssertTrue(app.staticTexts["Your work"].waitForExistence(timeout: 3))

        // 5. Reset filter back to All formats
        filterMenu.tap()
        let allFormats = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "All formats")).firstMatch
        XCTAssertTrue(allFormats.waitForExistence(timeout: 5))
        allFormats.tap()
        XCTAssertTrue(app.staticTexts["Your work"].waitForExistence(timeout: 3))
    }

    func testScanToTutorialSheetPresentsControlsAndCleanDismissal() {
        app.tapMeekerTab("Projects")

        let addButton = app.buttons["New project"].firstMatch
        XCTAssertTrue(addButton.waitForExistence(timeout: 6), app.debugDescription)
        addButton.tap()

        let scanShortcut = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Scan Assignment")).firstMatch
        XCTAssertTrue(scanShortcut.waitForExistence(timeout: 5), app.debugDescription)
        scanShortcut.tap()

        let scanNav = app.navigationBars["Scan to Tutorial"].firstMatch
        XCTAssertTrue(scanNav.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons["Choose Assignment Photos"].waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Import Assignment PDF"].waitForExistence(timeout: 4))

        let buildButton = app.buttons["Build Tutorial + Student Worksheet"].firstMatch
        XCTAssertTrue(buildButton.waitForExistence(timeout: 4))
        XCTAssertFalse(buildButton.isEnabled, "Build Tutorial CTA must remain disabled before an assignment is attached")

        scanNav.buttons["Cancel"].tap()
        XCTAssertTrue(scanNav.waitForNonExistence(timeout: 5))
    }

    func testMasteryHubAndShareSyncErrorsPreserveInputsAndRevertToggle() {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--mastery-error-fixture"]
        app.launch()

        app.tapMeekerTab("Projects")
        let row = app.buttons.matching(NSPredicate(
            format: "label CONTAINS %@ AND NOT (label BEGINSWITH %@)", "Calculus Midterm Prep", "Actions for"
        )).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 6), app.debugDescription)
        row.tap()

        // 1. Cram Sheet failure must surface inline error instead of silently resetting spinner
        let cramButton = app.buttons["Cram Sheet"].firstMatch
        XCTAssertTrue(cramButton.waitForExistence(timeout: 6), app.debugDescription)
        cramButton.tap()
        let cramError = app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Cram sheet failed:"
        )).firstMatch
        XCTAssertTrue(cramError.waitForExistence(timeout: 5), "Cram Sheet failure must surface an error message.\n\(app.debugDescription)")

        // 2. Weak-Spot Drill failure must keep sheet open with user's custom learner input intact
        let drillButton = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Drill (")).firstMatch
        XCTAssertTrue(drillButton.waitForExistence(timeout: 5), app.debugDescription)
        drillButton.tap()

        let drillNav = app.navigationBars["Drill Weak Spots"].firstMatch
        XCTAssertTrue(drillNav.waitForExistence(timeout: 5), app.debugDescription)
        let learnerField = app.textFields["Learner Name (optional)"].firstMatch
        XCTAssertTrue(learnerField.waitForExistence(timeout: 4))
        learnerField.tap()
        learnerField.typeText(" Rivera")

        let buildDrill = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Weak-Spot Drill")).firstMatch
        XCTAssertTrue(buildDrill.waitForExistence(timeout: 4))
        buildDrill.tap()

        let drillError = app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Weak-spot drill failed:"
        )).firstMatch
        XCTAssertTrue(drillError.waitForExistence(timeout: 5), "Weak-Spot Drill failure must render an inline error.\n\(app.debugDescription)")
        XCTAssertTrue(drillNav.exists, "Weak-Spot Drill sheet must stay open on failure instead of dismissing")
        let retainedLearner = (learnerField.value as? String) ?? ""
        XCTAssertTrue(retainedLearner.contains("Rivera"), "Learner input must stay intact after drill launch failure, got '\(retainedLearner)'")

        drillNav.buttons["Cancel"].tap()
        XCTAssertTrue(drillNav.waitForNonExistence(timeout: 5))

        // 3. Share sheet Student Check-in Sync failure must revert toggle back to ON and show inline error
        let shareButton = app.buttons["Share Web Reader link"].firstMatch
        XCTAssertTrue(shareButton.waitForExistence(timeout: 5), app.debugDescription)
        shareButton.tap()

        let shareNav = app.navigationBars["Share project"].firstMatch
        XCTAssertTrue(shareNav.waitForExistence(timeout: 5), app.debugDescription)
        let syncSwitch = app.switches.matching(NSPredicate(format: "label CONTAINS %@", "Sync student check-ins live")).firstMatch
        XCTAssertTrue(syncSwitch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertEqual(syncSwitch.value as? String, "1", "Student sync toggle should start ON in fixture")
        syncSwitch.tap()

        let syncError = app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH %@", "Could not update student check-in sync:"
        )).firstMatch
        XCTAssertTrue(syncError.waitForExistence(timeout: 5), "Student sync toggle failure must show inline error banner.\n\(app.debugDescription)")
        XCTAssertEqual(syncSwitch.value as? String, "1", "Student sync toggle must revert back to ON when update fails")

        shareNav.buttons["Done"].tap()
        XCTAssertTrue(shareNav.waitForNonExistence(timeout: 5))
    }
}
