import SwiftData
import XCTest

@testable import Log

/// P0 — History invalidation (`HistoryRevision`) moves only after a successful
/// save, and deleting a workout from History is all-or-nothing.
@MainActor
final class HistoryPersistenceTests: SwiftDataTestHarness {

    // MARK: - Fixtures

    /// A saved workout with one exercise, two working sets and a prescription
    /// snapshot.
    @discardableResult
    private func savedWorkout(
        name: String = "Bench Press", completed: Bool = true,
        date: Date = Date(timeIntervalSince1970: 1_700_000_000)
    ) throws -> Workout {
        let exercise = Exercise(name: name)
        context.insert(exercise)
        let item = WorkoutItem(
            exercise: exercise,
            setLogs: [
                SetLog(indexInExercise: 0, kind: .working, reps: 8, weight: 60),
                SetLog(indexInExercise: 1, kind: .working, reps: 6, weight: 70),
            ])
        item.plannedPrescriptionSnapshot = PlannedPrescriptionSnapshot(sets: 3)
        let workout = Workout(date: date, items: [item])
        if completed { workout.completedAt = date.addingTimeInterval(3600) }
        context.insert(workout)
        try context.save()
        return workout
    }

    private func activeAppState(for workout: Workout) throws -> AppState {
        let s = BootstrapRoot.fetchOrCreateAppState(in: context)
        s.workoutState = .active
        s.activeWorkoutID = workout.id
        try context.save()
        return s
    }

    private func persistedWorkout(_ id: UUID) throws -> Workout? {
        try persisted(Workout.self).first { $0.id == id }
    }

    // MARK: - Invalidation after lifecycle saves

    func testFinishAdvancesTheHistoryRevisionAfterASuccessfulSave() throws {
        let w = try savedWorkout(completed: false)
        let s = try activeAppState(for: w)
        let history = HistoryRevision()

        try WorkoutLifecycleService.finish(
            workout: w, appState: s, in: context, history: history)

        XCTAssertEqual(history.value, 1)
    }

    func testAFailedFinishDoesNotAdvanceTheHistoryRevision() throws {
        let w = try savedWorkout(completed: false)
        let s = try activeAppState(for: w)
        let history = HistoryRevision()

        XCTAssertThrowsError(try WorkoutLifecycleService.finish(
            workout: w, appState: s, in: context,
            save: ScriptedSave(failOn: [1]).save, history: history))

        XCTAssertEqual(history.value, 0)
        XCTAssertNil(w.completedAt)
    }

    func testDiscardAdvancesTheHistoryRevisionOnlyAfterASuccessfulSave() throws {
        let w = try savedWorkout(completed: false)
        let s = try activeAppState(for: w)
        let history = HistoryRevision()

        XCTAssertThrowsError(try WorkoutLifecycleService.discard(
            workout: w, appState: s, in: context,
            save: ScriptedSave(failOn: [1]).save, history: history))
        XCTAssertEqual(history.value, 0)

        try WorkoutLifecycleService.discard(
            workout: w, appState: s, in: context, history: history)
        XCTAssertEqual(history.value, 1)
    }

    /// The case `onChange(of: workouts)` misses (`HistoryRefreshProbeTests`):
    /// sets logged into an existing workout, then Finish. The revision moves,
    /// and a recompute from the records then sees the new data.
    func testDerivedDataAfterAnInPlaceFinishReflectsTheNewRecords() throws {
        let w = try savedWorkout(completed: false)
        let s = try activeAppState(for: w)
        let history = HistoryRevision()
        let fetchAll = { try self.context.fetch(FetchDescriptor<Workout>()) }
        XCTAssertTrue(WorkoutHistoryAnalytics.availableExercises(in: try fetchAll()).isEmpty)

        let item = try XCTUnwrap(w.items.first)
        item.setLogs.append(
            SetLog(indexInExercise: 2, kind: .working, reps: 5, weight: 100))
        try WorkoutLifecycleService.finish(
            workout: w, appState: s, in: context, history: history)

        XCTAssertEqual(history.value, 1)
        let refs = WorkoutHistoryAnalytics.availableExercises(in: try fetchAll())
        let ref = try XCTUnwrap(refs.first)
        let series = WorkoutHistoryAnalytics.strengthSeries(for: ref, in: try fetchAll())
        XCTAssertEqual(series.count, 1)
        XCTAssertEqual(try XCTUnwrap(series.first?.value), 100 * (1 + 5.0 / 30), accuracy: 0.001)
    }

    func testCalendarDaysRecomputedFromRecordsSeeAnInPlaceDateChange() throws {
        let day1 = Date(timeIntervalSince1970: 1_700_000_000)
        let day2 = day1.addingTimeInterval(5 * 86_400)
        let w = try savedWorkout(date: day1)

        w.date = day2
        try context.save()

        let days = workoutDayComponents(
            for: try context.fetch(FetchDescriptor<Workout>()).map(\.date))
        XCTAssertEqual(days, workoutDayComponents(for: [day2]))
    }

    // MARK: - Delete from History

