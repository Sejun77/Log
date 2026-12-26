import Foundation
import SwiftData
import XCTest

@testable import Log

/// Milestones 1 and 2 as one story at the service level, with a relaunch and a
/// failed save at every stage. `WorkoutIntegrationTests` does the same in the
/// running app; this one checks every stored value.
@MainActor
final class MilestoneTwoIntegrationTests: ActiveSessionTestCase {

    private func exercise(_ s: Session, _ slotID: UUID) throws -> PlanExercise {
        try XCTUnwrap(s.plan.blocks.flatMap(\.exercises).first { $0.routineSlotID == slotID })
    }

    private func library(_ name: String) throws -> Exercise {
        if let known = try context.fetch(FetchDescriptor<Exercise>()).first(where: { $0.name == name }) {
            return known
        }
        let new = Exercise(name: name)
        context.insert(new)
        try context.save()
        return new
    }

    private func add(_ name: String, to s: inout Session, after slotID: UUID) throws -> UUID {
        let added = SessionAddedExercise.make(try library(name))
        s.plan.insert(added.exercise, after: slotID)
        s.sessions[added.exercise.routineSlotID] = added.session
        return added.exercise.routineSlotID
    }

    private func edit(
        _ s: inout Session, _ slotID: UUID, _ change: (inout AlternativePrescriptionPayload) -> Void
    ) throws {
        let ex = try exercise(s, slotID)
        var session = try XCTUnwrap(s.sessions[slotID])
        var plan = SessionPrescription.effective(session: session, exercise: ex)
        change(&plan)
        try SessionPrescription.commitEdit(plan, to: &session, exercise: ex, logged: .init())
        s.sessions[slotID] = session
    }

    /// The view's switch: adapter, session plan, snapshots, new base.
    private func switchSlot(_ s: inout Session, _ slotID: UUID, to name: String, keep: Bool) throws {
        let (b, e) = try XCTUnwrap(findSlotIndex(in: s.plan, routineSlotID: slotID))
        let new = try library(name)
        var ex = s.plan.blocks[b].exercises[e]
        let outcome = ExerciseSwitchPlanAdapter.outcome(
            choice: keep ? .keepCurrentPlan : .resetPlan, current: s.sessions[slotID],
            oldMode: .strength, newMode: new.trackingMode,
            resetSource: .appDefaults(for: new.trackingMode))
        let previous = s.sessions[slotID]
        applySwitchSnapshots(
            to: &ex, outcome: outcome, previousSession: previous, equipment: new.equipmentType,
            setupNotes: nil, usesDuration: new.isTimeBased)
        ex.currentExerciseID = new.id
        ex.name = new.name
        s.plan.blocks[b].exercises[e] = ex
        var session = sessionPlanAfterSwitch(
            adapted: outcome.sessionPlan, previous: previous, appliedAlternativeID: nil)
        session.basePlan = SessionPrescription.capture(ex)
        // The switch's own empty item is what a relaunch knows the exercise by.
        for old in s.workout.items.filter({ $0.routineSlotID == slotID }) { context.delete(old) }
        s.workout.items.removeAll { $0.routineSlotID == slotID }
        let item = WorkoutItem(exercise: new, setLogs: [])
        WorkoutItemSnapshotWriter.populate(item, from: ex, liveSwappedExercise: new, in: context)
        s.workout.items.append(item)
        s.sessions[slotID] = session
    }

    private func persist(_ s: Session) throws {
        try s.layout.persist(in: context)
        try SessionPrescription.persist(s.sessions, in: context)
    }

    /// Quit and open: the plan, plans, order, position and skips as stored.
    private func relaunch(_ s: Session) throws -> Session {
        let cold = try resumed(s)
        let layout = try XCTUnwrap(try storedLayout(s))
        var after = s
        after.plan = cold.plan
        after.sessions = cold.sessions
        after.current = layout.currentSlotID
        after.skipped = layout.skippedSlotIDs
        return after
    }

    private func describe(_ s: Session) throws -> [String] {
        try s.plan.blocks.flatMap { block in
            try block.exercises.map { ex in
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                let plan = SessionPrescription.effective(
                    session: s.sessions[ex.routineSlotID], exercise: ex)
                return "\(ex.routineSlotID) \(ex.name) \(block.isSuperset) \(ex.isAdded) "
                    + String(decoding: try encoder.encode(plan), as: UTF8.self)
            }
        }
    }

