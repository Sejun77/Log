import XCTest

/// Milestones 1 and 2 together, in the running app: one long workout from start
/// to the next one, and every way a save can fail during it. What is saved is
/// read from the store file (`AppStoreFile`), which also makes the saves fail.
final class WorkoutIntegrationTests: ActiveWorkoutUITestCase {

    private var store: AppStoreFile!

    private func start(_ fixture: String) throws {
        #if !targetEnvironment(simulator)
        throw XCTSkip("--ui-testing wipes the store: Simulator only.")
        #else
        continueAfterFailure = false
        launch(["--ui-testing", fixture])
        discardSessionLeftByPreviousTest()
        store = try AppStoreFile()
        startWorkout()
        #endif
    }

    override func tearDown() {
        try? store?.allowWrites()
        store = nil
        super.tearDown()
    }

    // MARK: - One whole workout

    /// Full plan edits, warm-up, working and drop sets, additions (one twice,
    /// one removed), Keep and Reset switches, a reorder and a skip; then Save &
    /// Exit, a relaunch, an unfinished Finish that saves some of it to the
    /// routine, History, and the next workout.
    func test_aWholeWorkout() throws {
        try start("--ui-test-plan-editor")

        // Bench: 4 sets and a progression; W1, four sets and one drop.
        openFullEditor()
        step("Sets: 3", up: true)
        tapRow("Effort,")
        app.buttons["Progression"].firstMatch.tap()
        step("End RIR: 2", up: false)
        app.navigationBars.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(planCard(startingWith: "4 sets").waitForExistence(timeout: 10))
        let warmup = app.cells.containing(.staticText, identifier: "W1").firstMatch
        XCTAssertTrue(warmup.waitForExistence(timeout: 10))
        warmup.buttons.firstMatch.tap()
        for _ in 0..<4 { tapVisible(app.buttons["Log"].firstMatch) }
        tapVisible(app.buttons["Log Drop"].firstMatch)
        shot("bench logged")
        for _ in 0..<4 { app.swipeDown() }
        let bench = [
            "Fixture Bench warmup -1 - 12", "Fixture Bench working 0 - 10",
            "Fixture Bench working 1 - 10", "Fixture Bench working 2 - 10",
            "Fixture Bench working 3 - 10", "Fixture Bench dropset 3 1",
        ]
        XCTAssertEqual(try savedSets(), bench)

        // Row twice, a Plank by mistake, taken out again.
        pickToAdd("Fixture Row")
        app.navigationBars.buttons["Add"].tap()
        assertOn("Exercise 2 of 3")
        pickToAdd("Fixture Row")
        app.navigationBars.buttons["Add"].tap()
        assertOn("Exercise 3 of 4")
        pickToAdd("Fixture Plank")
        app.navigationBars.buttons["Add"].tap()
        assertOn("Exercise 4 of 5")
        choose("Remove Exercise")
        app.buttons["Remove"].firstMatch.tap()
        assertOn("Exercise 4 of 4")

        // The second Row becomes a Plank with its own defaults; the first a
        // Bench that keeps Row's plan, with one set.
        choose("Jump to Exercise")
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Fixture Row, Logged'"))
            .element(boundBy: 1).tap()
        chooseExercise("Fixture Plank")
        choosePlan("Reset plan for this exercise")
        XCTAssertTrue(text("Fixture Plank").waitForExistence(timeout: 10))
        choose("Jump to Exercise")
        row("Fixture Row").tap()
        chooseExercise("Fixture Bench")
        choosePlan("Keep current plan")
        XCTAssertTrue(text("Fixture Bench").waitForExistence(timeout: 10))
        for _ in 0..<4 { app.swipeDown() }
        logSet()
        closeRest(within: 3)

        // Skip Run, unskip it, skip it again, and move it to the front.
        choose("Jump to Exercise")
        row("Fixture Run").tap()
        choose("Skip Exercise")
        XCTAssertTrue(skippedLabel.waitForExistence(timeout: 5))
        choose("Unskip Exercise")
        XCTAssertTrue(skippedLabel.waitForNonExistence(timeout: 5))
        choose("Skip Exercise")
        choose("Reorder Exercises")
        drag("Fixture Run", above: "Fixture Bench")
        app.navigationBars.buttons["Save"].tap()
        assertOn("Exercise 1 of 4")
        let order = ["Fixture Run", "Fixture Bench", "Fixture Bench", "Fixture Plank"]
        choose("Jump to Exercise")
        XCTAssertEqual(rowOrder(), order)
        XCTAssertEqual(rowProgress(), ["0/1", "4/4", "1/3", "0/3"])
        shot("before leaving")
        app.navigationBars.buttons["Close"].tap()
        XCTAssertEqual(try store.routine(), ["0 Fixture Bench 3", "1 Fixture Run 1"], "the routine waits")

        // Save & Exit, quit, open: the same workout, by itself.
        endButton.tap()
        app.buttons["Save & Exit"].firstMatch.tap()
        XCTAssertTrue(text("Resume workout").waitForExistence(timeout: 30))
        relaunch()
        assertOn("Exercise 1 of 4")
        XCTAssertTrue(skippedLabel.exists)
        choose("Jump to Exercise")
        XCTAssertEqual(rowOrder(), order)
        XCTAssertEqual(rowProgress(), ["0/1", "4/4", "1/3", "0/3"], "the switched one too")
        shot("after relaunch")
        row("Fixture Bench").tap()
        XCTAssertTrue(planCard(startingWith: "4 sets").waitForExistence(timeout: 10))

        // Finish with work left, saving the plan, the order and one addition.
        choose("Finish Workout")
        finishAnyway(partial: 1, skipped: 2)
        XCTAssertTrue(app.navigationBars["Save Routine Changes"].waitForExistence(timeout: 10))
        tapVisible(check("Exercise Order"))
        tapVisible(check("Fixture Plank"))
        shot("chosen")
        app.buttons["Save Selected Changes"].firstMatch.tap()
        XCTAssertTrue(startRow.waitForExistence(timeout: 30))

        XCTAssertEqual(try store.session(), "0 idle")
        XCTAssertEqual(try store.items(), [
            "Fixture Run skipped 0", "Fixture Bench completed 6", "Fixture Bench partial 1",
            "Fixture Plank skipped 0",
        ])
        XCTAssertEqual(Array(try savedSets().prefix(6)), bench, "nothing logged changed")
        XCTAssertEqual(try savedSets().count, 7)
        let sets = try store.routine()
        XCTAssertEqual(sets.map { String($0.dropLast(2)) }, ["0 Fixture Run", "1 Fixture Bench", "2 Fixture Plank"])
        XCTAssertEqual(sets[1], "1 Fixture Bench 4")
        XCTAssertEqual(try store.disconnected(), [0, 0, 0])

        // History says so too.
        app.tabBars.buttons["History"].tap()
        let workout = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Plan Fixture'")).firstMatch
        XCTAssertTrue(workout.waitForExistence(timeout: 20))
        tapVisible(workout)
        XCTAssertTrue(text("Skipped").waitForExistence(timeout: 10))
        shot("history, top")
        for _ in 0..<8 where !text("Partially Completed").exists { app.swipeUp(velocity: .slow) }
        XCTAssertTrue(text("Partially Completed").exists)
        shot("history, partial")

        // The next workout starts from the updated routine, unskipped, empty.
        app.tabBars.buttons["Routines"].tap()
        startWorkout()
        assertOn("Exercise 1 of 3")
        XCTAssertFalse(skippedLabel.exists)
        choose("Jump to Exercise")
        XCTAssertEqual(rowOrder(), ["Fixture Run", "Fixture Bench", "Fixture Plank"])
        XCTAssertTrue(row("Fixture Bench").label.contains("0/4"), row("Fixture Bench").label)
        row("Fixture Bench").tap()
        XCTAssertTrue(
            app.buttons.matching(NSPredicate(format: "label CONTAINS 'RIR 2 → 1.5'")).firstMatch
                .waitForExistence(timeout: 10), "The progression wasn't saved.")
        shot("next workout")
    }

