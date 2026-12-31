import UIKit
import XCTest

@MainActor
final class TextPasteTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing"]
        app.launch()
    }

    private func paste(_ text: String, into field: XCUIElement, expected: String? = nil, focus: Bool = true,
                       select: () -> Void = {}) {
        UIPasteboard.general.setItems([["public.utf8-plain-text": Data(text.utf8)]], options: [.localOnly: true])
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        if focus { field.tap() }
        let paste = app.descendants(matching: .any)["editing.paste"].firstMatch
        XCTAssertTrue(paste.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(paste.wait(for: \.isEnabled, toEqual: true, timeout: 4))
        select()
        paste.tap()
        let inserted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected ?? text), object: field)
        XCTAssertEqual(XCTWaiter.wait(for: [inserted], timeout: 5), .completed, app.debugDescription)
    }

    func testPasteMultilineIntoCapture() {
        let field = app.descendants(matching: .any)["capture.composer"].firstMatch
        let message = "Plan the trip\nCall Zoë ☕️"
        paste(message, into: field)
        XCTAssertEqual(app.buttons["capture.send"].label, "Send message")
        let image = XCTAttachment(screenshot: app.screenshot())
        image.name = "Multiline composer"
        image.lifetime = .keepAlways
        add(image)
        // The system paste banner can temporarily cover the account button.
        let system = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let banner = system.staticTexts.matching(NSPredicate(format: "label CONTAINS[c] %@", "pasted from")).firstMatch
        XCTAssertTrue(banner.waitForNonExistence(timeout: 8))
        let settings = app.buttons["capture.settings"]
        let done = app.buttons["Done"]
        settings.tap()
        if !done.waitForExistence(timeout: 4), settings.isHittable {
            // Some simulator runtimes render the banner outside the AX tree.
            settings.tap()
        }
        XCTAssertTrue(done.waitForExistence(timeout: 6))
        done.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 6))
        XCTAssertEqual(field.value as? String, message)
    }

    func testPasteIntoSingleLineSearch() {
        app.buttons["Memory"].firstMatch.tap()
        let field = app.textFields["Search conversations"]
        paste("Maya", into: field)
    }

    func testPasteReplacesSelectionInCapture() {
        let field = app.descendants(matching: .any)["capture.composer"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("Read notes")
        paste("books", into: field, expected: "Read books", focus: false) {
            field.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
                .withOffset(CGVector(dx: 63, dy: 0)).doubleTap()
            XCTAssertTrue(app.menuItems["Copy"].firstMatch.waitForExistence(timeout: 4), app.debugDescription)
        }
    }

    func testPastePreservesTypedDraft() {
        let field = app.descendants(matching: .any)["capture.composer"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("Read ")
        paste("https://example.org/notes", into: field,
              expected: "Read https://example.org/notes", focus: false)
    }

    func testPasteIntoImportTextEditor() {
        let tools = app.buttons["Add to conversation"]
        XCTAssertTrue(tools.waitForExistence(timeout: 10))
        tools.tap()
        app.buttons["Attach a source"].tap()
        let text = app.segmentedControls.buttons["Text"].firstMatch
        XCTAssertTrue(text.waitForExistence(timeout: 8))
        text.tap()
        paste("Bring the maps.\nPrint copies.", into: app.textViews["import.text"])
    }
}

@MainActor
final class LiveCameraRotationTests: XCTestCase {
    func testRotationKeepsPreviewAndVoiceControlsResponsive() throws {
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let originalOrientation = device.orientation
        defer { device.orientation = originalOrientation }
        device.orientation = .portrait

        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--live-camera-fixture"]
        app.launch()
        let live = app.buttons["capture.send"]
        XCTAssertTrue(live.waitForExistence(timeout: 10))
        XCTAssertTrue(live.wait(for: \.isHittable, toEqual: true, timeout: 5))
        live.tap()
        let preview = app.otherElements["live.preview"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        let identity = try XCTUnwrap(preview.value as? String)
        let portraitSize = preview.frame.size

        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait, .landscapeRight, .portrait] {
            let start = ContinuousClock.now
            device.orientation = orientation
            // Force a compact ↔ split layout change even if the simulator keeps its window size.
            app.buttons["Resize preview"].tap()
            let button = app.buttons[orientation.isLandscape ? "Mute" : "Unmute"]
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            button.tap()
            XCTAssertTrue(app.buttons[orientation.isLandscape ? "Unmute" : "Mute"].waitForExistence(timeout: 5))
            XCTAssertLessThan(start.duration(to: .now), .seconds(10))
            XCTAssertEqual(device.orientation, orientation)
            XCTAssertEqual(app.staticTexts["Conversation"].exists, orientation.isLandscape)
            if orientation.isLandscape {
                XCTAssertNotEqual(preview.frame.size, portraitSize)
            } else {
                XCTAssertEqual(preview.frame.size, portraitSize)
            }
            XCTAssertEqual(preview.value as? String, identity)
            XCTAssertFalse(preview.frame.isEmpty)
            XCTAssertTrue(app.buttons["Flip camera"].exists)
        }

        app.buttons["Turn off camera"].tap()
        XCTAssertTrue(app.buttons["Turn on camera and share video"].waitForExistence(timeout: 5))
        XCTAssertFalse(preview.exists)
        app.buttons["End live conversation and return"].tap()
        XCTAssertTrue(live.waitForExistence(timeout: 5))
    }

    func testLiveMathCardRendersAndExpandsSteps() throws {
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let originalOrientation = device.orientation
        defer { device.orientation = originalOrientation }
        device.orientation = .portrait

        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--live-math-fixture"]
        app.launch()

        let live = app.buttons["capture.send"]
        XCTAssertTrue(live.waitForExistence(timeout: 10))
        XCTAssertTrue(live.wait(for: \.isHittable, toEqual: true, timeout: 5))
        live.tap()

        let preview = app.otherElements["live.preview"].firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 5))

        // Release fixture width cap so wide screens (unfolded Duo / iPad) enter side-by-side layout.
        let resize = app.buttons["Resize preview"]
        if resize.waitForExistence(timeout: 3) {
            resize.tap()
        }

        let title = app.staticTexts["Solving a Quadratic Equation"]
        XCTAssertTrue(title.waitForExistence(timeout: 5))

        // Steps must be expanded by default so step-by-step math is visible immediately.
        let step1 = app.staticTexts["Set y equal to zero to find the roots."]
        XCTAssertTrue(step1.waitForExistence(timeout: 5))

        let mathProse = app.otherElements["live.math.prose"].firstMatch
        if !mathProse.waitForExistence(timeout: 2) {
            let feed = app.scrollViews.firstMatch
            if feed.exists { feed.swipeDown() }
        }
        XCTAssertTrue(mathProse.waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["To factor $y = x^2 - 8x + 15$, set $y = 0$ and find two numbers that multiply to 15 and add to -8."].exists)

        // Allow WebKit DOM height probes to settle, then verify tight vertical card geometry.
        Thread.sleep(forTimeInterval: 1.5)
        let card = app.otherElements["live.math.card"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 5))

        let cardShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        cardShot.name = "live-math-card-h\(Int(card.frame.height.rounded()))"
        cardShot.lifetime = .keepAlways
        add(cardShot)

        XCTAssertLessThan(
            card.frame.height,
            440,
            "MathExpressionCardView with 3 single-line steps must stay compact (<440pt), got \(card.frame.height)pt"
        )

        // Toggle collapse and re-expand.
        let stepsToggle = app.buttons["live.math.stepsToggle"]
        XCTAssertTrue(stepsToggle.waitForExistence(timeout: 5))
        stepsToggle.tap()
        XCTAssertTrue(app.buttons["Show steps (3)"].waitForExistence(timeout: 5))
        stepsToggle.tap()
        XCTAssertTrue(step1.waitForExistence(timeout: 5))

        let copyButton = app.buttons["Copy LaTeX expression"]
        XCTAssertTrue(copyButton.waitForExistence(timeout: 5))
        copyButton.tap()
        XCTAssertTrue(app.buttons["LaTeX copied"].waitForExistence(timeout: 3))
    }

    func testMemoryRendersMathInDetailNotesAndTranscript() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--memory-math-fixture"]
        app.launch()

        let memoryTab = app.buttons["Memory"].firstMatch
        XCTAssertTrue(memoryTab.waitForExistence(timeout: 10))
        memoryTab.tap()

        let row = app.staticTexts["Solving a Quadratic Equation"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Live Companion · 1 equation"].waitForExistence(timeout: 5))
        row.tap()

        let card = app.otherElements["live.math.card"].firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 6))
        Thread.sleep(forTimeInterval: 1.2)
        let detailShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        detailShot.name = "memory-math-detail"
        detailShot.lifetime = .keepAlways
        add(detailShot)

        let notesRow = app.buttons["Notes"].firstMatch
        if !notesRow.waitForExistence(timeout: 3) {
            app.swipeUp()
        }
        XCTAssertTrue(notesRow.waitForExistence(timeout: 5))
        notesRow.tap()
        XCTAssertTrue(app.otherElements["memory.notes.mathdoc"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.8)
        let notesShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        notesShot.name = "memory-math-notes"
        notesShot.lifetime = .keepAlways
        add(notesShot)

        app.navigationBars.buttons.element(boundBy: 0).tap()

        let transcriptRow = app.buttons["Transcript"].firstMatch
        if !transcriptRow.waitForExistence(timeout: 3) {
            app.swipeUp()
        }
        XCTAssertTrue(transcriptRow.waitForExistence(timeout: 5))
        transcriptRow.tap()
        XCTAssertTrue(app.otherElements["memory.transcript.mathdoc"].waitForExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 0.8)
        let transcriptShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        transcriptShot.name = "memory-math-transcript"
        transcriptShot.lifetime = .keepAlways
        add(transcriptShot)
    }

    func testProjectBriefAndStudyCardsRenderMathMLWithoutRawDollars() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--project-math-fixture"]
        app.launch()

        let projectsTab = app.buttons["Projects"].firstMatch
        XCTAssertTrue(projectsTab.waitForExistence(timeout: 10))
        projectsTab.tap()

        let projectCard = app.staticTexts["Solving y = x² − 8x + 15"].firstMatch
        XCTAssertTrue(projectCard.waitForExistence(timeout: 6))
        projectCard.tap()

        let studyButton = app.buttons["study.open"].firstMatch
        XCTAssertTrue(studyButton.waitForExistence(timeout: 6))
        Thread.sleep(forTimeInterval: 1.0)
        // Raw dollar LaTeX must NOT appear as plain StaticText on the Brief screen.
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "$y = x^2")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "\\frac")).firstMatch.exists)

        let briefShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        briefShot.name = "project-brief-math"
        briefShot.lifetime = .keepAlways
        add(briefShot)

        studyButton.tap()
        let reveal = app.buttons["study.reveal"].firstMatch
        XCTAssertTrue(reveal.waitForExistence(timeout: 5))
        reveal.tap()
        Thread.sleep(forTimeInterval: 1.0)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "$")).firstMatch.exists)

        let studyShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        studyShot.name = "project-study-card-math"
        studyShot.lifetime = .keepAlways
        add(studyShot)
    }

    func testCaptureTypedChatRendersInlineMathAndGraph() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--capture-math-fixture"]
        app.launch()

        let mathCard = app.otherElements["live.math.card"].firstMatch
        XCTAssertTrue(mathCard.waitForExistence(timeout: 8))
        let imageCard = app.otherElements["live.image.card"].firstMatch
        XCTAssertTrue(imageCard.waitForExistence(timeout: 8))
        // Must NOT pollute typed Capture chat with fake "Open project" cards.
        XCTAssertFalse(app.buttons["Open project"].exists)
        // Composer mode pills (Chat / Research / Task) must be present & interactive.
        XCTAssertTrue(app.buttons["capture.mode.chat"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["capture.mode.research"].exists)
        XCTAssertTrue(app.buttons["capture.mode.task"].exists)
        // 1-tap inline escalation chips on the latest graph turn.
        XCTAssertTrue(app.buttons["capture.escalate.steps"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["capture.escalate.project"].exists)
        XCTAssertTrue(app.buttons["capture.escalate.task"].exists)
        Thread.sleep(forTimeInterval: 1.0)

        let captureShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        captureShot.name = "capture-typed-math-and-graph"
        captureShot.lifetime = .keepAlways
        add(captureShot)
    }

    func testIPadShowsPersistentTalkLiveAffordancesEvenWithDraft() throws {
        continueAfterFailure = false
        let device = XCUIDevice.shared
        let originalOrientation = device.orientation
        defer { device.orientation = originalOrientation }

        device.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--live-camera-fixture"]
        app.launch()

        // Tap Trip Plan starter template so draft is non-empty (exact scenario from user screenshot)
        let tripPlan = app.buttons["capture.starter.trip-plan"].firstMatch
        if tripPlan.waitForExistence(timeout: 6) {
            tripPlan.tap()
        } else {
            let composer = app.descendants(matching: .any)["capture.composer"].firstMatch
            XCTAssertTrue(composer.waitForExistence(timeout: 8))
            composer.tap()
            composer.typeText("Destination:")
        }

        // Both persistent Live affordances and Clear button must remain visible with a non-empty draft!
        let headerLive = app.buttons["capture.live.header"].firstMatch
        XCTAssertTrue(headerLive.waitForExistence(timeout: 6))
        let orbLive = app.buttons["capture.live.orb"].firstMatch
        XCTAssertTrue(orbLive.waitForExistence(timeout: 6))
        XCTAssertTrue(app.buttons["capture.draft.clear"].waitForExistence(timeout: 5))

        let portraitShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        portraitShot.name = "ipad-capture-live-portrait"
        portraitShot.lifetime = .keepAlways
        add(portraitShot)

        device.orientation = .landscapeLeft
        Thread.sleep(forTimeInterval: 0.8)
        XCTAssertTrue(headerLive.exists)
        XCTAssertTrue(orbLive.exists)

        let landscapeShot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        landscapeShot.name = "ipad-capture-live-landscape"
        landscapeShot.lifetime = .keepAlways
        add(landscapeShot)

        // Verify tapping the orb "Talk live" CTA actually opens Live Companion!
        orbLive.tap()
        XCTAssertTrue(app.otherElements["live.preview"].firstMatch.waitForExistence(timeout: 6))
    }
}

