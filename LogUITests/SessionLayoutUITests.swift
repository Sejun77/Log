import XCTest

/// Jump, reorder, skip and finish (P5), add and remove (P6) inside an active
/// workout, as seen on screen.
///
/// Launches with `--ui-testing`, which WIPES THE STORE, so every test skips
/// itself anywhere but a Simulator. The routine comes from `UITestFixtures`:
/// Bench 2 · Superset [Row 2, Curl 2] · Squat 1.
final class SessionLayoutUITests: ActiveWorkoutUITestCase {

    override func setUpWithError() throws {
        try super.setUpWithError()
        #if !targetEnvironment(simulator)
        throw XCTSkip("--ui-testing wipes the store: Simulator only.")
        #else
        continueAfterFailure = false
        launch(["--ui-testing", "--ui-test-session-layout"])
        discardSessionLeftByPreviousTest()
        startWorkout()
        #endif
    }

    // MARK: - Tests

    /// Reordering keeps the exercise on screen, its sets and the running rest;
    /// the superset moves as one; Cancel changes nothing; a relaunch keeps it.
    func test_reorderKeepsTheExerciseSetsAndRest() {
        logSet()
        XCTAssertTrue(closeRest(within: 5), "Bench's rest didn't start.")
        let before = restSeconds()

        choose("Reorder Exercises")
        shot("reorder sheet")
        drag("Fixture Squat", above: "Fixture Bench")
        app.navigationBars.buttons["Cancel"].tap()
        assertOn("Exercise 1 of 3")

        choose("Reorder Exercises")
        drag("Fixture Row", above: "Fixture Bench")
        shot("superset dragged")
        app.navigationBars.buttons["Save"].tap()
        assertOn("Exercise 2 of 3")
        XCTAssertTrue(text("Fixture Bench").exists)
        let after = restSeconds()
        XCTAssertTrue(after < before && after > before - 90, "\(before) then \(after)")
        shot("reordered, rest running")

        choose("Jump to Exercise")
        XCTAssertEqual(rowOrder(), ["Fixture Row", "Fixture Curl", "Fixture Bench", "Fixture Squat"])
        XCTAssertTrue(row("Fixture Bench").label.contains("1/2"), row("Fixture Bench").label)
        shot("jump sheet")
        app.navigationBars.buttons["Close"].tap()

        relaunch()
        assertOn("Exercise 2 of 3")
        choose("Jump to Exercise")
        XCTAssertEqual(rowOrder(), ["Fixture Row", "Fixture Curl", "Fixture Bench", "Fixture Squat"])
        XCTAssertTrue(row("Fixture Bench").label.contains("1/2"))
    }

    /// Jumping keeps a skipped exercise skipped; logging a set unskips it.
    func test_skippingIsReversibleAndLoggingUnskips() {
        choose("Skip Exercise")
        XCTAssertTrue(skippedLabel.waitForExistence(timeout: 5))
        assertOn("Exercise 1 of 3")
        shot("skipped")
        choose("Unskip Exercise")
        XCTAssertTrue(skippedLabel.waitForNonExistence(timeout: 5))
        choose("Skip Exercise")

        choose("Jump to Exercise")
        row("Fixture Squat").tap()
        assertOn("Exercise 3 of 3")
        XCTAssertFalse(skippedLabel.exists)
        choose("Jump to Exercise")
        XCTAssertTrue(row("Fixture Bench").label.contains("Skipped"))
        row("Fixture Bench").tap()
        assertOn("Exercise 1 of 3")
        XCTAssertTrue(skippedLabel.exists, "Jumping unskipped it.")

        relaunch()
        XCTAssertTrue(skippedLabel.waitForExistence(timeout: 5), "A relaunch unskipped it.")
        logSet()
        closeRest(within: 5)
        XCTAssertTrue(skippedLabel.waitForNonExistence(timeout: 5), "Logging didn't unskip it.")
        shot("logging unskips")
    }

    /// A skipped member doesn't block the superset, and jumping to the
    /// superset lands on its current round.
    func test_supersetRoundsWithASkippedMember() {
        choose("Jump to Exercise")
        row("Fixture Row").swipeLeft()
        app.buttons["Skip"].firstMatch.tap()
        XCTAssertTrue(waitForLabel(row("Fixture Row"), containing: "Skipped"))
        shot("skipped from the list")
        app.buttons["Go to Current Round"].firstMatch.tap()
        assertOn("Superset 2 of 3")
        XCTAssertFalse(skippedLabel.exists, "Should be on Curl.")
        logSet()
        XCTAssertTrue(closeRest(within: 5), "The round's rest waited for the skipped member.")
        XCTAssertLessThanOrEqual(restSeconds(), 200)
        shot("curl without row")
    }

