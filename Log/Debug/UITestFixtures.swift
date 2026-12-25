#if DEBUG && targetEnvironment(simulator)
import Foundation
import SwiftData

/// Data for UI tests that need more history than can be created through the UI.
///
/// Exists only in Debug Simulator builds, so no device or Release build contains
/// it, whatever arguments it is launched with. It also requires `--ui-testing`,
/// so it only ever adds to the store that flag has just emptied.
@MainActor
enum UITestFixtures {
    static let workoutHistoryArgument = "--ui-test-workout-history"
    static let workoutCount = 40
    static let exercisesPerWorkout = 2
    static let setsPerExercise = 2

    static func isWorkoutHistoryRequested(
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> Bool {
        arguments.contains("--ui-testing") && arguments.contains(workoutHistoryArgument)
    }

    static let planEditorArgument = "--ui-test-plan-editor"

    static func isPlanEditorRequested(
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> Bool {
        arguments.contains("--ui-testing") && arguments.contains(planEditorArgument)
    }

    /// One routine for the in-workout plan editor: a strength slot with
    /// warm-ups and a drop set, then a cardio slot with segments. No rests, so
    /// the rest timer never covers the screen. Two more exercises to switch to.
    static func seedPlanEditor(in ctx: ModelContext) {
        func exercise(_ name: String, equipment: String?, timed: Bool = false, cardio: Bool = false)
            -> Exercise
        {
            let exercise = Exercise(name: name, bodyPart: "Chest")
            exercise.equipmentType = equipment
            exercise.isTimeBased = timed
            exercise.isCardio = cardio
            ctx.insert(exercise)
            return exercise
        }
        var strength = AlternativePrescriptionPayload()
        strength.sets = 3
        strength.repMin = 8
        strength.repMax = 10
        strength.rir = 2
        strength.rpe = 8
        strength.effortModeRaw = EffortMode.single.rawValue
        strength.warmupSteps = [
            WarmupStepSnapshot(order: 0, kind: .fixedReps, reps: 12, weight: 20),
            WarmupStepSnapshot(order: 1, kind: .fixedReps, reps: 6, weight: 40),
        ]
        strength.techniques = [
            TechniquePlanSnapshot(
                order: 0, type: .dropset, dropPercent: 20, dropCount: 2,
                appliesToRaw: "lastWorkingSet", dropsetEffortRaw: "amrap")
        ]
        var cardio = AlternativePrescriptionPayload()
        cardio.sets = 1
        cardio.usesDuration = true
        cardio.durationMaxSeconds = 1200
        if let work = try? CardioSegment(kind: .work, durationSeconds: 600),
            let group = try? CardioSegmentGroup(segments: [work])
        {
            cardio.cardioSegments = try? CardioSegmentPlan(groups: [group])
        }
        let slots = [
            (exercise("Fixture Bench", equipment: "Barbell"), strength),
            (exercise("Fixture Run", equipment: nil, timed: true, cardio: true), cardio),
        ]
        let blocks = slots.enumerated().map { order, slot in
            let item = RoutineExercise(exercise: slot.0, order: 0, setTemplates: [])
            ctx.insert(item)
            SlotPlanBundle.apply(slot.1, to: item, in: ctx)
            return RoutineBlock(order: order, exercises: [item])
        }
        ctx.insert(Routine(name: "Plan Fixture", blocks: blocks))
        _ = exercise("Fixture Row", equipment: "Barbell")
        _ = exercise("Fixture Plank", equipment: nil, timed: true)
        try? ctx.save()
    }

    static let sessionLayoutArgument = "--ui-test-session-layout"

    static func isSessionLayoutRequested(
        arguments: [String] = ProcessInfo.processInfo.arguments
    ) -> Bool {
        arguments.contains("--ui-testing") && arguments.contains(sessionLayoutArgument)
    }

    /// Bench · Superset [Row, Curl] · Squat, with rests long enough to still be
    /// running a few screens later.
    static func seedSessionLayout(in ctx: ModelContext) {
        func slot(_ name: String, sets: Int, order: Int = 0) -> RoutineExercise {
            let exercise = Exercise(name: name, bodyPart: "Chest")
            exercise.equipmentType = "Barbell"
            ctx.insert(exercise)
            let slot = RoutineExercise(exercise: exercise, order: order, setTemplates: [])
            slot.prescription = SlotPrescription(
                sets: sets, repMin: 8, repMax: 10,
                restSecondsBetweenSets: 300, restSecondsAfterExercise: 300, rir: 2)
            ctx.insert(slot)
            return slot
        }
        let superset = RoutineBlock(
            isSuperset: true, order: 1,
            exercises: [
                slot("Fixture Row", sets: 2), slot("Fixture Curl", sets: 2, order: 1),
            ])
        superset.supersetRoundRestSeconds = 200
        let blocks = [
            RoutineBlock(order: 0, exercises: [slot("Fixture Bench", sets: 2)]), superset,
            RoutineBlock(order: 2, exercises: [slot("Fixture Squat", sets: 1)]),
        ]
        ctx.insert(Routine(name: "Layout Fixture", blocks: blocks))
        try? ctx.save()
    }

    /// One routine, and completed workouts on the days before today, newest first.
    static func seedWorkoutHistory(in ctx: ModelContext) {
        let exercises = (1...exercisesPerWorkout).map { number in
            let exercise = Exercise(name: "Fixture Exercise \(number)", bodyPart: "Chest")
            ctx.insert(exercise)
            return exercise
        }

        let slot = RoutineExercise(exercise: exercises[0], order: 0, setTemplates: [])
        slot.prescription = SlotPrescription(
            sets: 3, repMin: 8, repMax: 10,
            restSecondsBetweenSets: 90, restSecondsAfterExercise: 120, rir: 2)
        let routine = Routine(
            name: "Fixture Routine", blocks: [RoutineBlock(order: 0, exercises: [slot])])
        ctx.insert(routine)

        for day in 1...workoutCount {
            let date = Calendar.current.date(byAdding: .day, value: -day, to: .now) ?? .now
            let items = exercises.map { exercise in
                WorkoutItem(
                    exercise: exercise,
                    setLogs: (0..<setsPerExercise).map { set in
                        SetLog(indexInExercise: set, kind: .working, reps: 8, weight: 60)
                    })
            }
            let workout = Workout(
                date: date, routineName: routine.name, routineID: routine.id, items: items)
            workout.completedAt = date
            ctx.insert(workout)
        }
        try? ctx.save()
    }
}
#endif