    private func finish(
        _ s: Session, saving selection: RoutineTemplateUpdate.Selection,
        save: ModelContextSave.Save = ModelContextSave.live
    ) throws {
        let update = try RoutineTemplateUpdate.prepare(
            routineTemplateRequests(
                exercises: s.plan.blocks.flatMap(\.exercises), sessionPlans: s.sessions),
            structure: SessionStructure(plan: s.plan, sessionPlans: s.sessions),
            selection: selection, in: context)
        XCTAssertTrue(update.skipped.isEmpty)
        try WorkoutLifecycleService.finish(
            workout: s.workout, appState: s.appState, in: context, save: save,
            history: HistoryRevision(), routineUpdate: update,
            finalize: {
                WorkoutFinalizer.finalize(
                    s.workout, plan: s.plan, sessionPlans: s.sessions, in: self.context)
            })
    }

    private func sets(_ workoutID: UUID) throws -> [String] {
        let w = try XCTUnwrap(try persisted(Workout.self).first { $0.id == workoutID })
        return w.items.flatMap { item in
            item.setLogs.map { (item.exerciseNameSnapshot ?? "?", $0) }
        }
        .sorted { $0.1.timestamp < $1.1.timestamp }
        .map { "\($0) \($1.kindRaw) \($1.indexInExercise) \($1.subIndex ?? -1) \($1.reps) \($1.weight ?? 0)" }
    }

    /// Which sets a relaunched screen may show as logged for a slot.
    func testASlotsItemCountsOnlyForTheExerciseItHasNow() throws {
        var s = try start()
        try log(s, "Bench", index: 0, at: 1)
        let old = try XCTUnwrap(s.workout.items.first)
        XCTAssertTrue(recordsCurrentExercise(old, of: try exercise(s, s.id("Bench"))))
        let slotID = s.id("Bench")
        try switchSlot(&s, slotID, to: "Dip", keep: true)
        try log(s, slot: slotID, index: 0, at: 2, reps: 7)
        try persist(s)
        let after = try relaunch(s)
        let new = try XCTUnwrap(s.workout.items.first { $0.routineSlotID == slotID })
        XCTAssertTrue(recordsCurrentExercise(new, of: try exercise(after, slotID)))
        XCTAssertEqual(new.setLogs.map(\.reps), [7])
        let foreign = WorkoutItem(exercise: try library("Bench"), setLogs: [])
        XCTAssertFalse(recordsCurrentExercise(foreign, of: try exercise(after, slotID)))
        foreign.exercise = nil
        XCTAssertTrue(recordsCurrentExercise(foreign, of: try exercise(after, slotID)))
    }