@MainActor
final class ConversationTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws {
        continueAfterFailure = false
        app.launchArguments = ["--ui-testing"]
        app.launch()
    }

    private func send(_ message: String) {
        let composer = app.descendants(matching: .any)["capture.composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 8))
        composer.tap()
        composer.typeText(message)
        app.buttons["capture.send"].tap()
    }

    private func snapshot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testInlineDecisions() {
        send("Remind me to call Maya tomorrow, book a dive today at 2pm, and research kelp recovery.")
        let add = app.buttons["Add reminder"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Start research"].exists)
        XCTAssertTrue(app.buttons["Schedule"].exists)
        snapshot("Inline decisions")
        add.tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 5))
        app.tapMeekerTab("Today")
        XCTAssertTrue(app.staticTexts["Reminders"].waitForExistence(timeout: 5) || app.buttons["Reminders"].exists)
        XCTAssertFalse(app.buttons["Start research"].exists)
        XCTAssertFalse(app.buttons["Find time"].exists)
        snapshot("Today")
        app.tapMeekerTab("Capture")
        XCTAssertTrue(app.buttons["Start research"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Undo"].exists)
    }

    func testResolveConflict() {
        send("Schedule site visit tomorrow at 2pm.")
        XCTAssertTrue(app.buttons["Schedule"].waitForExistence(timeout: 6))
        app.buttons["Schedule"].tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 6))
        app.buttons["New conversation"].tap()
        send("Book a dive tomorrow at 2pm.")
        let find = app.buttons["Find time"]
        XCTAssertTrue(find.waitForExistence(timeout: 6))
        find.tap()
        let suggestion = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Schedule at ")).firstMatch
        XCTAssertTrue(suggestion.waitForExistence(timeout: 6))
        snapshot("Conflict")
        suggestion.tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 6))
        snapshot("Rescheduled")
    }

    func testCorrectOnePendingEvent() {
        send("Book a dive tomorrow at 2.")
        XCTAssertTrue(app.buttons["Schedule"].waitForExistence(timeout: 6))
        send("Actually, move the dive to 3.")
        XCTAssertTrue(app.staticTexts["Time updated below."].waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons.matching(identifier: "Schedule").count, 1)
        let newTime = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "3:00")).firstMatch
        snapshot("Time correction")
        XCTAssertTrue(newTime.waitForExistence(timeout: 5))
        app.buttons["Schedule"].tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 5))
        XCTAssertTrue(newTime.exists)
    }

    func testEditAndResume() {
        send("Remind me to call Maya tomorrow.")
        XCTAssertTrue(app.buttons["Edit"].waitForExistence(timeout: 6))
        app.buttons["Edit"].tap()
        XCTAssertTrue(app.buttons["Save"].waitForExistence(timeout: 6))
        snapshot("Edit reminder")
        let notes = app.descendants(matching: .any)["Notes"].firstMatch
        notes.tap()
        notes.typeText("Ask about tide charts")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Add reminder"].waitForExistence(timeout: 6))
        app.buttons["New conversation"].tap()
        app.tapMeekerTab("Memory")
        let session = app.buttons["memory.session"].firstMatch
        XCTAssertTrue(session.waitForExistence(timeout: 6))
        snapshot("Conversation archive")
        session.tap()
        let resume = app.buttons["Continue in Capture"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 6))
        resume.tap()
        XCTAssertTrue(app.buttons["Add reminder"].waitForExistence(timeout: 6))
        app.buttons["Edit"].tap()
        XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(
            format: "value == %@", "Ask about tide charts")).firstMatch.waitForExistence(timeout: 5))
    }

    func testCorrectMemoryFromAnswer() {
        send("My friend Jo lives in Jordan. Jo grows roses.")
        app.tapMeekerTab("Memory")
        let ask = app.textFields["Ask Memory"].firstMatch
        XCTAssertTrue(ask.waitForExistence(timeout: 6))
        ask.tap()
        ask.typeText("roses\n")
        let source = app.buttons["memory.session"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 6))
        source.tap()

        let edit = app.buttons["memory.edit"]
        XCTAssertTrue(edit.waitForExistence(timeout: 6))
        edit.tap()
        let replace = app.descendants(matching: .any)["Find and replace"].firstMatch
        XCTAssertTrue(replace.waitForExistence(timeout: 6))
        replace.tap()
        let find = app.textFields["memory.find"]
        XCTAssertTrue(find.waitForExistence(timeout: 5))
        find.tap()
        find.typeText("jo")
        let replacement = app.textFields["memory.replacement"]
        replacement.tap()
        replacement.typeText("June")
        app.buttons["memory.replace"].tap()
        let transcript = app.textViews["memory.transcript"]
        XCTAssertTrue(transcript.waitForExistence(timeout: 5))
        XCTAssertEqual(transcript.value as? String, "My friend June lives in Jordan. June grows roses.")
        snapshot("Corrected memory")
        app.buttons["memory.save"].tap()
        XCTAssertTrue(edit.waitForExistence(timeout: 6))

        app.navigationBars.buttons.firstMatch.tap()
        let corrected = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@", "memory.session", "June"
        )).firstMatch
        XCTAssertTrue(corrected.waitForExistence(timeout: 6))
        XCTAssertFalse(corrected.label.contains("Jo "))
    }

    func testPickerAppendsAndUndoesOnlyTheTemplate() {
        let composer = app.descendants(matching: .any)["capture.composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 8))
        let text = "Original field notes"
        composer.tap()
        composer.typeText(text)
        app.buttons["Add to conversation"].firstMatch.tap()
        let picker = app.buttons["Choose a template"].firstMatch
        XCTAssertTrue(picker.waitForExistence(timeout: 6))
        picker.tap()
        let first = app.buttons["capture.picker.brain-dump"].firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 6))
        snapshot("Template chooser")
        first.tap()
        let undo = app.buttons["capture.starter.undo"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 8))
        XCTAssertEqual(composer.value as? String, text + "\nTop priorities right now: ")
        XCTAssertEqual(app.buttons["capture.send"].firstMatch.label, "Send message")
        snapshot("Template appended")
        undo.tap()
        let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", text), object: composer)
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed)
        XCTAssertFalse(undo.exists)
    }

    func testWideCaptureStarters() throws {
        let composer = app.descendants(matching: .any)["capture.composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 8))
        try XCTSkipUnless(app.frame.width >= 760, "Requires the wide Capture layout")
        let outline = app.buttons["capture.starter.project-outline"].firstMatch
        XCTAssertTrue(outline.waitForExistence(timeout: 6))
        snapshot("Capture starters")
        outline.tap()
        let undo = app.buttons["capture.starter.undo"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 6))
        XCTAssertEqual(composer.value as? String, "Project goal: \nMilestones: \nNext steps: ")
        snapshot("Editable project outline")
        composer.tap()
        composer.typeText("Site visit")
        XCTAssertTrue(undo.waitForNonExistence(timeout: 5))
        XCTAssertTrue((composer.value as? String)?.contains("Site visit") == true)
        XCTAssertEqual(app.buttons["capture.send"].firstMatch.label, "Send message")
    }

    func testWideStarterShortcut() throws {
        let meeting = app.buttons["capture.starter.meeting-notes"].firstMatch
        let composer = app.descendants(matching: .any)["capture.composer"].firstMatch
        XCTAssertTrue(composer.waitForExistence(timeout: 8))
        try XCTSkipUnless(app.frame.width >= 760, "Requires the wide Capture layout")
        XCTAssertTrue(meeting.waitForExistence(timeout: 6))
        app.typeKey("2", modifierFlags: [.command, .option])
        let undo = app.buttons["capture.starter.undo"].firstMatch
        XCTAssertTrue(undo.waitForExistence(timeout: 6))
        XCTAssertTrue((composer.value as? String)?.hasPrefix("Meeting notes") == true)
        _ = app.keyboards.firstMatch.waitForExistence(timeout: 2)
        snapshot("Meeting notes by keyboard")
        undo.tap()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 6))
        XCTAssertEqual(app.buttons["capture.send"].firstMatch.label, "Talk live")
    }

    func testSketchForProject() {
        let add = app.buttons["Add to conversation"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        let attach = app.buttons["Attach a source"].firstMatch
        XCTAssertTrue(attach.waitForExistence(timeout: 6))
        attach.tap()
        let photo = app.segmentedControls.buttons["Photo"].firstMatch
        XCTAssertTrue(photo.waitForExistence(timeout: 6))
        photo.tap()
        let open = app.buttons["photo.sketch"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 6))
        open.tap()

        let canvas = app.descendants(matching: .any).matching(identifier: "sketch.canvas").firstMatch
        let preview = app.buttons["sketch.preview"].firstMatch
        XCTAssertTrue(canvas.waitForExistence(timeout: 8))
        XCTAssertFalse(preview.isEnabled)
        let start = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.3))
        let end = canvas.coordinate(withNormalizedOffset: CGVector(dx: 0.72, dy: 0.62))
        start.press(forDuration: 0.08, thenDragTo: end, withVelocity: 360, thenHoldForDuration: 0.05)
        XCTAssertTrue(preview.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        let undo = app.buttons["Undo stroke"].firstMatch
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        undo.tap()
        XCTAssertTrue(preview.wait(for: \.isEnabled, toEqual: false, timeout: 6))
        let redo = app.buttons["Redo stroke"].firstMatch
        XCTAssertTrue(redo.wait(for: \.isEnabled, toEqual: true, timeout: 5))
        redo.tap()
        XCTAssertTrue(preview.wait(for: \.isEnabled, toEqual: true, timeout: 6))
        preview.tap()
        let edit = app.buttons["sketch.edit"].firstMatch
        XCTAssertTrue(edit.waitForExistence(timeout: 8))
        edit.tap()
        XCTAssertTrue(preview.waitForExistence(timeout: 6))
        XCTAssertTrue(preview.isEnabled)
        preview.tap()
        let use = app.buttons["sketch.use"].firstMatch
        XCTAssertTrue(use.waitForExistence(timeout: 8))
        use.tap()
        let remove = app.buttons["Remove"].firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 8))
        let dimensions = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "×")).firstMatch
        XCTAssertTrue(dimensions.waitForExistence(timeout: 4))
        let pixels = dimensions.label.prefix { $0 != "·" }.filter { $0.isNumber || $0 == "×" }
        XCTAssertEqual(String(pixels), "1440×1920")
        snapshot("Sketch ready for review")
        remove.tap()
        XCTAssertTrue(remove.waitForNonExistence(timeout: 6))
        XCTAssertTrue(open.exists)
    }

    func testCaptureToolsAndDraft() {
        let tools = app.buttons["Add to conversation"]
        XCTAssertTrue(tools.waitForExistence(timeout: 8))
        tools.tap()
        XCTAssertTrue(app.buttons["Attach a source"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Photo library"].exists)
        snapshot("Capture tools")
        app.buttons["Attach a source"].tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 6))
        snapshot("Import source")
        cancel.tap()
        let composer = app.descendants(matching: .any)["capture.composer"].firstMatch
        composer.tap()
        composer.typeText("Unsent note about the tide")
        app.buttons["New conversation"].tap()
        app.tapMeekerTab("Memory")
        let row = app.buttons["memory.session"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 6))
        row.tap()
        let resume = app.buttons["Continue in Capture"].firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["memory.edit"].exists)
        resume.tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 6))
        XCTAssertEqual(composer.value as? String, "Unsent note about the tide")
        XCTAssertFalse(app.buttons["Add reminder"].exists)
    }

    func testAppearanceSurvivesRelaunchAndResets() {
        func openAppearance() {
            let settings = app.buttons["capture.settings"]
            XCTAssertTrue(settings.waitForExistence(timeout: 12))
            settings.tap()
            let appearance = app.buttons["Appearance"].firstMatch
            XCTAssertTrue(appearance.waitForExistence(timeout: 6))
            appearance.tap()
            XCTAssertTrue(app.buttons["accent.iris"].waitForExistence(timeout: 6))
        }

        openAppearance()
        app.buttons["Dark"].tap()
        app.buttons["accent.iris"].tap()
        let rounded = app.buttons["type.rounded"]
        if !rounded.isHittable { app.swipeUp() }
        rounded.tap()
        snapshot("Appearance dark")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["capture.settings"].waitForExistence(timeout: 12))
        snapshot("Capture dark")
        openAppearance()
        XCTAssertTrue(app.buttons["accent.iris"].isSelected)
        XCTAssertTrue(app.buttons["Dark"].isSelected)
        if !rounded.isHittable { app.swipeUp() }
        XCTAssertTrue(rounded.isSelected)
        let reset = app.buttons["Reset appearance"]
        if !reset.isHittable { app.swipeUp() }
        reset.tap()
        XCTAssertTrue(app.buttons["type.system"].isSelected)
        if !app.buttons["accent.amber"].isHittable { app.swipeDown() }
        XCTAssertTrue(app.buttons["accent.amber"].isSelected)
        XCTAssertTrue(app.segmentedControls.buttons["System"].isSelected)
    }

    func testStorageRecovery() {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--unavailable-at-launch"]
        app.launch()
        let retry = app.buttons["storage.retry"].firstMatch
        let field = app.descendants(matching: .any)["capture.composer"].firstMatch
        XCTAssertTrue(retry.waitForExistence(timeout: 10))
        XCTAssertFalse(field.exists)
        snapshot("Storage recovery")
        retry.tap()
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        XCTAssertFalse(retry.exists)
    }

    private func signOutFromFixture(blocked: Bool) {
        app.terminate()
        app.launchArguments = ["--ui-testing", "--storage-account-fixture", "--open-url", "meeker://settings"]
        if blocked { app.launchArguments.append("--unavailable-at-sign-out") }
        app.launch()
        let account = app.buttons["settings.profile"].firstMatch
        XCTAssertTrue(account.waitForExistence(timeout: 10))
        account.tap()
        let signOut = app.buttons["Sign out"].firstMatch
        XCTAssertTrue(signOut.waitForExistence(timeout: 8))
        signOut.tap()
        let confirm = app.buttons["This device only"].firstMatch
        XCTAssertTrue(confirm.waitForExistence(timeout: 6))
        confirm.tap()
    }

    func testFailedSignOutKeepsCurrentAccount() {
        signOutFromFixture(blocked: true)
        let alert = app.alerts.firstMatch
        XCTAssertTrue(alert.waitForExistence(timeout: 8))
        XCTAssertTrue(alert.staticTexts["Couldn’t sign out"].firstMatch.exists)
        snapshot("Account retained")
        alert.buttons["OK"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Sign out"].firstMatch.waitForExistence(timeout: 6))
        XCTAssertTrue(app.staticTexts["fixture@example.invalid"].firstMatch.exists)
    }

    func testSignOutAfterSaving() {
        signOutFromFixture(blocked: false)
        XCTAssertTrue(app.buttons["Sign in with Google"].firstMatch.waitForExistence(timeout: 8))
        XCTAssertFalse(app.buttons["Sign out"].firstMatch.exists)
    }

    func testFindSettingsByFeature() {
        let settings = app.buttons["capture.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 12))
        settings.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        snapshot("Settings overview")
        field.tap()
        field.typeText("morningz")
        XCTAssertTrue(app.descendants(matching: .any)["settings.noResults"].firstMatch.waitForExistence(timeout: 5))
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        let notifications = app.buttons["Notifications"].firstMatch
        XCTAssertTrue(notifications.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Apple apps"].exists)
        notifications.tap()
        XCTAssertTrue(app.navigationBars["Notifications"].waitForExistence(timeout: 6))
        snapshot("Morning brief settings")
    }

    func testReturnToCaptureDraft() {
        let field = app.descendants(matching: .any)["capture.composer"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        let draft = "Mint"
        field.tap()
        field.typeText(draft)
        XCUIDevice.shared.press(.home)
        XCTAssertTrue(app.wait(for: .runningBackground, timeout: 5) || app.state == .runningBackgroundSuspended)
        app.activate()
        XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 8))
        XCTAssertEqual(field.value as? String, draft)
        field.tap()
        field.typeText(" tea")
        XCTAssertEqual(field.value as? String, draft + " tea")
    }

    func testFindLiveActivityPrivacy() {
        let settings = app.buttons["capture.settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 12))
        settings.tap()
        let field = app.searchFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 8))
        field.tap()
        field.typeText("transcript LIVE")
        let privacy = app.buttons["Privacy"].firstMatch
        XCTAssertTrue(privacy.waitForExistence(timeout: 6))
        XCTAssertFalse(app.buttons["Widgets & Siri"].exists)
        XCTAssertFalse(app.buttons["Voice & recording"].exists)
        snapshot("Transcript search")
        privacy.tap()
        XCTAssertTrue(app.navigationBars["Privacy"].waitForExistence(timeout: 6))
        let preview = app.switches.matching(NSPredicate(
            format: "label CONTAINS[c] 'Show transcript in Live Activities'")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 6))
        XCTAssertTrue(app.switches["privacy.switcher"].firstMatch.waitForExistence(timeout: 5))
        snapshot("Recording privacy")
    }

    func testAccountAndDestinations() {
        let profile = app.buttons["capture.settings"]
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        snapshot("Capture")
        profile.tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        snapshot("Settings")
        app.buttons["Done"].tap()
        app.tapMeekerTab("Projects")
        XCTAssertTrue(app.staticTexts["Projects"].waitForExistence(timeout: 5))
        snapshot("Projects")
        app.tapMeekerTab("Memory")
        XCTAssertTrue(app.staticTexts["Memory"].waitForExistence(timeout: 5))
        snapshot("Memory")
    }
}

