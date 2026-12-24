import SwiftData
import XCTest

@testable import Log

/// Phase 7.7 / 8-B — pins the SwiftData + AppState lifecycle mutations for
/// `Save & Exit` (resumable), `Finish` (terminal — mark complete), and
/// `Discard` (terminal — delete). These are the exact mutations that the
/// Save & Exit bug fix (commit `9fbcfc9`) had no automated coverage for; the
/// service extraction in this slice closes that gap.
///
/// View-coupled side effects (RestTimer.stop, Live Activity teardown,
/// ActiveWorkoutGuard.endSession, dismiss, draft-store clears) remain in
/// `ActiveWorkoutView.unlockAndDismiss` and are intentionally not under
/// this test surface — see Phase 7.6 / 7.7 notes in REFACTOR_PLAN.md.
@MainActor
final class WorkoutLifecycleServiceTests: SwiftDataTestHarness {

    // MARK: - Fixture helpers

    @discardableResult
    private func makeWorkout() -> Workout {
        let w = Workout(items: [])
        context.insert(w)
        return w
    }

    /// Fully populates an AppState with active-session sentinel values so
    /// every clear assertion has something non-nil to clear from.
    private func populateActiveAppState(_ s: AppState, workoutID: UUID) {
        s.workoutState = .active
        s.activeWorkoutID = workoutID
        s.activeWorkoutStartedAt = Date(timeIntervalSince1970: 1_700_000_000)
        s.activeRestEndsAt = Date(timeIntervalSince1970: 1_700_000_300)
        s.activeRestSlotID = UUID()
        s.sessionPlansJSON = "{\"k\":\"v\"}"
        s.activeBlockIndex = 2
        s.activeExerciseIndex = 1
    }

    private func assertActiveAppStateCleared(
        _ s: AppState, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(s.workoutState, .idle, file: file, line: line)
        XCTAssertNil(s.activeWorkoutID, file: file, line: line)
        XCTAssertNil(s.activeWorkoutStartedAt, file: file, line: line)
        XCTAssertNil(s.activeRestEndsAt, file: file, line: line)
        XCTAssertNil(s.activeRestSlotID, file: file, line: line)
        XCTAssertNil(s.sessionPlansJSON, file: file, line: line)
        XCTAssertNil(s.activeBlockIndex, file: file, line: line)
        XCTAssertNil(s.activeExerciseIndex, file: file, line: line)
    }

    // MARK: - 1) saveAndExit does not complete workout

    func testSaveAndExitDoesNotCompleteWorkout() throws {
        let w = makeWorkout()
        XCTAssertNil(w.completedAt)

        try WorkoutLifecycleService.saveAndExit(in: context)

        XCTAssertNil(w.completedAt)
    }

    // MARK: - 2) saveAndExit preserves active AppState fields

    func testSaveAndExitPreservesActiveAppStateFields() throws {
        let w = makeWorkout()
        let s = BootstrapRoot.fetchOrCreateAppState(in: context)
        populateActiveAppState(s, workoutID: w.id)
        try context.save()

        try WorkoutLifecycleService.saveAndExit(in: context)

        // Every field must remain set — Save & Exit is the resumable path.
        XCTAssertEqual(s.workoutState, .active)
        XCTAssertEqual(s.activeWorkoutID, w.id)
        XCTAssertEqual(
            s.activeWorkoutStartedAt,
            Date(timeIntervalSince1970: 1_700_000_000)
        )
        XCTAssertEqual(
            s.activeRestEndsAt,
            Date(timeIntervalSince1970: 1_700_000_300)
        )
        XCTAssertNotNil(s.activeRestSlotID)
        XCTAssertEqual(s.sessionPlansJSON, "{\"k\":\"v\"}")
        XCTAssertEqual(s.activeBlockIndex, 2)
        XCTAssertEqual(s.activeExerciseIndex, 1)
    }

    // MARK: - 3) finish sets completedAt