    /// The logged counts in the Jump sheet, in order.
    private func rowProgress() -> [String] {
        app.buttons.matching(NSPredicate(format: "label CONTAINS ', Logged'")).allElementsBoundByIndex
            .map { $0.label.components(separatedBy: "Logged ").last?.components(separatedBy: " ").first ?? "" }
    }

    /// The choice after picking an exercise. A tap while it is still appearing
    /// is lost.
    private func choosePlan(_ title: String) {
        let button = app.buttons[title].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10))
        Thread.sleep(forTimeInterval: 1.5)
        button.tap()
        XCTAssertTrue(button.waitForNonExistence(timeout: 10), title)
    }

    /// Reps are left out for the drop: an empty field logs its own default.
    private func savedSets() throws -> [String] {
        try store.sets().map { $0.contains("dropset") ? $0.split(separator: " ").dropLast().joined(separator: " ") : $0 }
    }

    /// A switched exercise keeps its logged sets on screen after a relaunch,
    /// so switching it again still warns that they would be deleted.
    func test_aSwitchedExerciseKeepsItsSetsAfterARelaunch() throws {
        try start("--ui-test-session-layout")
        chooseExercise("Fixture Squat")
        choosePlan("Keep current plan")
        XCTAssertTrue(text("Fixture Squat").waitForExistence(timeout: 10))
        for _ in 0..<4 { app.swipeDown() }
        logSet()
        closeRest(within: 5)
        XCTAssertTrue(text("Logged 1/2 sets").waitForExistence(timeout: 5))

        relaunch()
        XCTAssertTrue(text("Fixture Squat").waitForExistence(timeout: 10))
        XCTAssertTrue(text("Logged 1/2 sets").waitForExistence(timeout: 5), "It looks unlogged.")
        XCTAssertTrue(app.buttons["Undo"].firstMatch.exists)
        shot("switched, after relaunch")
        logSet(making: "Logged 2/2 sets")
        XCTAssertEqual(try store.sets(), ["Fixture Squat working 0 - 10", "Fixture Squat working 1 - 10"])

        chooseExercise("Fixture Bench")
        choosePlan("Reset plan for this exercise")
        XCTAssertTrue(
            app.staticTexts.matching(NSPredicate(format: "label CONTAINS '2'")).firstMatch
                .waitForExistence(timeout: 5))
        shot("switching again warns")
        XCTAssertEqual(try store.count("ZSETLOG"), 2, "Deleted without asking.")
    }

    // MARK: - Saves that fail

    /// Plans and layout: the banner names what is unsaved, Save & Exit is
    /// refused, Retry stores it, and it is there after a relaunch.
    func test_unsavedChangesAreShownKeptAndRetried() throws {
        try start("--ui-test-session-layout")
        try store.rejectWrites("UPDATE", on: "ZAPPSTATE")

        choose("Skip Exercise")
        XCTAssertTrue(text("Exercise list changes not saved").waitForExistence(timeout: 10))
        shot("banner, list")
        editBenchPlan()
        XCTAssertTrue(text("Plan and exercise list changes not saved").waitForExistence(timeout: 10))
        shot("banner, both")
        app.buttons["Retry"].firstMatch.tap()
        XCTAssertTrue(text("Plan and exercise list changes not saved").exists, "Still failing.")

        endButton.tap()
        app.buttons["Save & Exit"].firstMatch.tap()
        XCTAssertTrue(app.alerts["Couldn’t Save Workout"].waitForExistence(timeout: 10))
        shot("save and exit refused")
        app.alerts.buttons["OK"].tap()
        assertOn("Exercise 1 of 3")
        XCTAssertTrue(skippedLabel.exists)
        XCTAssertEqual(try store.session(), "1 active")

        try store.allowWrites()
        app.buttons["Retry"].firstMatch.tap()
        XCTAssertTrue(
            text("Plan and exercise list changes not saved").waitForNonExistence(timeout: 10))
        shot("saved after retry")

        relaunch()
        XCTAssertTrue(skippedLabel.waitForExistence(timeout: 10))
        XCTAssertTrue(text("Logged 0/3 sets").waitForExistence(timeout: 10))
    }

    /// A logged set that couldn't be stored says so, in its row and in the
    /// banner, wherever the user goes; no exit leaves it behind; Retry stores it
    /// once.
    func test_aSetThatCannotBeSavedIsShownAndRetried() throws {
        try start("--ui-test-session-layout")
        logSet()
        closeRest(within: 5)
        try store.rejectWrites("INSERT", on: "ZSETLOG")
        for _ in 0..<2 { app.swipeUp(velocity: .slow) }
        app.buttons.matching(NSPredicate(format: "label == 'Log' AND isEnabled == true")).firstMatch.tap()

        let banner = text("Logged sets not saved")
        XCTAssertTrue(banner.waitForExistence(timeout: 5))
        XCTAssertFalse(closeRest(), "The rest screen covered the message.")
        XCTAssertGreaterThan(restSeconds(), 200, "The rest runs all the same.")
        XCTAssertTrue(notSaved.exists)
        shot("set not saved")
        choose("Jump to Exercise")
        XCTAssertTrue(row("Fixture Bench").label.contains("2/2"))
        app.navigationBars.buttons["Close"].tap()

        // Elsewhere, back, and through the background.
        app.buttons["Next"].firstMatch.tap()
        assertOn("Superset 2 of 3")
        XCTAssertTrue(banner.exists)
        app.buttons["Back"].firstMatch.tap()
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(banner.waitForExistence(timeout: 10))

        app.buttons["Retry"].firstMatch.tap()
        XCTAssertTrue(banner.exists, "Still failing.")
        endButton.tap()
        app.buttons["Save & Exit"].firstMatch.tap()
        XCTAssertTrue(app.alerts["Couldn’t Save Workout"].waitForExistence(timeout: 10))
        app.alerts.buttons["OK"].tap()
        choose("Finish Workout")
        XCTAssertTrue(app.alerts["Couldn’t Finish Workout"].waitForExistence(timeout: 10))
        shot("finish refused")
        app.alerts.buttons["OK"].tap()
        XCTAssertEqual(try store.session(), "1 active")
        XCTAssertEqual(try store.sets(), ["Fixture Bench working 0 - 10"])

        try store.allowWrites()
        app.buttons["Retry"].firstMatch.tap()
        XCTAssertTrue(banner.waitForNonExistence(timeout: 10))
        XCTAssertFalse(notSaved.exists)
        shot("set saved after retry")
        let both = ["Fixture Bench working 0 - 10", "Fixture Bench working 1 - 10"]
        XCTAssertEqual(try store.sets(), both)
        XCTAssertEqual(try store.count("ZSETLOG"), 2, "stray copies")
        XCTAssertEqual(try store.count("ZWORKOUTITEM"), 1, "stray copies")

        choose("Finish Workout")
        finishAnyway(partial: 0, skipped: 3)
        XCTAssertTrue(startRow.waitForExistence(timeout: 30))
        XCTAssertEqual(try store.sets(), both)
        XCTAssertEqual(try store.disconnected(), [0, 0, 0])
    }

    /// Warm-ups, sets and drops alike; undoing a waiting one forgets it, and
    /// the next set that saves takes the others along.
    func test_theNextSetStoresTheWaitingOnes() throws {
        try start("--ui-test-plan-editor")
        try store.rejectWrites("INSERT", on: "ZSETLOG")
        app.cells.containing(.staticText, identifier: "W1").firstMatch.buttons.firstMatch.tap()
        XCTAssertTrue(text("Logged sets not saved").waitForExistence(timeout: 5))
        XCTAssertTrue(notSaved.exists)
        for _ in 0..<3 { tapVisible(app.buttons["Log"].firstMatch) }
        tapVisible(app.buttons["Log Drop"].firstMatch)
        shot("warm-up, sets and drop not saved")
        XCTAssertEqual(try store.count("ZSETLOG"), 0)
        // The drop's and the third set's Undo are the last two on screen.
        let undo = app.buttons.matching(identifier: "Undo")
        undo.element(boundBy: undo.count - 1).tap()

        try store.allowWrites()
        tapVisible(app.buttons["Log Drop"].firstMatch)
        XCTAssertTrue(text("Logged sets not saved").waitForNonExistence(timeout: 10))
        XCTAssertEqual(try savedSets(), [
            "Fixture Bench warmup -1 - 12", "Fixture Bench working 0 - 10",
            "Fixture Bench working 1 - 10", "Fixture Bench working 2 - 10", "Fixture Bench dropset 2 1",
        ])
        XCTAssertEqual(try store.count("ZSETLOG"), 5)
        XCTAssertEqual(try store.count("ZWORKOUTITEM"), 1)
    }

    /// Closed before it could be stored, the set is unlogged again, as the
    /// banner said, but what was typed for it is still there.
    func test_aSetLostWithTheAppKeepsItsValues() throws {
        try start("--ui-test-session-layout")
        try store.rejectWrites("INSERT", on: "ZSETLOG")
        let reps = app.textFields["Reps"].firstMatch
        for _ in 0..<4 where !reps.isHittable { app.swipeUp(velocity: .slow) }
        reps.tap()
        reps.typeText(XCUIKeyboardKey.delete.rawValue + XCUIKeyboardKey.delete.rawValue + "7")
        app.swipeDown(velocity: .slow)
        let done = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] 'keyboard' OR label == 'Done'")).firstMatch
        if done.exists { done.tap() }
        logSet()
        XCTAssertTrue(text("Logged sets not saved").waitForExistence(timeout: 5))
        XCTAssertFalse(closeRest(), "The rest screen covered the message.")
        XCTAssertEqual(app.textFields["Reps"].firstMatch.value as? String, "7")
        shot("typed set not saved")
        try store.allowWrites()
        relaunch()
        XCTAssertTrue(text("Logged 0/2 sets").waitForExistence(timeout: 10))
        XCTAssertFalse(text("Logged sets not saved").exists)
        XCTAssertEqual(app.textFields["Reps"].firstMatch.value as? String, "7")
        shot("values after relaunch")
        logSet()
        closeRest(within: 5)
        XCTAssertEqual(try store.sets(), ["Fixture Bench working 0 - 7"])
    }

    private var notSaved: XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Not saved'")).firstMatch
    }

    /// Finish with routine changes: nothing of either is saved, the workout
    /// goes on, and a second try saves both once.
    func test_aFailedFinishChangesNothingAndCanBeRetried() throws {
        try start("--ui-test-session-layout")
        editBenchPlan()
        logSet()
        closeRest(within: 5)
        pickToAdd("Fixture Squat")
        app.navigationBars.buttons["Add"].tap()
        assertOn("Exercise 2 of 4")
        let routine = try store.routine()
        let exercises = try store.count("ZROUTINEEXERCISE")

        func finishSavingEverything() {
            choose("Finish Workout")
            finishAnyway(partial: 1, skipped: 4)
            XCTAssertTrue(app.navigationBars["Save Routine Changes"].waitForExistence(timeout: 10))
            tapVisible(check("Fixture Squat"))
            app.buttons["Save Selected Changes"].firstMatch.tap()
        }
        // Fails late: by then the routine and the record are part of the save.
        try store.rejectWrites("UPDATE", on: "ZAPPSTATE")
        for _ in 0..<2 {
            finishSavingEverything()
            XCTAssertTrue(app.alerts["Couldn’t Finish Workout"].waitForExistence(timeout: 10))
            shot("finish failed")
            app.alerts.buttons["OK"].tap()
            assertOn("Exercise 2 of 4")
            XCTAssertEqual(try store.session(), "1 active")
            XCTAssertEqual(try store.routine(), routine)
            XCTAssertEqual(try store.count("ZROUTINEEXERCISE"), exercises)
            XCTAssertEqual(try store.items(), ["Fixture Bench  1"], "no status, no skipped exercises")
        }

        try store.allowWrites()
        finishSavingEverything()
        XCTAssertTrue(startRow.waitForExistence(timeout: 30))
        XCTAssertEqual(try store.session(), "0 idle")
        XCTAssertEqual(try store.count("ZROUTINEEXERCISE"), exercises + 1)
        XCTAssertEqual(try store.routine(), [
            "0 Fixture Bench 3", "1 Fixture Squat 3", "2 Fixture Row 2", "2 Fixture Curl 2",
            "3 Fixture Squat 1",
        ])
        XCTAssertEqual(try store.items().count, 5)
        XCTAssertEqual(try store.disconnected(), [0, 0, 0])
    }

    /// An added exercise that couldn't be taken out, and a workout that
    /// couldn't be discarded, are still there.
    func test_failedRemovalAndDiscardKeepTheWorkout() throws {
        try start("--ui-test-session-layout")
        logSet()
        closeRest(within: 5)
        pickToAdd("Fixture Squat")
        app.navigationBars.buttons["Add"].tap()
        assertOn("Exercise 2 of 4")

        try store.rejectWrites("UPDATE", on: "ZAPPSTATE")
        choose("Remove Exercise")
        app.buttons["Remove"].firstMatch.tap()
        XCTAssertTrue(app.alerts["Couldn’t Remove Exercise"].waitForExistence(timeout: 10))
        shot("removal failed")
        app.alerts.buttons["OK"].tap()
        assertOn("Exercise 2 of 4")

        endButton.tap()
        app.buttons["Discard Workout"].firstMatch.tap()
        XCTAssertTrue(app.alerts["Couldn’t Discard Workout"].waitForExistence(timeout: 10))
        shot("discard failed")
        app.alerts.buttons["OK"].tap()
        assertOn("Exercise 2 of 4")
        XCTAssertEqual(try store.session(), "1 active")
        XCTAssertEqual(try store.count("ZSETLOG"), 1)

        try store.allowWrites()
        endButton.tap()
        app.buttons["Discard Workout"].firstMatch.tap()
        XCTAssertTrue(startRow.waitForExistence(timeout: 30))
        XCTAssertEqual(try store.count("ZWORKOUT"), 0)
        XCTAssertEqual(try store.count("ZSETLOG"), 0)
    }

    /// A workout that couldn't be deleted from History keeps all its records.
    func test_aFailedDeletionKeepsTheRecord() throws {
        try start("--ui-test-session-layout")
        logSet()
        closeRest(within: 5)
        choose("Finish Workout")
        finishAnyway(partial: 1, skipped: 3)
        XCTAssertTrue(startRow.waitForExistence(timeout: 30))
        let tables = ["ZWORKOUT", "ZWORKOUTITEM", "ZSETLOG", "ZPLANNEDPRESCRIPTIONSNAPSHOT"]
        let before = try tables.map(store.count)
        XCTAssertEqual(Array(before.prefix(3)), [1, 4, 1])

        app.tabBars.buttons["History"].tap()
        let workout = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Layout Fixture'")).firstMatch
        XCTAssertTrue(workout.waitForExistence(timeout: 20))
        func delete() {
            for _ in 0..<6 where !workout.isHittable { app.swipeUp(velocity: .slow) }
            workout.swipeLeft()
            app.buttons["Delete"].firstMatch.tap()
            let confirm = app.alerts.buttons["Delete"].firstMatch
            if confirm.waitForExistence(timeout: 5) { confirm.tap() }
        }
        try store.rejectWrites("DELETE", on: "ZWORKOUT")
        delete()
        XCTAssertTrue(app.alerts["Couldn’t Delete Workout"].waitForExistence(timeout: 10))
        shot("deletion failed")
        app.alerts.buttons["OK"].tap()
        XCTAssertTrue(workout.exists)
        XCTAssertEqual(try tables.map(store.count), before)

        try store.allowWrites()
        delete()
        XCTAssertTrue(workout.waitForNonExistence(timeout: 10))
        XCTAssertEqual(try tables.map(store.count), [0, 0, 0, 0])
    }

    // MARK: - Nothing left behind

    /// Undoing sets, drops and warm-ups deletes their records, and a save that
    /// fails keeps them, on screen and in the store, until it can.
    func test_undoLeavesNoRecordBehind() throws {
        try start("--ui-test-plan-editor")
        let warmup = app.cells.containing(.staticText, identifier: "W1").firstMatch.buttons.firstMatch
        warmup.tap()
        warmup.tap()
        XCTAssertEqual(try store.count("ZSETLOG"), 0, "warm-up")
        for _ in 0..<3 { tapVisible(app.buttons["Log"].firstMatch) }
        tapVisible(app.buttons["Log Drop"].firstMatch)
        let undo = app.buttons.matching(identifier: "Undo")
        undo.element(boundBy: undo.count - 1).tap()
        XCTAssertEqual(try store.count("ZSETLOG"), 3, "drop")
        tapVisible(app.buttons["Log Drop"].firstMatch)

        // The third set, with its drop.
        try store.rejectWrites("DELETE", on: "ZSETLOG")
        undo.element(boundBy: undo.count - 2).tap()
        XCTAssertTrue(text("Logged sets not saved").waitForExistence(timeout: 5))
        shot("undo not saved")
        XCTAssertEqual(try store.count("ZSETLOG"), 4, "kept until it can be deleted")
        app.buttons["Retry"].firstMatch.tap()
        XCTAssertTrue(text("Logged sets not saved").exists)
        try store.allowWrites()
        app.buttons["Retry"].firstMatch.tap()
        XCTAssertTrue(text("Logged sets not saved").waitForNonExistence(timeout: 10))
        let left = ["Fixture Bench working 0 - 10", "Fixture Bench working 1 - 10"]
        XCTAssertEqual(try savedSets(), left)
        XCTAssertEqual(try store.count("ZSETLOG"), 2)
        XCTAssertEqual(try store.disconnected(), [0, 0, 0])

        // Logged again, elsewhere and back, then finished.
        tapVisible(app.buttons["Log"].firstMatch)
        app.buttons["Next"].firstMatch.tap()
        app.buttons["Back"].firstMatch.tap()
        choose("Finish Workout")
        finishAnyway(partial: 0, skipped: 1)
        XCTAssertTrue(startRow.waitForExistence(timeout: 30))
        XCTAssertEqual(try savedSets(), left + ["Fixture Bench working 2 - 10"])
        XCTAssertEqual(try store.count("ZSETLOG"), 3)
        XCTAssertEqual(try store.disconnected(), [0, 0, 0])
    }

    /// Switching a logged exercise deletes its entry, sets and plan, and in a
    /// superset the partner's sets that no longer fit. Other sets stay.
    func test_switchingLeavesNoRecordBehind() throws {
        try start("--ui-test-session-layout")
        logSet()
        closeRest(within: 5)
        choose("Jump to Exercise")
        row("Fixture Row").tap()
        logSet()
        closeRest(within: 3)
        logSet()  // Curl, the partner
        closeRest(within: 5)
        XCTAssertEqual(try store.count("ZSETLOG"), 3)
        choose("Jump to Exercise")
        row("Fixture Row").tap()
        chooseExercise("Fixture Squat")
        choosePlan("Reset plan for this exercise")
        app.buttons["Switch and Remove Sets"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Switch and Remove Sets"].waitForNonExistence(timeout: 10))
        XCTAssertEqual(try store.sets(), ["Fixture Bench working 0 - 10"])
        XCTAssertEqual(try store.disconnected(), [0, 0, 0])
        XCTAssertEqual(try store.count("ZSETLOG"), 1)

        endButton.tap()
        app.buttons["Discard Workout"].firstMatch.tap()
        XCTAssertTrue(startRow.waitForExistence(timeout: 30))
        let tables = ["ZWORKOUT", "ZWORKOUTITEM", "ZSETLOG", "ZPLANNEDPRESCRIPTIONSNAPSHOT"]
        XCTAssertEqual(try tables.map(store.count), [0, 0, 0, 0])
    }

    // MARK: - Writes

    /// Logging a set stores the set. It never rewrites the session's plans or
    /// layout, which would grow with the workout.
    func test_loggingASetDoesNotRewriteTheSession() throws {
        try start("--ui-test-session-layout")
        try store.run("CREATE TABLE UITEST_WRITES (WHAT TEXT)")
        defer {
            for name in ["PLANS", "SETS"] { _ = try? store.run("DROP TRIGGER IF EXISTS UITEST_\(name)") }
            _ = try? store.run("DROP TABLE IF EXISTS UITEST_WRITES")
        }
        try store.run("""
            CREATE TRIGGER UITEST_PLANS AFTER UPDATE OF ZSESSIONPLANSJSON, ZSESSIONLAYOUTJSON ON ZAPPSTATE
            BEGIN INSERT INTO UITEST_WRITES VALUES ('session'); END
            """)
        try store.run("""
            CREATE TRIGGER UITEST_SETS AFTER INSERT ON ZSETLOG
            BEGIN INSERT INTO UITEST_WRITES VALUES ('set'); END
            """)
        logSet()
        closeRest(within: 5)
        app.buttons["Undo"].firstMatch.tap()
        logSet()
        closeRest(within: 5)
        XCTAssertEqual(try store.run("SELECT WHAT FROM UITEST_WRITES"), [["set"], ["set"]])
    }
}