@MainActor
final class CaptureAttachmentUITests: XCTestCase {
    func testCaptureStagedPDFChipsAndLiveArtifactBadge() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--ui-testing", "--capture-attachment-fixture"]
        app.launch()

        let attachmentsBar = app.descendants(matching: .any)["capture.attachments.bar"].firstMatch
        XCTAssertTrue(attachmentsBar.waitForExistence(timeout: 10), app.debugDescription)

        let chip1 = app.descendants(matching: .any)["capture.attachment.Quarterly-Outlook.pdf"].firstMatch
        let chip2 = app.descendants(matching: .any)["capture.attachment.Appendix-Charts.pdf"].firstMatch
        XCTAssertTrue(chip1.waitForExistence(timeout: 5))
        XCTAssertTrue(chip2.waitForExistence(timeout: 5))

        // Send button must be immediately ready to create a project even before typing.
        let send = app.buttons["capture.send"]
        XCTAssertTrue(send.waitForExistence(timeout: 5))
        XCTAssertEqual(send.label, "Create project from attachments")

        // Initial plan badge defaults to "New project".
        XCTAssertTrue(app.staticTexts["New project"].waitForExistence(timeout: 5))

        // Typing a slide deck prompt updates the live plan badge immediately.
        let field = app.descendants(matching: .any)["capture.composer"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.tap()
        field.typeText("create a 10-slide keynote deck based on these pdfs")
        XCTAssertTrue(app.staticTexts["New project · 10-slide deck"].waitForExistence(timeout: 5), app.debugDescription)

        // Removing a single PDF chip keeps the remaining PDF staged.
        let removeAppendix = app.buttons["Remove Appendix-Charts.pdf"]
        XCTAssertTrue(removeAppendix.waitForExistence(timeout: 5))
        removeAppendix.tap()
        XCTAssertTrue(chip2.waitForNonExistence(timeout: 5))
        XCTAssertTrue(chip1.exists)

        // Clearing all staged attachments dismisses the attachment bar and restores composer mode chips.
        let clear = app.buttons["capture.attachments.clear"]
        XCTAssertTrue(clear.waitForExistence(timeout: 5))
        clear.tap()
        XCTAssertTrue(attachmentsBar.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.buttons["capture.mode.chat"].waitForExistence(timeout: 5))
    }
}
