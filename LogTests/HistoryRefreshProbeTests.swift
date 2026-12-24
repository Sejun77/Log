import SwiftData
import XCTest

@testable import Log

/// P0 probe: History's cached derivations (calendar days, the progress chart
/// and its PR markers, Analytics) recompute in `.onChange(of: workouts)`.
/// SwiftUI runs that only when the new value is `!=` the old one. These tests
/// pin that an in-place edit of an existing workout leaves the fetched
/// `[Workout]` equal, so those handlers do not run for it.
@MainActor
final class HistoryRefreshProbeTests: SwiftDataTestHarness {

    private func fetchWorkouts() throws -> [Workout] {
        try context.fetch(FetchDescriptor<Workout>(sortBy: [SortDescriptor(\.date)]))
    }

    func testAddingASetInPlaceLeavesTheWorkoutArrayEqual() throws {
        let exercise = Exercise(name: "Bench Press")
        context.insert(exercise)
        let item = WorkoutItem(exercise: exercise, setLogs: [])
        context.insert(Workout(items: [item]))
        try context.save()
        let before = try fetchWorkouts()

        item.setLogs.append(SetLog(indexInExercise: 0, kind: .working, reps: 5, weight: 100))
        try context.save()

        XCTAssertEqual(before, try fetchWorkouts())
    }

    func testChangingAWorkoutDateInPlaceLeavesTheWorkoutArrayEqual() throws {
        let workout = Workout(date: Date(timeIntervalSince1970: 1_700_000_000), items: [])
        context.insert(workout)
        try context.save()
        let before = try fetchWorkouts()

        workout.date = Date(timeIntervalSince1970: 1_700_500_000)
        try context.save()

        XCTAssertEqual(before, try fetchWorkouts())
    }

    func testCompletingAWorkoutInPlaceLeavesTheWorkoutArrayEqual() throws {
        let workout = Workout(items: [])
        context.insert(workout)
        try context.save()
        let before = try fetchWorkouts()

        workout.completedAt = .now
        try context.save()

        XCTAssertEqual(before, try fetchWorkouts())
    }
}