    func testFinishSetsCompletedAt() throws {
        let w = makeWorkout()
        let s = BootstrapRoot.fetchOrCreateAppState(in: context)
        XCTAssertNil(w.completedAt)

        let before = Date()
        let returned = try WorkoutLifecycleService.finish(
            workout: w, appState: s, in: context
        )
        let after = Date()

        XCTAssertNotNil(w.completedAt)
        XCTAssertEqual(returned, w.completedAt)
        let ts = try! XCTUnwrap(w.completedAt)
        XCTAssertGreaterThanOrEqual(ts, before)
        XCTAssertLessThanOrEqual(ts, after)
    }

    // MARK: - 4) finish clears active AppState fields

    func testFinishClearsActiveAppStateFields() throws {
        let w = makeWorkout()
        let s = BootstrapRoot.fetchOrCreateAppState(in: context)
        populateActiveAppState(s, workoutID: w.id)
        try context.save()

        try WorkoutLifecycleService.finish(
            workout: w, appState: s, in: context
        )

        assertActiveAppStateCleared(s)
    }

    // MARK: - 5) discard deletes workout

    func testDiscardDeletesWorkout() throws {
        let w = makeWorkout()
        let s = BootstrapRoot.fetchOrCreateAppState(in: context)
        try context.save()
        XCTAssertEqual(try context.fetch(FetchDescriptor<Workout>()).count, 1)

        try WorkoutLifecycleService.discard(
            workout: w, appState: s, in: context
        )

        XCTAssertEqual(try context.fetch(FetchDescriptor<Workout>()).count, 0)
    }

    // MARK: - 6) discard clears active AppState fields

    func testDiscardClearsActiveAppStateFields() throws {
        let w = makeWorkout()
        let s = BootstrapRoot.fetchOrCreateAppState(in: context)
        populateActiveAppState(s, workoutID: w.id)
        try context.save()

        try WorkoutLifecycleService.discard(
            workout: w, appState: s, in: context
        )

        assertActiveAppStateCleared(s)
    }

    // MARK: - 7) clearActiveAppState is idempotent

    func testClearActiveAppStateIsIdempotent() {
        let s = BootstrapRoot.fetchOrCreateAppState(in: context)
        populateActiveAppState(s, workoutID: UUID())

        // One call clears.
        WorkoutLifecycleService.clearActiveAppState(s)
        assertActiveAppStateCleared(s)

        // Two more calls leave the same nil-everywhere state.
        WorkoutLifecycleService.clearActiveAppState(s)
        WorkoutLifecycleService.clearActiveAppState(s)
        assertActiveAppStateCleared(s)

        // Nil appState is a defensive no-op (does not crash).
        WorkoutLifecycleService.clearActiveAppState(nil)
    }

    // MARK: - 8) finish with nil workout still clears AppState

    func testFinishWithNilWorkoutStillClearsAppState() throws {
        let s = BootstrapRoot.fetchOrCreateAppState(in: context)
        populateActiveAppState(s, workoutID: UUID())
        try context.save()

        let returned = try WorkoutLifecycleService.finish(
            workout: nil, appState: s, in: context
        )

        XCTAssertNil(returned)
        assertActiveAppStateCleared(s)
    }

    // MARK: - 9) discard with nil workout still clears AppState

    func testDiscardWithNilWorkoutStillClearsAppState() throws {
        let s = BootstrapRoot.fetchOrCreateAppState(in: context)
        populateActiveAppState(s, workoutID: UUID())
        try context.save()

        try WorkoutLifecycleService.discard(
            workout: nil, appState: s, in: context
        )

        assertActiveAppStateCleared(s)
    }

    // MARK: - Save failures (forced through the injected save)
    //
    // A required save that fails must never look like success: the service
    // throws, the operation's own mutations are rolled back so memory matches
    // the store (and no later save or autosave can write them), unrelated
    // pending edits are never discarded, and a retry succeeds.

    private func savedActiveWorkout() throws -> (Workout, AppState) {
        let w = makeWorkout()
        let s = BootstrapRoot.fetchOrCreateAppState(in: context)
        populateActiveAppState(s, workoutID: w.id)
        try context.save()
        return (w, s)
    }

    private func assertStillActive(
        _ s: AppState, _ w: Workout,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(s.workoutState, .active, file: file, line: line)
        XCTAssertEqual(s.activeWorkoutID, w.id, file: file, line: line)
        XCTAssertEqual(s.activeBlockIndex, 2, file: file, line: line)
    }

