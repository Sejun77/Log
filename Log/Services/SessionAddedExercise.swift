import Foundation

// ======================================================
// MARK: - Exercises added to a session (P6)
// ======================================================
//
// An exercise added during a workout is an ordinary slot of the session's plan
// with nothing behind it in the routine: its own new slot ID, no
// `routineExerciseID`, and `isAdded` set. Everything keyed by slot (logging,
// drafts, rest, plan edits, navigation, Finish) treats it like any other.
//
// What survives a relaunch is what already did for the other slots: the
// layout records the slot, its position and its exercise, and the slot's
// `SessionPlan.basePlan` its complete prescription. No routine slot is ever
// created or changed for it.

enum SessionAddedExercise {

    /// A new slot for `exercise`, with the session plan it starts from.
    ///
    /// Without a `prescription` it gets the app's defaults for its tracking
    /// type: what Reset Plan gives a switched-in exercise, and what a slot newly
    /// added to a routine starts with. A given one is applied as a prepared
    /// alternative's is, so parts the exercise can't use are left out.
    static func make(
        _ exercise: Exercise, prescription: AlternativePrescriptionPayload? = nil,
        slotID: UUID = UUID()
    ) -> (exercise: PlanExercise, session: SessionPlan) {
        let mode = exercise.trackingMode
        let outcome = ExerciseSwitchPlanAdapter.outcome(
            choice: prescription.map { .useAlternative($0) } ?? .resetPlan,
            current: nil, oldMode: mode, newMode: mode,
            resetSource: .appDefaults(for: mode))
        var slot = PlanExercise(
            id: exercise.id, routineExerciseID: nil,
            originalExerciseID: exercise.id, currentExerciseID: exercise.id,
            name: exercise.name, notes: exercise.notes, templates: [],
            isTimeBased: exercise.isTimeBased, routineSlotID: slotID,
            sourceBlockIsSuperset: false, sourceExerciseOrderInBlock: 0,
            isAdded: true)
        applySwitchSnapshots(
            to: &slot, outcome: outcome, equipment: exercise.equipmentType,
            setupNotes: exercise.setupDefaults, usesDuration: exercise.isTimeBased)
        let session = outcome.sessionPlan
        slot.templates = makeSwapDefaultTemplates(
            forExerciseID: exercise.id, isTimeBased: exercise.isTimeBased,
            setsHint: session.sets, restBetweenSetsHint: session.restSecondsBetweenSets,
            durationMinHint: session.durationMinSeconds,
            durationMaxHint: session.durationMaxSeconds)
        var plan = session
        plan.basePlan = SessionPrescription.capture(slot)
        return (slot, plan)
    }
}

extension WorkoutPlan {

    /// Inserts `exercise` as a block of its own at position `destination`
    /// among the movable units (clamped), or, without one, right after the
    /// unit `slotID` belongs to. Never lands inside a superset.
    mutating func insert(
        _ exercise: PlanExercise, at destination: Int? = nil, after slotID: UUID? = nil
    ) {
        var units = movableUnits.map { $0.map { blocks[$0] } }
        let following = units.firstIndex { unit in
            unit.contains { $0.exercises.contains { $0.routineSlotID == slotID } }
        }.map { $0 + 1 }
        let position = destination ?? following ?? units.count
        units.insert(
            [PlanBlock(
                isSuperset: false, restAfterSeconds: nil, supersetRoundRestSeconds: nil,
                exercises: [exercise])],
            at: Swift.max(0, Swift.min(position, units.count)))
        blocks = units.flatMap { $0 }
    }
}