    /// A new set's rest replaces the running one, and Finish works from the
    /// first exercise; History keeps the session's order.
    func test_finishFromAnyExerciseRecordsTheOrder() {
        choose("Reorder Exercises")
        drag("Fixture Squat", above: "Fixture Bench")
        app.navigationBars.buttons["Save"].tap()
        assertOn("Exercise 2 of 3")
        choose("Jump to Exercise")
        row("Fixture Squat").tap()
        assertOn("Exercise 1 of 3")
        logSet()
        closeRest(within: 5)

        choose("Finish Workout")
        shot("finish from the first exercise")
        app.buttons["Finish"].firstMatch.tap()
        let history = app.tabBars.buttons["History"]
        XCTAssertTrue(history.waitForExistence(timeout: 30))
        history.tap()
        let workout = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Layout Fixture'")).firstMatch
        XCTAssertTrue(workout.waitForExistence(timeout: 20))
        tapVisible(workout)
        XCTAssertTrue(text("Fixture Squat").waitForExistence(timeout: 20))
        shot("history")
        XCTAssertTrue(text("Fixture Bench").exists)
        XCTAssertLessThan(text("Fixture Squat").frame.minY, text("Fixture Bench").frame.minY)
    }

    /// Added from inside a superset: offered after it, opened in the full
    /// editor, shown next, with the rest still running; a relaunch keeps it.
    func test_addingAnExerciseAndEditingItsPlan() {
        logSet()
        XCTAssertTrue(closeRest(within: 5))
        let before = restSeconds()
        app.buttons["Next"].firstMatch.tap()
        assertOn("Superset 2 of 3")

        pickToAdd("Fixture Squat")
        let suggested = positionRow("After Fixture Row + Fixture Curl")
        XCTAssertTrue(suggested.isSelected, "Not offered after the superset.")
        XCTAssertTrue(suggested.label.contains("Current exercise"), suggested.label)
        XCTAssertFalse(app.buttons["After Fixture Row"].exists)
        shot("position")
        app.switches["Edit Plan After Adding"].firstMatch.switches.firstMatch.tap()
        app.navigationBars.buttons["Add"].tap()

        let sets = app.steppers["Sets: 3"].firstMatch
        XCTAssertTrue(sets.waitForExistence(timeout: 10), "The plan editor didn't open.")
        sets.buttons.element(boundBy: 1).tap()
        shot("editing the added plan")
        app.navigationBars.buttons["Save"].firstMatch.tap()
        assertOn("Exercise 3 of 4")
        XCTAssertTrue(text("Fixture Squat").exists)
        XCTAssertTrue(text("Logged 0/4 sets").waitForExistence(timeout: 5))
        XCTAssertLessThan(restSeconds(), before)
        shot("added")

        relaunch()
        assertOn("Exercise 3 of 4")
        XCTAssertTrue(text("Logged 0/4 sets").waitForExistence(timeout: 5))
        choose("Jump to Exercise")
        XCTAssertEqual(
            rowOrder(),
            ["Fixture Bench", "Fixture Row", "Fixture Curl", "Fixture Squat", "Fixture Squat"])
    }

    /// Cancel adds nothing. Only an added exercise without logged sets can be
    /// removed, and a removed one isn't in History.
    func test_removingAnAddedExercise() {
        pickToAdd("Fixture Row")
        app.navigationBars.buttons.element(boundBy: 0).tap()  // back to the list
        let search = app.searchFields.firstMatch
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        // Close the search, which hides Cancel: the button right of the field.
        search.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
            .withOffset(CGVector(dx: 30, dy: 0)).tap()
        app.navigationBars.buttons["Cancel"].firstMatch.tap()
        assertOn("Exercise 1 of 3")
        app.buttons["sessionExerciseMenu"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Skip Exercise"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Remove Exercise"].exists, "Offered for the routine's exercise.")
        shot("menu, routine exercise")
        app.buttons["Skip Exercise"].firstMatch.tap()

        pickToAdd("Fixture Row")
        app.navigationBars.buttons["Add"].tap()
        assertOn("Exercise 2 of 4")
        choose("Remove Exercise")
        shot("remove confirmation")
        app.buttons["Remove"].firstMatch.tap()
        assertOn("Superset 2 of 3")

        pickToAdd("Fixture Curl")
        positionRow("At the Beginning").tap()
        app.navigationBars.buttons["Add"].tap()
        assertOn("Exercise 1 of 4")
        logSet()
        closeRest(within: 5)
        for _ in 0..<3 { app.swipeDown() }
        app.buttons["sessionExerciseMenu"].firstMatch.tap()
        let remove = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Remove Exercise'")).firstMatch
        XCTAssertTrue(remove.waitForExistence(timeout: 5))
        XCTAssertFalse(remove.isEnabled, "A logged exercise could be removed.")
        shot("menu, logged exercise")
        app.buttons["Jump to Exercise"].firstMatch.tap()
        app.navigationBars.buttons["Close"].firstMatch.tap()

