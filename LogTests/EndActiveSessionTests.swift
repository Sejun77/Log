import SwiftData
import XCTest

@testable import Log

/// P0.1 — Routine Editor → Start New ends the active workout through
/// `WorkoutLifecycleService.endActiveSession`. It used to set `completedAt`,
/// clear part of the AppState and `try? save()`, then start the new workout
/// whatever the save did.
@MainActor
final class EndActiveSessionTests: SwiftDataTestHarness {

    private let restSlot = UUID()

    /// A saved, active workout with one logged set and a fully populated
    /// active AppState.
    private func savedActiveSession() throws -> (Workout, AppState) {
        let exercise = Exercise(name: "Bench Press")
        context.insert(exercise)
        let item = WorkoutItem(
            exercise: exercise,
            setLogs: [SetLog(indexInExercise: 0, kind: .working, reps: 8, weight: 60)])
        let workout = Workout(items: [item])
        context.insert(workout)
        let s = BootstrapRoot.fetchOrCreateAppState(in: context)
        s.workoutState = .active
        s.activeWorkoutID = workout.id
        s.activeWorkoutStartedAt = Date(timeIntervalSince1970: 1_700_000_000)
        s.activeRestEndsAt = Date(timeIntervalSince1970: 1_700_000_300)
        s.activeRestSlotID = restSlot
        s.sessionPlansJSON = "{\"k\":\"v\"}"
        s.activeBlockIndex = 1
        s.activeExerciseIndex = 0
        try context.save()
        return (workout, s)
    }

    private func persistedState() throws -> AppState {
        try XCTUnwrap(try persisted(AppState.self).first)
    }

    private func assertStillActive(
        _ w: Workout, _ s: AppState, file: StaticString = #filePath, line: UInt = #line
    ) throws {
        XCTAssertNil(w.completedAt, file: file, line: line)
        XCTAssertEqual(w.items.first?.setLogs.first?.reps, 8, file: file, line: line)
        XCTAssertEqual(s.workoutState, .active, file: file, line: line)
        XCTAssertEqual(s.activeWorkoutID, w.id, file: file, line: line)
        XCTAssertEqual(s.activeRestSlotID, restSlot, file: file, line: line)
        XCTAssertEqual(s.sessionPlansJSON, "{\"k\":\"v\"}", file: file, line: line)
        let stored = try persistedState()
        XCTAssertEqual(stored.workoutState, .active, file: file, line: line)
        XCTAssertEqual(stored.activeWorkoutID, w.id, file: file, line: line)
        let workouts = try persisted(Workout.self)
        XCTAssertEqual(workouts.count, 1, "no other workout", file: file, line: line)
        XCTAssertNil(workouts.first?.completedAt, file: file, line: line)
        XCTAssertEqual(try persisted(SetLog.self).count, 1, file: file, line: line)
    }

    func testEndingCompletesTheWorkoutAndClearsTheWholeActiveState() throws {
        let (w, s) = try savedActiveSession()
        let history = HistoryRevision()
        let now = Date(timeIntervalSince1970: 1_700_003_600)

        let ended = try WorkoutLifecycleService.endActiveSession(
            workoutID: w.id, in: context, now: now, history: history)

        XCTAssertEqual(ended, .init(workoutID: w.id, restSlotID: restSlot))
        XCTAssertEqual(history.value, 1)
        XCTAssertEqual(w.completedAt, now)
        XCTAssertEqual(s.workoutState, .idle)
        XCTAssertNil(s.activeWorkoutID)
        XCTAssertNil(s.activeRestSlotID)
        XCTAssertNil(s.sessionPlansJSON, "the old code left this behind")
        XCTAssertNil(s.activeBlockIndex, "the old code left this behind")
        XCTAssertNil(s.activeExerciseIndex)
        XCTAssertEqual(try persisted(Workout.self).first?.completedAt, now)
        XCTAssertEqual(try persistedState().workoutState, .idle)
        XCTAssertEqual(try persisted(SetLog.self).count, 1, "logged sets are kept")
    }

    func testAFailedSaveThrowsAndLeavesTheSessionActiveAndUnchanged() throws {
        let (w, s) = try savedActiveSession()
        let history = HistoryRevision()

        XCTAssertThrowsError(try WorkoutLifecycleService.endActiveSession(
            workoutID: w.id, in: context,
            save: ScriptedSave(failOn: [1]).save, history: history))

        XCTAssertEqual(history.value, 0)
        XCTAssertFalse(context.hasChanges, "nothing left for autosave to write")
        try assertStillActive(w, s)
    }

    func testEndingSucceedsOnRetryAfterAFailedSave() throws {
        let (w, s) = try savedActiveSession()
        let history = HistoryRevision()
        let script = ScriptedSave(failOn: [1])

        XCTAssertThrowsError(try WorkoutLifecycleService.endActiveSession(
            workoutID: w.id, in: context, save: script.save, history: history))
        let ended = try WorkoutLifecycleService.endActiveSession(
            workoutID: w.id, in: context, save: script.save, history: history)

        XCTAssertEqual(ended.restSlotID, restSlot)
        XCTAssertEqual(history.value, 1)
        XCTAssertNotNil(w.completedAt)
        XCTAssertEqual(s.workoutState, .idle)
        XCTAssertNotNil(try persisted(Workout.self).first?.completedAt)
        XCTAssertEqual(try persistedState().workoutState, .idle)
    }

    /// After a relaunch the context has loaded nothing but what it fetches.
    func testAFailedSaveInAFreshContextLeavesTheSessionActive() throws {
        let (saved, _) = try savedActiveSession()
        let fresh = ModelContext(container)

        XCTAssertThrowsError(try WorkoutLifecycleService.endActiveSession(
            workoutID: saved.id, in: fresh,
            save: ScriptedSave(failOn: [1]).save, history: HistoryRevision()))

        XCTAssertFalse(fresh.hasChanges)
        let workout = try XCTUnwrap(
            fresh.fetch(FetchDescriptor<Workout>()).first { $0.id == saved.id })
        let state = try XCTUnwrap(fresh.fetch(FetchDescriptor<AppState>()).first)
        try assertStillActive(workout, state)
    }

    /// The old behavior for a workout that no longer exists: clear the stale
    /// active state. Kept.
    func testAMissingWorkoutOnlyClearsTheStaleActiveState() throws {
        let (w, s) = try savedActiveSession()
        let history = HistoryRevision()

        let ended = try WorkoutLifecycleService.endActiveSession(
            workoutID: UUID(), in: context, history: history)

        XCTAssertEqual(ended.restSlotID, restSlot)
        XCTAssertEqual(history.value, 1)
        XCTAssertNil(w.completedAt, "an unrelated workout is untouched")
        XCTAssertEqual(s.workoutState, .idle)
        XCTAssertEqual(try persistedState().workoutState, .idle)
    }
}