    func testOneWorkoutThroughEveryStage() throws {
        var s = try start()
        let (bench, row, curl, squat, plank) = (
            s.id("Bench"), s.id("Row"), s.id("Curl"), s.id("Squat"), s.id("Plank"))

        // Every kind of plan edit.
        try edit(&s, bench) {
            $0.sets = 4
            $0.effortModeRaw = EffortMode.progression.rawValue
            $0.rirStart = 3
            $0.rirEnd = 0
            $0.rpeStart = 7
            $0.rpeEnd = 10
            $0.warmupSteps = [WarmupStepSnapshot(order: 0, kind: .percentage, reps: 8, percentOfWorking: 50)]
            $0.techniques = [
                TechniquePlanSnapshot(
                    order: 0, type: .dropset, dropPercent: 20, dropCount: 2,
                    appliesToRaw: "lastWorkingSet", dropsetEffortRaw: "amrap")
            ]
        }
        s.sessions[curl]?.repMax = 15
        // Warm-up, working and drop sets, and superset rounds across two slots.
        try log(s, slot: bench, index: -1, at: 1, reps: 5).kind = .warmup
        for i in 0..<4 { try log(s, slot: bench, index: i, at: Double(2 + i), reps: 10 - i) }
        let drop = try log(s, slot: bench, index: 4, at: 6, reps: 12)
        (drop.kind, drop.indexInExercise, drop.subIndex) = (.dropset, 3, 1)
        for i in 0..<2 {
            try log(s, slot: row, index: i, at: Double(10 + 2 * i), reps: 8)
            try log(s, slot: curl, index: i, at: Double(11 + 2 * i), reps: 9)
        }
        // Additions, one twice; one switched with Keep, one with Reset.
        let first = try add("Fly", to: &s, after: bench)
        let second = try add("Fly", to: &s, after: squat)
        try edit(&s, first) { $0.sets = 5 }
        try switchSlot(&s, first, to: "Dip", keep: true)
        try switchSlot(&s, squat, to: "Lunge", keep: false)
        try log(s, slot: first, index: 0, at: 20, reps: 6)
        s.plan.moveUnit(containing: row, to: 0)
        s.plan.moveUnit(containing: plank, to: 1)
        s.skipped = [plank]
        s.current = second
        try persist(s)

        let order = ["Row", "Curl", "Plank", "Bench", "Dip", "Lunge", "Fly"]
        XCTAssertEqual(s.names, order)
        let state = try describe(s)
        let logged = try sets(s.workout.id)
        XCTAssertEqual(logged.count, 11)

        // Two relaunches change nothing.
        for _ in 0..<2 {
            s = try relaunch(s)
            XCTAssertEqual(try describe(s), state)
            XCTAssertEqual(s.current, second)
            XCTAssertEqual(s.skipped, [plank])
            XCTAssertEqual(try sets(s.workout.id), logged)
            try persist(s)
        }

        // Finish: the sheet's choices, failing first.
        let benchID = try XCTUnwrap(try exercise(s, bench).routineExerciseID)
        let selection = RoutineTemplateUpdate.Selection(
            changes: [.init(kind: .planChanges, routineExerciseID: benchID)],
            sections: [benchID: [.setsAndTargets, .effort]],
            exerciseOrder: true, addedSlotIDs: [first])
        let shown = WorkoutFinalizer.unfinished(
            in: s.workout, plan: s.plan, sessionPlans: s.sessions, ctx: context)
        XCTAssertEqual(shown, .init(partial: 2, skipped: 3))
        let before = try persisted(Routine.self).first?.blocks.count
        XCTAssertThrowsError(try finish(s, saving: selection, save: failingSave))
        XCTAssertEqual(try persisted(Routine.self).first?.blocks.count, before)
        XCTAssertEqual(try sets(s.workout.id), logged)
        s = try relaunch(s)
        XCTAssertEqual(try describe(s), state, "a failed Finish and a relaunch keep the session")
        try finish(s, saving: selection)

        // History: every exercise, in order, with its final plan and its sets.
        let items = try recorded(s).flatMap(\.items)
        XCTAssertEqual(items.map { $0.exerciseNameSnapshot ?? "?" }, order)
        XCTAssertEqual(items.map(\.status), [.partial, .completed, .skipped, .completed, .partial, .skipped, .skipped])
        XCTAssertEqual(items.map(\.exercise?.name), order)
        XCTAssertEqual(items.map { $0.plannedPrescriptionSnapshot?.sets }, [3, 2, 3, 4, 5, AppSettings.defaultSets, AppSettings.defaultSets])
        XCTAssertEqual(items[1].plannedPrescriptionSnapshot?.repMax, 15)
        XCTAssertEqual(items[3].plannedPrescriptionSnapshot?.rirEnd, 0)
        XCTAssertNotNil(items[3].warmupStepsSnapshotData)
        XCTAssertNotNil(items[3].techniquePlansSnapshotData)
        XCTAssertEqual(try sets(s.workout.id), logged)
        let sequence = items.flatMap(\.setLogs).sorted { $0.timestamp < $1.timestamp }.map(\.sequence)
        XCTAssertEqual(sequence, Array(0..<11))

        // The routine: only what was chosen.
        let routine = try XCTUnwrap(try context.fetch(FetchDescriptor<Routine>()).first)
        let next = StartWorkoutFromRoutineView.makePlan(from: routine)
        XCTAssertEqual(names(next), ["Row", "Curl", "Plank", "Bench", "Dip", "Squat"])
        XCTAssertEqual(next.blocks.map(\.isSuperset), [true, false, false, false, false])
        let saved = next.blocks.flatMap(\.exercises)
        XCTAssertEqual(saved.map { $0.prescriptionSnapshot?.sets }, [3, 2, 3, 4, 5, 3])
        XCTAssertEqual(saved[1].prescriptionSnapshot?.repMax, 10, "Curl's change wasn't chosen")
        XCTAssertEqual(saved[3].prescriptionSnapshot?.rirStart, 3)
        XCTAssertTrue(saved[3].warmupStepsSnapshot.isEmpty, "nor were Bench's warm-ups")
        XCTAssertTrue(saved[3].techniquePlansSnapshot.isEmpty)

        // Editing the routine later never reaches the finished workout.
        let snapshots = items.map { $0.plannedPrescriptionSnapshot?.sets }
        for block in routine.blocks { for slot in block.exercises { slot.prescription?.sets = 9 } }
        try context.save()
        XCTAssertEqual(
            try recorded(s).flatMap(\.items).map { $0.plannedPrescriptionSnapshot?.sets }, snapshots)
    }
}
