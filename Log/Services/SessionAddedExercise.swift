import Foundation
import SwiftData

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

    // MARK: Removing

    /// Only an added exercise with nothing logged can be taken out again: the
    /// way back from adding the wrong one. A routine's exercise is skipped
    /// instead, and logged sets are never deleted this way.
    static func canRemove(_ exercise: PlanExercise, logs: [SetLog]) -> Bool {
        exercise.isAdded && logs.isEmpty
    }

    enum RemoveError: Error, Equatable {
        /// Not an added exercise, it has logged sets, or it is the only one.
        case notRemovable
    }

    /// What a session is left with once an exercise is out of it.
    struct Remainder {
        var plan: WorkoutPlan
        var sessionPlans: [UUID: SessionPlan]
        var currentSlotID: UUID?
        var skippedSlotIDs: Set<UUID>
    }

    /// Takes an added, unlogged exercise out of the session, in one save: its
    /// slot, its plan, and the empty `WorkoutItem` a switch may have left. The
    /// library exercise and the routine aren't touched.
    ///
    /// The exercise on screen stays; if it is the one removed, the next one
    /// takes its place (the previous one at the end).
    ///
    /// Throws with nothing changed, in memory or on disk, when it can't be
    /// removed or the save fails.
    @MainActor
    static func remove(
        slotID: UUID, from session: Remainder, workout: Workout, in ctx: ModelContext,
        save: ModelContextSave.Save = ModelContextSave.live
    ) throws -> Remainder {
        let items = workout.items.filter { $0.routineSlotID == slotID }
        guard
            let exercise = session.plan.blocks.lazy.flatMap(\.exercises)
                .first(where: { $0.routineSlotID == slotID }),
            canRemove(exercise, logs: items.flatMap(\.setLogs)),
            let neighbor = session.plan.slotID(from: slotID, offset: 1)
                ?? session.plan.slotID(from: slotID, offset: -1)
        else { throw RemoveError.notRemovable }

        var rest = session
        for i in rest.plan.blocks.indices {
            rest.plan.blocks[i].exercises.removeAll { $0.routineSlotID == slotID }
        }
        rest.plan.blocks.removeAll { $0.exercises.isEmpty }
        rest.sessionPlans[slotID] = nil
        rest.skippedSlotIDs.remove(slotID)
        if rest.currentSlotID == slotID { rest.currentSlotID = neighbor }

        let layout = SessionLayout(
            workoutID: workout.id, plan: rest.plan, currentSlotID: rest.currentSlotID,
            skippedSlotIDs: rest.skippedSlotIDs)
        let appState = BootstrapRoot.fetchOrCreateAppState(in: ctx)
        // Plans that can't be encoded stay as stored: an entry for a slot the
        // layout no longer has is ignored.
        let plans = try? SessionPrescription.encode(rest.sessionPlans)
        // A rollback traps on deleted objects the context never loaded.
        for item in items { _ = item.plannedPrescriptionSnapshot?.sets }
        try ModelContextSave.atomically(
            in: ctx, save: save,
            refreshing: [
                Workout.self, WorkoutItem.self, PlannedPrescriptionSnapshot.self,
                AppState.self, Exercise.self,
            ]
        ) {
            for item in items {
                workout.items.removeAll { $0 === item }
                ctx.delete(item)
            }
            try? layout.write(to: appState)
            if let plans { appState.sessionPlansJSON = plans }
        }
        return rest
    }
}

extension WorkoutPlan {

    /// Where an exercise goes unless another position is chosen: right after
    /// the unit `slotID` belongs to, else at the end.
    func defaultInsertion(after slotID: UUID?) -> Int {
        movableUnits.firstIndex { unit in
            unit.contains { blocks[$0].exercises.contains { $0.routineSlotID == slotID } }
        }.map { $0 + 1 } ?? movableUnits.count
    }

    /// Inserts `exercise` as a block of its own at position `destination`
    /// among the movable units (clamped), or, without one, right after the
    /// unit `slotID` belongs to. Never lands inside a superset.
    mutating func insert(
        _ exercise: PlanExercise, at destination: Int? = nil, after slotID: UUID? = nil
    ) {
        var units = movableUnits.map { $0.map { blocks[$0] } }
        let position = destination ?? defaultInsertion(after: slotID)
        units.insert(
            [PlanBlock(
                isSuperset: false, restAfterSeconds: nil, supersetRoundRestSeconds: nil,
                exercises: [exercise])],
            at: Swift.max(0, Swift.min(position, units.count)))
        blocks = units.flatMap { $0 }
    }
}
