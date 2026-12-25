import XCTest

/// The full plan editor inside an active workout (P4): what it saves, cancels
/// and refuses, as seen on screen.
///
/// Launches with `--ui-testing`, which WIPES THE STORE, so every test skips
/// itself anywhere but a Simulator. The routine comes from `UITestFixtures`.
final class PlanEditorTests: XCTestCase {

    private var app: XCUIApplication!

    override func setUpWithError() throws {
        try super.setUpWithError()
        #if !targetEnvironment(simulator)
        throw XCTSkip("--ui-testing wipes the store: Simulator only.")
        #else
        continueAfterFailure = false
        launch(["--ui-testing", "--ui-test-plan-editor"])
        discardSessionLeftByPreviousTest()
        startWorkout()
        #endif
    }

    override func tearDown() {
        app = nil
        super.tearDown()
    }

    // MARK: - Tests

    /// Cancel discards; Save reaches the workout, survives a later quick edit
    /// and a relaunch, and is what History records.
    func test_editsAreCancelledSavedResumedAndRecorded() {
        openFullEditor()
        step("Sets: 3", up: true)
        XCTAssertTrue(stepper("Sets: 4").exists)
        app.navigationBars.buttons["Cancel"].tap()
        shot("cancelled")
        XCTAssertTrue(app.navigationBars["Edit Plan"].waitForExistence(timeout: 5))
        for _ in 0..<3 { app.swipeDown(velocity: .slow) }
        XCTAssertTrue(stepper("Sets: 3").waitForExistence(timeout: 5), "Cancel kept an edit.")

        tapVisible(app.buttons["editFullPlan"].firstMatch)
        XCTAssertTrue(stepper("Sets: 3").waitForExistence(timeout: 10))
        step("Sets: 3", up: true)

        tapRow("Effort,")
        app.buttons["Progression"].firstMatch.tap()
        step("End RIR: 2", up: false)
        XCTAssertTrue(stepper("End RIR: 1.5").waitForExistence(timeout: 5))
        shot("effort progression")

        tapRow("Warmup")
        app.navigationBars.buttons["plus"].orAdd(app).tap()
        XCTAssertTrue(app.navigationBars["Add Warmup Step"].waitForExistence(timeout: 5))
        app.navigationBars["Add Warmup Step"].buttons["Add"].tap()
        XCTAssertTrue(app.buttons["warmupStepRow_2"].waitForExistence(timeout: 5))
        shot("warm-ups")
        app.navigationBars["Warmup"].buttons.firstMatch.tap()

        tapRow("Techniques")
        app.navigationBars.buttons["plus"].orAdd(app).tap()
        let failure = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Rest-Pause'")).firstMatch
        XCTAssertTrue(failure.waitForExistence(timeout: 5))
        shot("technique picker")
        failure.tap()
        XCTAssertTrue(text("Rest-Pause").waitForExistence(timeout: 5))
        app.navigationBars["Techniques"].buttons.firstMatch.tap()

        app.navigationBars.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(planCard(startingWith: "4 sets").waitForExistence(timeout: 10), "Save didn't return to the workout.")
        XCTAssertTrue(text("W3").exists)
        shot("workout after save")

        // A quick edit leaves the full edit alone, and reopening shows both.
        openQuickEditor()
        step("Max: 10", up: true)
        tapVisible(app.buttons["editFullPlan"].firstMatch)
        XCTAssertTrue(stepper("Rep max: 11").waitForExistence(timeout: 10))
        XCTAssertTrue(stepper("Sets: 4").exists)
        XCTAssertTrue(stepper("End RIR: 1.5").exists)
        shot("reopened")
        tapRow("Warmup")
        XCTAssertTrue(app.buttons["warmupStepRow_2"].waitForExistence(timeout: 5))
        app.navigationBars["Warmup"].buttons.firstMatch.tap()
        tapRow("Techniques")
        XCTAssertTrue(text("Rest-Pause").waitForExistence(timeout: 5))
        XCTAssertTrue(text("Drop Set").exists)
        shot("reopened techniques")
        app.navigationBars["Techniques"].buttons.firstMatch.tap()
        app.navigationBars.buttons["Cancel"].tap()
        app.navigationBars.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(text("W3").waitForExistence(timeout: 5))

        // Cold resume.
        app.terminate()
        launch([])
        resumeWorkout()
        XCTAssertTrue(planCard(startingWith: "4 sets · 8–11 reps").waitForExistence(timeout: 30))
        XCTAssertTrue(text("W3").exists)
        shot("cold resume")

        finishAndOpenHistory()
        XCTAssertTrue(app.staticTexts["RIR 2 → 1.5"].firstMatch.exists)
        shot("history")
        app.swipeUp(velocity: .slow)
        shot("history, further down")
    }