        pickToAdd("Fixture Bench")
        app.navigationBars.buttons["Add"].tap()
        assertOn("Exercise 2 of 5")
        app.buttons["Back"].firstMatch.tap()
        choose("Jump to Exercise")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Fixture Bench, Logged'")).firstMatch.swipeLeft()
        shot("swipe to remove")
        app.buttons["Remove"].firstMatch.tap()
        XCTAssertTrue(waitForRows(5))
        app.navigationBars.buttons["Close"].tap()
        assertOn("Exercise 1 of 4")

        relaunch()
        assertOn("Exercise 1 of 4")
        choose("Finish Workout")
        app.buttons["Finish"].firstMatch.tap()
        let history = app.tabBars.buttons["History"]
        XCTAssertTrue(history.waitForExistence(timeout: 30))
        history.tap()
        let workout = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Layout Fixture'")).firstMatch
        XCTAssertTrue(workout.waitForExistence(timeout: 20))
        tapVisible(workout)
        XCTAssertTrue(text("Fixture Curl").waitForExistence(timeout: 20))
        shot("history top")
        XCTAssertLessThan(text("Fixture Curl").frame.minY, text("Fixture Bench").frame.minY)
        app.swipeUp()
        shot("history lower")
    }

    // MARK: - Helpers

    private func pickToAdd(_ name: String) {
        choose("Add Exercise")
        let exercise = app.buttons[name].firstMatch
        XCTAssertTrue(app.navigationBars["Add Exercise"].waitForExistence(timeout: 5))
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText(name)
        XCTAssertTrue(exercise.waitForExistence(timeout: 5), name)
        exercise.tap()
        XCTAssertTrue(app.navigationBars[name].waitForExistence(timeout: 5))
    }

    private func positionRow(_ label: String) -> XCUIElement {
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5), label)
        return row
    }

    private func waitForRows(_ count: Int) -> Bool {
        for _ in 0..<10 {
            if rowOrder().count == count { return true }
            usleep(300_000)
        }
        return false
    }

    private var skippedLabel: XCUIElement { app.staticTexts["currentExerciseSkipped"].firstMatch }

    private func choose(_ item: String) {
        app.buttons["sessionExerciseMenu"].firstMatch.tap()
        let button = app.buttons[item].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 5), item)
        button.tap()
    }

    private func assertOn(_ position: String, line: UInt = #line) {
        XCTAssertTrue(text(position).waitForExistence(timeout: 5), position, line: line)
    }

    /// A row of the Jump sheet: its label is the name, then the progress.
    private func row(_ name: String) -> XCUIElement {
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name + ", Logged")).firstMatch
        _ = row.waitForExistence(timeout: 5)
        return row
    }

    private func rowOrder() -> [String] {
        let rows = app.buttons.matching(NSPredicate(format: "label CONTAINS ', Logged'"))
        _ = rows.firstMatch.waitForExistence(timeout: 5)
        return rows.allElementsBoundByIndex.map { $0.label.components(separatedBy: ",").first ?? "" }
    }

    private func drag(_ name: String, above target: String) {
        func handle(_ name: String) -> XCUICoordinate {
            let cell = app.cells.containing(NSPredicate(format: "label CONTAINS %@", name)).firstMatch
            XCTAssertTrue(cell.waitForExistence(timeout: 5), name)
            return cell.coordinate(withNormalizedOffset: CGVector(dx: 0.94, dy: 0.5))
        }
        handle(name).press(
            forDuration: 0.6,
            thenDragTo: handle(target).withOffset(CGVector(dx: 0, dy: -20)),
            withVelocity: .slow, thenHoldForDuration: 0.4)
    }

    private func logSet() {
        let log = app.buttons.matching(NSPredicate(format: "label == 'Log' AND isEnabled == true")).firstMatch
        tapVisible(log)
    }

    private func restSeconds() -> Int {
        let label = app.navigationBars.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Rest'")).firstMatch
        XCTAssertTrue(label.waitForExistence(timeout: 5), "No rest is running.")
        return Int(label.label.filter(\.isNumber)) ?? -1
    }

    private func waitForLabel(_ element: XCUIElement, containing text: String) -> Bool {
        let predicate = NSPredicate(format: "label CONTAINS %@", text)
        return XCTWaiter().wait(for: [expectation(for: predicate, evaluatedWith: element)], timeout: 5) == .completed
    }

    private func relaunch() {
        app.terminate()
        launch([])
        closeRest(within: 5)
        resumeWorkout()
        closeRest()
    }
}
