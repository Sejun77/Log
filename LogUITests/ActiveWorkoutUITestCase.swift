import XCTest

/// Shared steps for UI tests that run inside an active workout.
class ActiveWorkoutUITestCase: XCTestCase {

    var app: XCUIApplication!
    private var launchArguments: [String] = []

    override func tearDown() {
        app = nil
        super.tearDown()
    }

    /// Closes the rest screen if it is up. The rest keeps running.
    @discardableResult
    func closeRest(within timeout: TimeInterval = 2) -> Bool {
        let title = app.staticTexts["Rest"].firstMatch
        guard title.waitForExistence(timeout: timeout) else { return false }
        app.buttons["Close"].firstMatch.tap()
        return true
    }

    func launch(_ arguments: [String]) {
        launchArguments = arguments
        app = XCUIApplication()
        app.launchArguments = arguments + ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 60))
        allowNotificationsIfAsked()
    }

    func allowNotificationsIfAsked() {
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
    }

    var endButton: XCUIElement { app.navigationBars.buttons["End"].firstMatch }
    var startRow: XCUIElement { app.buttons["startWorkoutFromRoutineRow"].firstMatch }

    func discardSessionLeftByPreviousTest() {
        guard !startRow.waitForExistence(timeout: 20) else { return }
        // It opens by itself, perhaps with its rest on top.
        closeRest()
        resumeWorkout()
        closeRest()
        endButton.tap()
        app.buttons["Discard Workout"].firstMatch.tap()
        XCTAssertTrue(startRow.waitForExistence(timeout: 20))
        // That launch kept the earlier test's data. The next one starts clean,
        // with the routine this test asked for.
        let arguments = launchArguments
        app.terminate()
        launch(arguments)
        XCTAssertTrue(startRow.waitForExistence(timeout: 20))
    }

    func resumeWorkout() {
        if endButton.waitForExistence(timeout: 5) { return }
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume workout'")).firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 30))
        resume.tap()
        XCTAssertTrue(endButton.waitForExistence(timeout: 30))
    }

    func startWorkout() {
        startRow.tap()
        let viaEditor = app.buttons["startWorkoutFromEditor"].firstMatch
        if viaEditor.waitForExistence(timeout: 5) { viaEditor.tap() }
        let begin = app.navigationBars.buttons["Start Workout"].firstMatch
        XCTAssertTrue(begin.waitForExistence(timeout: 30))
        wait(for: [expectation(for: NSPredicate(format: "isEnabled == true"), evaluatedWith: begin)], timeout: 30)
        begin.tap()
        allowNotificationsIfAsked()
        XCTAssertTrue(endButton.waitForExistence(timeout: 30))
    }

    var unfinishedAlert: XCUIElement { app.alerts["Some exercises are unfinished"].firstMatch }

    /// Finish was tapped with exercises left to do: checks the counts, then
    /// finishes anyway.
    func finishAnyway(partial: Int, skipped: Int, line: UInt = #line) {
        assertUnfinishedAlert(partial: partial, skipped: skipped, line: line)
        unfinishedAlert.buttons["Finish Anyway"].tap()
    }

    func assertUnfinishedAlert(partial: Int, skipped: Int, line: UInt = #line) {
        XCTAssertTrue(unfinishedAlert.waitForExistence(timeout: 10), "No alert.", line: line)
        let labels = unfinishedAlert.staticTexts.allElementsBoundByIndex.map(\.label)
        XCTAssertTrue(
            labels.contains("Partially completed: \(partial)\nSkipped: \(skipped)"), "\(labels)", line: line)
    }

    /// Logs one of the plan's sets and opens the workout's record.
    func finishAndOpenHistory() {
        tapVisible(app.buttons["Log"].firstMatch)
        app.buttons["Next"].firstMatch.tap()
        let finish = app.buttons["Finish"].firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 10))
        finish.tap()
        XCTAssertTrue(unfinishedAlert.waitForExistence(timeout: 10))
        shot("finish")
        unfinishedAlert.buttons["Finish Anyway"].tap()
        let only = app.buttons["Finish This Workout Only"].firstMatch
        if only.waitForExistence(timeout: 5) { only.tap() }
        let history = app.tabBars.buttons["History"]
        XCTAssertTrue(history.waitForExistence(timeout: 30))
        history.tap()
        shot("history list")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Plan Fixture'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        tapVisible(row)
        XCTAssertTrue(app.staticTexts["Planned effort"].firstMatch.waitForExistence(timeout: 20))
    }

    func text(_ label: String) -> XCUIElement { app.staticTexts[label].firstMatch }

    func tapVisible(_ element: XCUIElement) {
        for _ in 0..<8 where !(element.exists && element.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.exists)
        element.tap()
    }

    func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