    private func persistedWorkout(_ id: UUID) throws -> Workout? {
        try persisted(Workout.self).first { $0.id == id }
    }

    func testFinishSaveFailureThrowsAndRollsBack() throws {
        let (w, s) = try savedActiveWorkout()
        let save = ScriptedSave(failOn: [1])

        XCTAssertThrowsError(try WorkoutLifecycleService.finish(
            workout: w, appState: s, in: context, save: save.save))

        XCTAssertNil(w.completedAt, "not completed in memory")
        assertStillActive(s, w)
        XCTAssertFalse(context.hasChanges, "nothing left for a later save")
        XCTAssertNil(try persistedWorkout(w.id)?.completedAt)
        XCTAssertEqual(try persisted(AppState.self).first?.workoutState, .active)

        // What autosave or the next explicit save would do: nothing of the
        // failed finish may reach the store.
        try context.save()
        XCTAssertNil(try persistedWorkout(w.id)?.completedAt)
    }

    func testFinishSucceedsOnRetryAfterAFailedSave() throws {
        let (w, s) = try savedActiveWorkout()
        XCTAssertThrowsError(try WorkoutLifecycleService.finish(
            workout: w, appState: s, in: context,
            save: ScriptedSave(failOn: [1]).save))

        let at = Date(timeIntervalSince1970: 1_800_000_000)
        let returned = try WorkoutLifecycleService.finish(
            workout: w, appState: s, in: context, now: at)

        XCTAssertEqual(returned, at)
        XCTAssertEqual(try persistedWorkout(w.id)?.completedAt, at)
        assertActiveAppStateCleared(s)
        XCTAssertEqual(try persisted(AppState.self).first?.workoutState, .idle)
    }

    /// The rollback must never discard edits the operation did not make. They
    /// are saved before the operation mutates anything, so they survive the
    /// operation's own failure.
    func testFinishFailureKeepsUnrelatedPendingEdits() throws {
        let (w, s) = try savedActiveWorkout()
        let other = makeWorkout()
        try context.save()
        other.notes = "unrelated edit"

        XCTAssertThrowsError(try WorkoutLifecycleService.finish(
            workout: w, appState: s, in: context,
            save: ScriptedSave(failOn: [2]).save))

        XCTAssertEqual(other.notes, "unrelated edit")
        XCTAssertEqual(try persistedWorkout(other.id)?.notes, "unrelated edit")
        XCTAssertNil(w.completedAt)
        assertStillActive(s, w)
    }

    /// The pending edits cannot be saved (e.g. a session note whose own save
    /// failed): finish fails before mutating, nothing is rolled back, so the
    /// note is still there for the retry that writes it.
    func testFinishFailureBeforeMutatingPreservesPendingSessionNotes() throws {
        let (w, s) = try savedActiveWorkout()
        w.notes = "typed before Finish"

        XCTAssertThrowsError(try WorkoutLifecycleService.finish(
            workout: w, appState: s, in: context,
            save: ScriptedSave(failOn: [1]).save))

        XCTAssertEqual(w.notes, "typed before Finish")
        XCTAssertNil(w.completedAt, "finish did not mutate")
        assertStillActive(s, w)
        XCTAssertNil(try persistedWorkout(w.id)?.notes)

        try WorkoutLifecycleService.finish(workout: w, appState: s, in: context)
        XCTAssertEqual(try persistedWorkout(w.id)?.notes, "typed before Finish")
        XCTAssertNotNil(try persistedWorkout(w.id)?.completedAt)
    }

    func testDiscardSaveFailureThrowsAndRestoresTheWorkout() throws {
        let (w, s) = try savedActiveWorkout()
        let id = w.id

        XCTAssertThrowsError(try WorkoutLifecycleService.discard(
            workout: w, appState: s, in: context,
            save: ScriptedSave(failOn: [1]).save))

        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(
            try context.fetch(FetchDescriptor<Workout>()).map(\.id), [id],
            "the workout is back in the context")
        XCTAssertEqual(w.id, id, "the view's reference is still usable")
        XCTAssertEqual(w.items.count, 0)
        assertStillActive(s, w)
        XCTAssertNotNil(try persistedWorkout(id))

        try context.save()
        XCTAssertNotNil(try persistedWorkout(id), "a later save cannot delete it")

        try WorkoutLifecycleService.discard(workout: w, appState: s, in: context)
        XCTAssertNil(try persistedWorkout(id), "the retry deletes it")
        assertActiveAppStateCleared(s)
    }