    /// Logged work can't be edited out of the plan, and the editor says why.
    func test_loggedSetsLimitTheEditor() {
        for name in ["W1"] {
            let row = app.cells.containing(.staticText, identifier: name).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10))
            row.buttons.firstMatch.tap()
        }
        for _ in 0..<3 { tapVisible(app.buttons["Log"].firstMatch) }
        tapVisible(app.buttons["Log Drop"].firstMatch)
        shot("logged work")
        for _ in 0..<4 { app.swipeDown() }

        openQuickEditor()
        step("Sets: 3", up: false)
        step("Sets: 3", up: true)
        XCTAssertTrue(app.staticTexts["Sets you’ve logged stay in the plan. Undo a logged set to remove it."].exists)
        XCTAssertTrue(app.staticTexts["To add sets after a logged drop set, use Edit Full Plan."].exists)
        shot("quick editor limits")

        tapVisible(app.buttons["editFullPlan"].firstMatch)
        let sets = stepper("Sets: 3")
        XCTAssertTrue(sets.waitForExistence(timeout: 10))
        step("Sets: 3", up: false)
        XCTAssertTrue(sets.exists, "A logged set was removed.")
        step("Sets: 3", up: true)
        XCTAssertTrue(stepper("Sets: 4").waitForExistence(timeout: 5), "Sets can be added here.")
        step("Sets: 4", up: false)
        shot("full editor limits")

        tapRow("Warmup")
        XCTAssertTrue(app.staticTexts["Logged warm-up steps can’t be changed, moved or deleted. Undo them first."].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["warmupStepRow_0"].isEnabled)
        XCTAssertTrue(app.buttons["warmupStepRow_1"].isEnabled)
        app.buttons["warmupStepRow_0"].swipeLeft()
        XCTAssertFalse(app.buttons["Delete"].waitForExistence(timeout: 2))
        shot("logged warm-up")
        app.navigationBars["Warmup"].buttons.firstMatch.tap()

        tapRow("Techniques")
        let reason = app.staticTexts["Logged drops use this drop set. Undo them to remove it or its sets."]
        XCTAssertTrue(reason.waitForExistence(timeout: 5))
        text("Drop Set").swipeLeft()
        XCTAssertFalse(app.buttons["Delete"].waitForExistence(timeout: 2))
        text("Drop Set").tap()
        XCTAssertTrue(app.buttons["Set 3"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Set 3"].isEnabled)
        XCTAssertFalse(app.buttons["Clear"].isEnabled)
        XCTAssertTrue(reason.exists)
        shot("logged drop set")
    }

    func test_cardioSegmentsAreEditedAndShown() {
        app.buttons["Next"].firstMatch.tap()
        XCTAssertTrue(text("Fixture Run").waitForExistence(timeout: 10))
        openFullEditor()
        tapRow("Cardio Plan")
        let coolDown = app.buttons.matching(NSPredicate(format: "label BEGINSWITH[c] 'Cool'")).firstMatch
        XCTAssertTrue(app.navigationBars["Cardio Plan"].waitForExistence(timeout: 5))
        // Only the label opens the menu, not the empty middle of its row.
        app.buttons["Add Segment"].firstMatch
            .coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.5)).tap()
        XCTAssertTrue(coolDown.waitForExistence(timeout: 5))
        coolDown.tap()
        let done = app.navigationBars.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        shot("segment sheet")
        done.tap()
        shot("cardio plan")
        app.navigationBars["Cardio Plan"].buttons.firstMatch.tap()
        app.navigationBars.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH[c] 'Cool'")).firstMatch
            .waitForExistence(timeout: 10))
        shot("cardio workout")
    }

    /// The Keep / Reset choice says what Keep loses, Keep carries the edited
    /// plan, and Reset doesn't open an editor.
    func test_keepAndResetAfterAFullEdit() {
        openFullEditor()
        step("Sets: 3", up: true)
        app.navigationBars.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(planCard(startingWith: "4 sets").waitForExistence(timeout: 10))

        chooseExercise("Fixture Plank")
        XCTAssertTrue(app.staticTexts["Keeping the current plan won’t carry over: Reps, Warmup, Techniques."]
            .waitForExistence(timeout: 10))
        shot("keep to a timed exercise")
        app.buttons["Reset plan for this exercise"].firstMatch.tap()
        XCTAssertTrue(text("Fixture Plank").waitForExistence(timeout: 10))
        XCTAssertFalse(app.navigationBars["Edit Plan"].waitForExistence(timeout: 3))
        for _ in 0..<4 { app.swipeDown() }
        XCTAssertFalse(text("W1").exists)
        shot("after reset")
    }

    func test_keepCarriesTheEditedPlan() {
        openFullEditor()
        step("Sets: 3", up: true)
        app.navigationBars.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(planCard(startingWith: "4 sets").waitForExistence(timeout: 10))
        chooseExercise("Fixture Row")
        XCTAssertTrue(app.staticTexts["Check the warm-up weights after switching."].waitForExistence(timeout: 10))
        shot("keep to a barbell exercise")
        app.buttons["Keep current plan"].firstMatch.tap()
        XCTAssertTrue(text("Fixture Row").waitForExistence(timeout: 10))
        for _ in 0..<4 { app.swipeDown() }
        XCTAssertTrue(planCard(startingWith: "4 sets").exists)
        XCTAssertTrue(text("W2").exists)
        shot("after keep")
    }

    // MARK: - Helpers

    private func launch(_ arguments: [String]) {
        app = XCUIApplication()
        app.launchArguments = arguments + ["-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 60))
        allowNotificationsIfAsked()
    }

    private func allowNotificationsIfAsked() {
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
    }

    private var endButton: XCUIElement { app.navigationBars.buttons["End"].firstMatch }
    private var startRow: XCUIElement { app.buttons["startWorkoutFromRoutineRow"].firstMatch }

    private func discardSessionLeftByPreviousTest() {
        guard !startRow.waitForExistence(timeout: 20) else { return }
        resumeWorkout()
        endButton.tap()
        app.buttons["Discard Workout"].firstMatch.tap()
        XCTAssertTrue(startRow.waitForExistence(timeout: 20))
    }

    private func resumeWorkout() {
        if endButton.waitForExistence(timeout: 5) { return }
        let resume = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Resume workout'")).firstMatch
        XCTAssertTrue(resume.waitForExistence(timeout: 30))
        resume.tap()
        XCTAssertTrue(endButton.waitForExistence(timeout: 30))
    }

    private func startWorkout() {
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

    /// Logs one set (Finish needs logged work) and opens the workout's record.
    private func finishAndOpenHistory() {
        tapVisible(app.buttons["Log"].firstMatch)
        app.buttons["Next"].firstMatch.tap()
        let finish = app.buttons["Finish"].firstMatch
        XCTAssertTrue(finish.waitForExistence(timeout: 10))
        finish.tap()
        shot("finish")
        let only = app.buttons["Finish This Workout Only"].firstMatch
        if only.waitForExistence(timeout: 5) {
            only.tap()
        } else {
            app.sheets.buttons["Finish"].firstMatch.tap()
        }
        let history = app.tabBars.buttons["History"]
        XCTAssertTrue(history.waitForExistence(timeout: 30))
        history.tap()
        shot("history list")
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Plan Fixture'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        tapVisible(row)
        XCTAssertTrue(app.staticTexts["Planned effort"].firstMatch.waitForExistence(timeout: 20))
    }

    private func planCard(startingWith label: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch
    }

    private func openQuickEditor() {
        let plan = app.cells.buttons.matching(NSPredicate(format: "label CONTAINS 'sets'")).firstMatch
        XCTAssertTrue(plan.waitForExistence(timeout: 10))
        plan.tap()
        XCTAssertTrue(app.navigationBars["Edit Plan"].waitForExistence(timeout: 10))
    }

    private func openFullEditor() {
        openQuickEditor()
        shot("edit plan")
        tapVisible(app.buttons["editFullPlan"].firstMatch)
        XCTAssertTrue(app.navigationBars.buttons["Cancel"].waitForExistence(timeout: 10))
        shot("full editor")
    }

    private func chooseExercise(_ name: String) {
        tapVisible(app.buttons["Switch Exercise"].firstMatch)
        let row = app.buttons[name].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        for _ in 0..<12 where !row.isHittable { app.swipeUp() }
        row.tap()
    }

    private func text(_ label: String) -> XCUIElement { app.staticTexts[label].firstMatch }

    private func stepper(_ label: String) -> XCUIElement { app.steppers[label].firstMatch }

    private func step(_ label: String, up: Bool) {
        let element = stepper(label)
        XCTAssertTrue(element.waitForExistence(timeout: 10), label)
        element.buttons.element(boundBy: up ? 1 : 0).tap()
    }

    private func tapRow(_ label: String) {
        tapVisible(app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", label)).firstMatch)
    }

    private func tapVisible(_ element: XCUIElement) {
        for _ in 0..<8 where !(element.exists && element.isHittable) { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(element.exists)
        element.tap()
    }

    private func shot(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}

private extension XCUIElement {
    func orAdd(_ app: XCUIApplication) -> XCUIElement {
        exists ? self : app.navigationBars.buttons["Add"].firstMatch
    }
}