    func testDeleteRemovesTheWorkoutAndEverythingUnderItAndNothingElse() throws {
        let doomed = try savedWorkout(name: "Bench Press")
        let kept = try savedWorkout(name: "Squat")
        let history = HistoryRevision()

        try WorkoutLifecycleService.deleteFromHistory(
            doomed, activeWorkoutID: nil, in: context, history: history)

        XCTAssertEqual(history.value, 1)
        XCTAssertEqual(try persisted(Workout.self).map(\.id), [kept.id])
        XCTAssertEqual(try persisted(WorkoutItem.self).count, 1)
        XCTAssertEqual(try persisted(SetLog.self).count, 2)
        XCTAssertEqual(try persisted(PlannedPrescriptionSnapshot.self).count, 1)
        XCTAssertEqual(try persisted(Exercise.self).count, 2, "exercises survive")
        let keptItem = try XCTUnwrap(try persistedWorkout(kept.id)?.items.first)
        XCTAssertEqual(keptItem.exercise?.name, "Squat")
        XCTAssertEqual(keptItem.setLogs.map(\.reps).sorted(), [6, 8])
        XCTAssertEqual(keptItem.plannedPrescriptionSnapshot?.sets, 3)
    }

    func testAFailedDeleteRestoresEverythingAndCanBeRetried() throws {
        let w = try savedWorkout()
        let kept = try savedWorkout(name: "Squat")
        let history = HistoryRevision()

        XCTAssertThrowsError(try WorkoutLifecycleService.deleteFromHistory(
            w, activeWorkoutID: nil, in: context,
            save: ScriptedSave(failOn: [1]).save, history: history))

        XCTAssertEqual(history.value, 0)
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(w.items.first?.setLogs.map(\.reps).sorted(), [6, 8])
        XCTAssertEqual(w.items.first?.plannedPrescriptionSnapshot?.sets, 3)
        XCTAssertEqual(try persisted(Workout.self).count, 2)
        XCTAssertEqual(try persisted(SetLog.self).count, 4)
        XCTAssertEqual(try persisted(PlannedPrescriptionSnapshot.self).count, 2)

        try WorkoutLifecycleService.deleteFromHistory(
            w, activeWorkoutID: nil, in: context, history: history)
        XCTAssertEqual(history.value, 1)
        XCTAssertEqual(try persisted(Workout.self).map(\.id), [kept.id])
        XCTAssertEqual(try persisted(SetLog.self).count, 2)
    }

    /// After a relaunch the context has not loaded a workout's items, sets or
    /// snapshots. A rollback of their cascade delete must not trap.
    func testAFailedDeleteInAContextThatNeverLoadedTheChildrenRollsBack() throws {
        let id = try savedWorkout().id
        let kept = try savedWorkout(name: "Squat")

        let fresh = ModelContext(container)
        let workout = try XCTUnwrap(
            fresh.fetch(FetchDescriptor<Workout>()).first { $0.id == id })

        XCTAssertThrowsError(try WorkoutLifecycleService.deleteFromHistory(
            workout, activeWorkoutID: nil, in: fresh,
            save: ScriptedSave(failOn: [1]).save, history: HistoryRevision()))

        XCTAssertFalse(fresh.hasChanges)
        XCTAssertEqual(workout.items.first?.setLogs.count, 2)
        XCTAssertEqual(workout.items.first?.plannedPrescriptionSnapshot?.sets, 3)
        XCTAssertNotNil(try persistedWorkout(id))
        XCTAssertEqual(try persisted(SetLog.self).count, 4)
        XCTAssertNotNil(try persistedWorkout(kept.id))

        try WorkoutLifecycleService.deleteFromHistory(
            workout, activeWorkoutID: nil, in: fresh, history: HistoryRevision())
        XCTAssertNil(try persistedWorkout(id))
        XCTAssertEqual(try persisted(SetLog.self).count, 2)
    }

    func testDeleteRefusesTheActiveWorkoutAndChangesNothing() throws {
        let w = try savedWorkout(completed: false)
        let history = HistoryRevision()

        XCTAssertThrowsError(try WorkoutLifecycleService.deleteFromHistory(
            w, activeWorkoutID: w.id, in: context, history: history)
        ) { error in
            XCTAssertEqual(
                error as? WorkoutLifecycleService.DeleteError, .workoutIsActive)
        }

        XCTAssertEqual(history.value, 0)
        XCTAssertFalse(context.hasChanges)
        XCTAssertNotNil(try persistedWorkout(w.id))
    }

    // MARK: - Screen outcome

    func testDeletionOutcomesMapToWhatTheScreenShows() throws {
        let active = try savedWorkout(completed: false)
        let w = try savedWorkout(name: "Squat")
        let history = HistoryRevision()

        XCTAssertEqual(HistoryWorkoutDeletion.delete(
            active, activeWorkoutID: active.id, in: context, history: history),
            .blockedActive)
        XCTAssertEqual(HistoryWorkoutDeletion.delete(
            w, activeWorkoutID: active.id, in: context,
            save: ScriptedSave(failOn: [1]).save, history: history),
            .failed)
        XCTAssertEqual(history.value, 0)
        XCTAssertNotNil(try persistedWorkout(w.id))

        XCTAssertEqual(HistoryWorkoutDeletion.delete(
            w, activeWorkoutID: active.id, in: context, history: history),
            .deleted)
        XCTAssertEqual(history.value, 1)
        XCTAssertNil(try persistedWorkout(w.id))
        XCTAssertNotNil(try persistedWorkout(active.id))
    }
}