    /// The real shape of a discarded workout: an item with a logged set, so
    /// the delete cascades. (A UI run with one logged set trapped inside
    /// SwiftData here.)
    func testDiscardSaveFailureWithLoggedSetsRestoresEverything() throws {
        let exercise = Exercise(name: "Bench Press")
        context.insert(exercise)
        let log = SetLog(indexInExercise: 0, kind: .working, reps: 8, weight: 60)
        let item = WorkoutItem(exercise: exercise, setLogs: [log])
        let w = Workout(items: [item])
        context.insert(w)
        let s = BootstrapRoot.fetchOrCreateAppState(in: context)
        populateActiveAppState(s, workoutID: w.id)
        try context.save()

        XCTAssertThrowsError(try WorkoutLifecycleService.discard(
            workout: w, appState: s, in: context,
            save: ScriptedSave(failOn: [1]).save))

        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(w.items.count, 1)
        XCTAssertEqual(w.items.first?.setLogs.count, 1)
        XCTAssertEqual(w.items.first?.setLogs.first?.reps, 8)
        assertStillActive(s, w)
        XCTAssertEqual(try persisted(SetLog.self).count, 1)

        try WorkoutLifecycleService.discard(workout: w, appState: s, in: context)
        XCTAssertNil(try persistedWorkout(w.id))
        XCTAssertEqual(try persisted(SetLog.self).count, 0)
    }

    /// As in the app after a relaunch: the context has loaded the workout but
    /// never its items and set logs, so the cascade meets objects SwiftData
    /// has not materialized. A UI run trapped in `rollback()` in this state.
    func testDiscardSaveFailureInAContextThatNeverLoadedTheSets() throws {
        let exercise = Exercise(name: "Bench Press")
        context.insert(exercise)
        let item = WorkoutItem(
            exercise: exercise,
            setLogs: [SetLog(indexInExercise: 0, kind: .working, reps: 8, weight: 60)])
        item.plannedPrescriptionSnapshot = PlannedPrescriptionSnapshot(sets: 3)
        let w = Workout(items: [item])
        context.insert(w)
        let id = w.id
        populateActiveAppState(
            BootstrapRoot.fetchOrCreateAppState(in: context), workoutID: id)
        try context.save()

        let fresh = ModelContext(container)
        let workout = try XCTUnwrap(
            fresh.fetch(FetchDescriptor<Workout>()).first { $0.id == id })
        let appState = try XCTUnwrap(fresh.fetch(FetchDescriptor<AppState>()).first)

        XCTAssertThrowsError(try WorkoutLifecycleService.discard(
            workout: workout, appState: appState, in: fresh,
            save: ScriptedSave(failOn: [1]).save))

        XCTAssertFalse(fresh.hasChanges)
        XCTAssertEqual(workout.items.first?.setLogs.first?.reps, 8)
        XCTAssertEqual(workout.items.first?.plannedPrescriptionSnapshot?.sets, 3)
        XCTAssertEqual(appState.workoutState, .active)
        XCTAssertNotNil(try persistedWorkout(id))
    }

    func testSaveAndExitFailureThrowsAndKeepsPendingInput() throws {
        let (w, s) = try savedActiveWorkout()
        w.notes = "typed before Save & Exit"

        XCTAssertThrowsError(try WorkoutLifecycleService.saveAndExit(
            in: context, save: ScriptedSave(failOn: [1]).save))

        XCTAssertEqual(w.notes, "typed before Save & Exit", "not rolled back")
        XCTAssertTrue(context.hasChanges)
        XCTAssertNil(try persistedWorkout(w.id)?.notes)
        assertStillActive(s, w)

        try WorkoutLifecycleService.saveAndExit(in: context)
        XCTAssertEqual(
            try persistedWorkout(w.id)?.notes, "typed before Save & Exit")
        XCTAssertNil(try persistedWorkout(w.id)?.completedAt, "still resumable")
        assertStillActive(s, w)
    }
}
