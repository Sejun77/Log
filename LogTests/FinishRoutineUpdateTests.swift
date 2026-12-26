import Foundation
import SwiftData
import XCTest

@testable import Log

/// P8: the routine changes chosen at Finish are written in the same save as
/// the finished workout. Session: Bench 3 · Superset [Row 3, Curl 2] · Squat 3
/// · Plank 3.
@MainActor
final class FinishRoutineUpdateTests: ActiveSessionTestCase {

    private typealias Update = RoutineTemplateUpdate

    // MARK: - Helpers

    private func requests(_ s: Session) -> [Update.SlotRequest] {
        routineTemplateRequests(
            exercises: s.plan.blocks.flatMap(\.exercises), sessionPlans: s.sessions)
    }

    private func change(_ s: Session, _ name: String, _ kind: Update.PendingChange.Kind = .planChanges)
        throws -> Update.PendingChange
    {
        let id = try XCTUnwrap(
            s.plan.blocks.flatMap(\.exercises).first { $0.routineSlotID == s.id(name) }?.routineExerciseID)
        return Update.PendingChange(kind: kind, routineExerciseID: id)
    }

    /// What `finishWorkout` does. In `ctx` when given: a context that has
    /// loaded nothing, as after a relaunch.
    private func finish(
        _ s: Session, saving selection: Update.Selection, in ctx: ModelContext? = nil,
        save: ModelContextSave.Save = ModelContextSave.live
    ) throws {
        let ctx = ctx ?? context
        let id = s.workout.id
        let workout = try XCTUnwrap(
            try ctx.fetch(FetchDescriptor<Workout>(predicate: #Predicate { $0.id == id })).first)
        let update = try Update.prepare(
            requests(s), structure: SessionStructure(plan: s.plan, sessionPlans: s.sessions),
            selection: selection, in: ctx)
        try WorkoutLifecycleService.finish(
            workout: workout, appState: BootstrapRoot.fetchOrCreateAppState(in: ctx), in: ctx,
            save: save, history: HistoryRevision(), routineUpdate: update,
            finalize: {
                WorkoutFinalizer.finalize(workout, plan: s.plan, sessionPlans: s.sessions, in: ctx)
            })
    }

    @discardableResult
    private func add(
        _ name: String, to s: inout Session, at position: Int? = nil, after other: String? = nil,
        sets: Int = 3
    ) throws -> UUID {
        let exercise: Exercise
        if let known = try context.fetch(FetchDescriptor<Exercise>()).first(where: { $0.name == name }) {
            exercise = known
        } else {
            exercise = Exercise(name: name)
            context.insert(exercise)
            try context.save()
        }
        let added = SessionAddedExercise.make(exercise)
        let id = added.exercise.routineSlotID
        s.plan.insert(added.exercise, at: position, after: other.map(s.id))
        s.sessions[id] = added.session
        s.sessions[id]?.sets = sets
        return id
    }

    private func storedRoutine(_ s: Session, in ctx: ModelContext? = nil) throws -> Routine {
        let id = s.routine.id
        return try XCTUnwrap(
            try (ctx ?? ModelContext(container)).fetch(FetchDescriptor<Routine>()).first { $0.id == id })
    }

    /// The routine as stored: each block's exercises, in order.
    private func structure(_ s: Session, in ctx: ModelContext? = nil) throws -> [[String]] {
        let blocks = try storedRoutine(s, in: ctx).blocks.sorted { $0.order < $1.order }
        XCTAssertEqual(blocks.map(\.order), Array(blocks.indices), "orders are 0…n-1")
        return blocks.map { block in
            XCTAssertEqual(block.isSuperset, block.exercises.count > 1)
            return block.exercises.sorted { $0.order < $1.order }.map { $0.exercise?.name ?? "?" }
        }
    }

    private func routineSlot(_ s: Session, _ slotID: UUID, in ctx: ModelContext? = nil) throws
        -> RoutineExercise
    {
        try XCTUnwrap(
            try storedRoutine(s, in: ctx).blocks.flatMap(\.exercises).first { $0.slotID == slotID })
    }

    private func plan(_ s: Session, _ name: String) throws -> AlternativePrescriptionPayload {
        SlotPlanBundle.capture(from: try routineSlot(s, s.id(name)))
    }

    /// Every plan of the routine, by slot, plus its structure.
    private func everything(_ s: Session, in ctx: ModelContext? = nil) throws -> [String] {
        let routine = try storedRoutine(s, in: ctx)
        return try routine.blocks.sorted { $0.order < $1.order }.flatMap { block in
            try block.exercises.sorted { $0.order < $1.order }.map { slot in
                let encoder = JSONEncoder()
                encoder.outputFormatting = .sortedKeys
                let data = try encoder.encode(SlotPlanBundle.capture(from: slot))
                return "\(block.slotID) \(block.order) \(slot.slotID) \(slot.exercise?.name ?? "?") "
                    + String(decoding: data, as: UTF8.self)
            }
        }
    }

    private func edit(_ s: inout Session, _ name: String, _ change: (inout AlternativePrescriptionPayload) -> Void)
        throws
    {
        let id = s.id(name)
        let exercise = try XCTUnwrap(
            s.plan.blocks.flatMap(\.exercises).first { $0.routineSlotID == id })
        var session = try XCTUnwrap(s.sessions[id])
        var new = SessionPrescription.effective(session: session, exercise: exercise)
        change(&new)
        try SessionPrescription.commitEdit(new, to: &session, exercise: exercise, logged: .init())
        s.sessions[id] = session
    }

    private let fullEdit: (inout AlternativePrescriptionPayload) -> Void = {
        $0.sets = 4
        $0.repMax = 12
        $0.restSecondsBetweenSets = 150
        $0.effortModeRaw = EffortMode.custom.rawValue
        $0.customRIRTargets = [3, 2, 1, 0]
        $0.customRPETargets = [7, 8, 9, 10]
        $0.tempo = "3-0-1-0"
        $0.warmupSteps = [WarmupStepSnapshot(order: 0, kind: .fixedReps, reps: 5, weight: 40)]
        $0.techniques = [
            TechniquePlanSnapshot(
                order: 0, type: .dropset, dropPercent: 20, dropCount: 2,
                appliesToRaw: "lastWorkingSet", dropsetEffortRaw: "amrap")
        ]
        $0.slotNotes = "Pause"
    }

    /// A session with every kind of change, and everything chosen.
    private func busySession() throws -> (Session, Update.Selection, added: UUID) {
        var s = try start()
        try log(s, "Squat", index: 0, at: 1)
        try edit(&s, "Bench", fullEdit)
        s.plan.moveUnit(containing: s.id("Curl"), to: 0)
        let added = try add("Fly", to: &s, after: "Curl", sets: 5)
        try s.layout.persist(in: context)
        try SessionPrescription.persist(s.sessions, in: context)
        let selection = Update.Selection(
            changes: [try change(s, "Bench")], exerciseOrder: true, addedSlotIDs: [added])
        return (s, selection, added)
    }

    // MARK: - One save

    func testFinishAndRoutineChangesAreOneSave() throws {
        let (s, selection, added) = try busySession()
        let save = ScriptedSave(failOn: [])
        try finish(s, saving: selection, save: save.save)
        XCTAssertEqual(save.calls, 1)

        XCTAssertEqual(try structure(s), [["Row", "Curl"], ["Fly"], ["Bench"], ["Squat"], ["Plank"]])
        XCTAssertEqual(try plan(s, "Bench").customRIRTargets, [3, 2, 1, 0])
        XCTAssertEqual(try routineSlot(s, added).prescription?.sets, 5)
        XCTAssertNotNil(try persisted(Workout.self).first?.completedAt)
        XCTAssertEqual(try persisted(AppState.self).first?.workoutState, .idle)
        XCTAssertEqual(try recorded(s).flatMap(\.items).count, 6)
    }

    /// Nothing is half-written, the session is intact, and retries (after more
    /// than one failure) write everything once.
    func testAFailedFinishRollsBothBackAndARetrySavesBothOnce() throws {
        let (s, selection, added) = try busySession()
        let before = try everything(s)
        let state = s.appState
        let (layout, plans) = (state.sessionLayoutJSON, state.sessionPlansJSON)

        for _ in 0..<2 {
            XCTAssertThrowsError(
                try finish(s, saving: selection, save: ScriptedSave(failOn: [1]).save))
            XCTAssertFalse(context.hasChanges)
            XCTAssertEqual(try everything(s), before, "stored routine")
            XCTAssertEqual(try everything(s, in: context), before, "routine in memory")
            XCTAssertEqual(try persisted(RoutineExercise.self).count, 5)
            XCTAssertEqual(try persisted(RoutineBlock.self).count, 4)
            XCTAssertEqual(state.workoutState, .active)
            XCTAssertEqual(state.sessionLayoutJSON, layout)
            XCTAssertEqual(state.sessionPlansJSON, plans)
            XCTAssertNil(s.workout.completedAt)
            XCTAssertEqual(s.workout.items.count, 1)
            XCTAssertEqual(s.workout.items.first?.setLogs.count, 1)
        }

        try finish(s, saving: selection)
        XCTAssertEqual(try structure(s), [["Row", "Curl"], ["Fly"], ["Bench"], ["Squat"], ["Plank"]])
        XCTAssertEqual(
            try persisted(RoutineExercise.self).filter { $0.slotID == added }.count, 1)
        XCTAssertEqual(try persisted(RoutineExercise.self).count, 6)
        XCTAssertEqual(try persisted(RoutineBlock.self).count, 5)
        XCTAssertEqual(try persisted(SlotPrescription.self).count, 6)
        XCTAssertNotNil(try persisted(Workout.self).first?.completedAt)
    }

    /// After a relaunch the context has loaded none of what is changed, and
    /// SwiftData's rollback traps on deleted objects it never loaded.
    func testAFailureInAContextThatLoadedNothingRollsBackAndRetries() throws {
        var (s, selection, added) = try busySession()
        // Give the routine children that the save deletes.
        let slot = try routineSlot(s, s.id("Bench"), in: context)
        var stored = SlotPlanBundle.capture(from: slot)
        stored.warmupSteps = [
            WarmupStepSnapshot(order: 0, kind: .fixedReps, reps: 9, weight: 20),
            WarmupStepSnapshot(order: 1, kind: .fixedReps, reps: 4, weight: 50),
        ]
        stored.techniques = [TechniquePlanSnapshot(order: 0, type: .restPause, rounds: 2)]
        SlotPlanBundle.apply(stored, to: slot, in: context)
        // And switch another slot, with its replacement chosen.
        let press = Exercise(name: "Leg Press")
        context.insert(press)
        try context.save()
        let (b, e) = try XCTUnwrap(findSlotIndex(in: s.plan, routineSlotID: s.id("Plank")))
        s.plan.blocks[b].exercises[e].currentExerciseID = press.id
        selection.changes.insert(
            .init(
                kind: .replacement,
                routineExerciseID: try XCTUnwrap(s.plan.blocks[b].exercises[e].routineExerciseID)))
        let before = try everything(s)

        let fresh = ModelContext(container)
        fresh.autosaveEnabled = false
        XCTAssertThrowsError(
            try finish(s, saving: selection, in: fresh, save: ScriptedSave(failOn: [1]).save))
        XCTAssertFalse(fresh.hasChanges)
        XCTAssertEqual(try everything(s, in: fresh), before)
        XCTAssertEqual(try everything(s), before)

        try finish(s, saving: selection, in: fresh)
        XCTAssertEqual(
            try structure(s), [["Row", "Curl"], ["Fly"], ["Bench"], ["Squat"], ["Leg Press"]])
        XCTAssertEqual(try persisted(RoutineExercise.self).filter { $0.slotID == added }.count, 1)
        XCTAssertEqual(try plan(s, "Bench").warmupSteps.map(\.reps), [5])
        XCTAssertEqual(try persisted(WarmupStep.self).count, 1, "replaced steps are gone")
        XCTAssertEqual(
            try routineSlot(s, s.id("Plank")).prescription?.slotAlternatives.map(\.exerciseName),
            ["Plank"])
    }

    /// The pending edits' own save fails first: nothing has been touched yet.
    func testAFailedPendingSaveTouchesNothing() throws {
        let (s, selection, _) = try busySession()
        let before = try everything(s)
        s.workout.notes = "typed just before"
        XCTAssertThrowsError(
            try finish(s, saving: selection, save: ScriptedSave(failOn: [1]).save))
        XCTAssertEqual(try everything(s), before)
        XCTAssertEqual(s.workout.notes, "typed just before")
        XCTAssertNil(s.workout.completedAt)
        try finish(s, saving: selection)
        XCTAssertEqual(try structure(s).count, 5)
        XCTAssertEqual(try persisted(Workout.self).first?.notes, "typed just before")
    }

    // MARK: - What is chosen

    func testNothingChosenLeavesTheRoutineAlone() throws {
        let (s, _, _) = try busySession()
        let before = try everything(s)
        XCTAssertTrue(
            try Update.prepare(
                requests(s), structure: SessionStructure(plan: s.plan, sessionPlans: s.sessions),
                selection: .init(), in: context
            ).isEmpty)
        try finish(s, saving: .init())
        XCTAssertEqual(try everything(s), before)
        XCTAssertNotNil(try persisted(Workout.self).first?.completedAt)
    }

    func testEachKindOfChangeIsSavedAlone() throws {
        for kind in 0..<3 {
            tearDown()
            setUp()
            var (s, selection, _) = try busySession()
            let bench = try plan(s, "Bench")
            if kind != 0 { selection.changes = [] }
            if kind != 1 { selection.exerciseOrder = false }
            if kind != 2 { selection.addedSlotIDs = [] }
            try finish(s, saving: selection)

            let expected: [[String]] = switch kind {
            case 1: [["Row", "Curl"], ["Bench"], ["Squat"], ["Plank"]]
            // Still after the superset, wherever that is in the routine.
            case 2: [["Bench"], ["Row", "Curl"], ["Fly"], ["Squat"], ["Plank"]]
            default: [["Bench"], ["Row", "Curl"], ["Squat"], ["Plank"]]
            }
            XCTAssertEqual(try structure(s), expected, "\(kind)")
            XCTAssertEqual(try plan(s, "Bench") == bench, kind != 0, "\(kind)")
        }
    }

    // MARK: - Plans

    func testTheWholeEditedPlanIsSaved() throws {
        var s = try start()
        try edit(&s, "Bench", fullEdit)
        let others = try ["Row", "Curl", "Squat", "Plank"].map { try plan(s, $0) }
        let final = SessionPrescription.effective(
            session: s.sessions[s.id("Bench")], exercise: s.plan.blocks[0].exercises[0])
        try finish(s, saving: .init(changes: [try change(s, "Bench")]))
        XCTAssertEqual(try plan(s, "Bench"), final)
        XCTAssertEqual(try ["Row", "Curl", "Squat", "Plank"].map { try plan(s, $0) }, others)
    }

    /// History keeps the whole final plan whatever is saved to the routine.
    func testChosenSectionsOnlyAndHistoryKeepsTheRest() throws {
        var s = try start()
        try edit(&s, "Bench", fullEdit)
        // The routine changed meanwhile, in the same exercise.
        let slot = try routineSlot(s, s.id("Bench"), in: context)
        slot.prescription?.restSecondsAfterExercise = 77
        slot.prescription?.repMin = 6
        try context.save()

        let bench = try change(s, "Bench")
        try finish(
            s, saving: .init(
                changes: [bench], sections: [bench.routineExerciseID: [.warmups, .effort]]))

        let saved = try plan(s, "Bench")
        XCTAssertEqual(saved.warmupSteps.map(\.reps), [5])
        XCTAssertEqual(saved.effortModeRaw, EffortMode.custom.rawValue)
        XCTAssertEqual(saved.customRIRTargets, [3, 2, 1], "fitted to the routine's 3 sets")
        XCTAssertEqual([saved.sets, saved.repMin, saved.repMax], [3, 6, 10])
        XCTAssertEqual([saved.restSecondsBetweenSets, saved.restSecondsAfterExercise], [90, 77])
        XCTAssertNil(saved.tempo)
        XCTAssertTrue(saved.techniques.isEmpty)
        XCTAssertNil(saved.slotNotes)

        let item = try XCTUnwrap(try recorded(s).flatMap(\.items).first)
        XCTAssertEqual(item.plannedPrescriptionSnapshot?.sets, 4)
        XCTAssertEqual(item.plannedPrescriptionSnapshot?.tempo, "3-0-1-0")
        XCTAssertEqual(
            EffortTargetList.decode(item.plannedPrescriptionSnapshot?.customRIRTargetsRaw), [3, 2, 1, 0])
    }

    /// A session stored by an earlier build has no frozen base or edited plan.
    func testALegacySessionPlanStillSavesItsQuickEdits() throws {
        var s = try start()
        s.sessions[s.id("Bench")]?.basePlan = nil
        s.sessions[s.id("Bench")]?.sets = 6
        var expected = try plan(s, "Bench")
        expected.sets = 6
        try finish(s, saving: .init(changes: [try change(s, "Bench")]))
        XCTAssertEqual(try plan(s, "Bench"), expected)
    }

    // MARK: - Order

    /// A block added to the routine meanwhile keeps its place; one removed is
    /// not brought back; members keep their order.
    func testOrderAppliesToTheBlocksThatAreStillThere() throws {
        var s = try start()
        s.plan.moveUnit(containing: s.id("Plank"), to: 0)
        let routine = try storedRoutine(s, in: context)
        let squat = try XCTUnwrap(routine.blocks.first { $0.exercises.contains { $0.exercise?.name == "Squat" } })
        routine.blocks.removeAll { $0 === squat }
        context.delete(squat)
        let new = RoutineBlock(order: 1, exercises: [slot("Dip")])
        for block in routine.blocks where block.order >= 1 { block.order += 1 }
        context.insert(new)
        routine.blocks.append(new)
        for (i, block) in routine.blocks.sorted(by: { $0.order < $1.order }).enumerated() { block.order = i }
        try context.save()
        XCTAssertEqual(try structure(s), [["Bench"], ["Dip"], ["Row", "Curl"], ["Plank"]])

        try finish(s, saving: .init(exerciseOrder: true))
        XCTAssertEqual(try structure(s), [["Plank"], ["Dip"], ["Bench"], ["Row", "Curl"]])
    }

    /// Added exercises don't count as a reorder, and an unchanged order never
    /// undoes a reorder made in the routine.
    func testAnUnchangedOrderIsNotWritten() throws {
        var s = try start()
        try add("Fly", to: &s, at: 0)
        XCTAssertFalse(SessionStructure(plan: s.plan, sessionPlans: s.sessions).hasOrderChange)
        let routine = try storedRoutine(s, in: context)
        for block in routine.blocks { block.order = 3 - block.order }
        try context.save()
        try finish(s, saving: .init(exerciseOrder: true))
        XCTAssertEqual(try structure(s), [["Plank"], ["Squat"], ["Row", "Curl"], ["Bench"]])
    }

    /// The order chosen survives a relaunch before Finish.
    func testOrderAndAdditionsAfterAColdResume() throws {
        var (s, selection, _) = try busySession()
        let cold = try resumed(s)
        s.plan = cold.plan
        s.sessions = cold.sessions
        try finish(s, saving: selection)
        XCTAssertEqual(try structure(s), [["Row", "Curl"], ["Fly"], ["Bench"], ["Squat"], ["Plank"]])
        XCTAssertEqual(try plan(s, "Bench").sets, 4)
    }

    // MARK: - Added exercises

    /// Its complete final plan, once per slot; the unchosen one stays in
    /// History only, and the next workout starts with the new slots.
    func testAddedExercisesBecomeSlotsWithTheirFinalPlan() throws {
        var s = try start()
        let first = try add("Fly", to: &s, at: 0, sets: 4)
        let second = try add("Fly", to: &s, after: "Row", sets: 2)
        try add("Dip", to: &s)
        let last = try add("Bench", to: &s, sets: 1)
        let index = try XCTUnwrap(findSlotIndex(in: s.plan, routineSlotID: first))
        var session = try XCTUnwrap(s.sessions[first])
        let exercise = s.plan.blocks[index.0].exercises[index.1]
        var full = SessionPrescription.effective(session: session, exercise: exercise)
        fullEdit(&full)
        try SessionPrescription.commitEdit(full, to: &session, exercise: exercise, logged: .init())
        s.sessions[first] = session

        try finish(s, saving: .init(addedSlotIDs: [first, second, last]))

        XCTAssertEqual(
            try structure(s),
            [["Fly"], ["Bench"], ["Row", "Curl"], ["Fly"], ["Squat"], ["Plank"], ["Bench"]])
        XCTAssertEqual(SlotPlanBundle.capture(from: try routineSlot(s, first)), full)
        XCTAssertEqual(try routineSlot(s, second).prescription?.sets, 2)
        XCTAssertEqual(try recorded(s).flatMap(\.items).count, 9, "all of them are in History")
        XCTAssertEqual(
            StartWorkoutFromRoutineView.makePlan(from: try storedRoutine(s, in: context)).slotIDs.first,
            first)
    }

    /// Consecutive additions keep their order; a switched one is saved as the
    /// exercise it ended with.
    func testAdditionsInARowAndASwitchedOne() throws {
        var s = try start()
        let fly = try add("Fly", to: &s, after: "Bench")
        let dip = try add("Dip", to: &s, at: 2)
        let press = Exercise(name: "Press")
        context.insert(press)
        try context.save()
        let (b, e) = try XCTUnwrap(findSlotIndex(in: s.plan, routineSlotID: dip))
        s.plan.blocks[b].exercises[e].currentExerciseID = press.id
        try finish(s, saving: .init(addedSlotIDs: [fly, dip]))
        XCTAssertEqual(
            try structure(s), [["Bench"], ["Fly"], ["Press"], ["Row", "Curl"], ["Squat"], ["Plank"]])
    }

    /// Even without the rollback, an ID the routine has isn't added again.
    func testASlotTheRoutineAlreadyHasIsNotAddedAgain() throws {
        var s = try start()
        let fly = try add("Fly", to: &s)
        let selection = Update.Selection(addedSlotIDs: [fly])
        try finish(s, saving: selection)
        XCTAssertTrue(
            try Update.prepare(
                requests(s), structure: SessionStructure(plan: s.plan, sessionPlans: s.sessions),
                selection: selection, in: context
            ).isEmpty)
    }

    /// The routine or the exercise is gone: nothing is written, and the
    /// workout still finishes.
    func testNothingLeftToWriteTo() throws {
        for deletesRoutine in [true, false] {
            tearDown()
            setUp()
            var s = try start()
            let fly = try add("Fly", to: &s)
            let bench = try change(s, "Bench")
            s.sessions[s.id("Bench")]?.sets = 6
            if deletesRoutine {
                context.delete(s.routine)
            } else {
                context.delete(
                    try XCTUnwrap(try context.fetch(FetchDescriptor<Exercise>()).first { $0.name == "Fly" }))
            }
            try context.save()
            let selection = Update.Selection(
                changes: deletesRoutine ? [bench] : [], exerciseOrder: true, addedSlotIDs: [fly])
            XCTAssertTrue(
                try Update.prepare(
                    requests(s), structure: SessionStructure(plan: s.plan, sessionPlans: s.sessions),
                    selection: selection, in: context
                ).isEmpty)
            try finish(s, saving: selection)
            XCTAssertNotNil(try persisted(Workout.self).first?.completedAt)
        }
    }

    // MARK: - The sheet (slice 2)

    private func sheet(_ s: Session) -> RoutineChangesPresentation {
        RoutineChangesPresentation(
            plan: s.plan, sessionPlans: s.sessions, originalName: { _ in "Original" }, in: context)
    }

    private func names(_ lines: [RoutineChangesPresentation.Line]) -> [String] { lines.map(\.name) }

    private func library(_ name: String) throws -> Exercise {
        try XCTUnwrap(try context.fetch(FetchDescriptor<Exercise>()).first { $0.name == name })
    }

    private func switchTo(_ new: String, _ slot: String, in s: inout Session) throws {
        let exercise = Exercise(name: new)
        context.insert(exercise)
        try context.save()
        let (b, e) = try XCTUnwrap(findSlotIndex(in: s.plan, routineSlotID: s.id(slot)))
        s.plan.blocks[b].exercises[e].currentExerciseID = exercise.id
        s.plan.blocks[b].exercises[e].name = new
    }

    func testAnUntouchedSessionOffersNothing() throws {
        XCTAssertTrue(sheet(try start()).isEmpty)
    }

    func testDefaultsAndIndependentCategories() throws {
        var (s, _, added) = try busySession()
        try switchTo("Leg Press", "Plank", in: &s)
        let sheet = sheet(s)
        XCTAssertEqual(sheet.rows.map(\.title), ["Bench plan changes", "Original → Leg Press"])
        XCTAssertEqual(sheet.order, .init())
        XCTAssertEqual(sheet.added, [.init(id: added, name: "Fly")])

        let fresh = RoutineChangeSelection(sheet)
        XCTAssertEqual(
            fresh.selection, .init(changes: Set(sheet.rows.map(\.id))),
            "substitutions and plans on, order and additions off")

        var one = fresh
        one.toggleOrder()
        XCTAssertEqual(one.selection, .init(changes: fresh.selected, exerciseOrder: true))
        one = fresh
        one.toggleAdded(added)
        XCTAssertEqual(one.selection, .init(changes: fresh.selected, addedSlotIDs: [added]))
        for row in sheet.rows {
            one = fresh
            one.toggle(row.id)
            XCTAssertEqual(one.selection, .init(changes: fresh.selected.subtracting([row.id])))
        }

        // Only order and additions chosen is something to save.
        one = fresh
        sheet.rows.forEach { one.toggle($0.id) }
        XCTAssertNil(one.saveRequest)
        one.toggleOrder()
        XCTAssertEqual(one.saveRequest, .saveSelected(.init(exerciseOrder: true)))
    }

    /// The preview is what gets written, whichever boxes are checked.
    func testThePreviewIsWhatIsSaved() throws {
        for mask in 0..<8 {
            tearDown()
            setUp()
            var (s, _, fly) = try busySession()
            let second = try add("Fly", to: &s, at: 0, sets: 2)
            try switchTo("Leg Press", "Plank", in: &s)
            let sheet = sheet(s)
            XCTAssertEqual(sheet.added.map(\.name), ["Fly", "Fly"])
            var selection = RoutineChangeSelection(sheet)
            if mask & 1 != 0 { selection.toggleOrder() }
            if mask & 2 != 0 { selection.toggleAdded(fly) }
            if mask & 4 != 0 { selection.toggleAdded(second) }
            let preview = names(sheet.lines(
                reorders: selection.savesOrder, adding: selection.addedSlotIDs,
                renaming: selection.renaming))
            try finish(s, saving: try XCTUnwrap(selection.saveRequest).selection)
            XCTAssertEqual(try structure(s).map { $0.joined(separator: " + ") }, preview, "\(mask)")
            XCTAssertEqual(try recorded(s).flatMap(\.items).count, 7, "History has them all")
        }
    }

    /// First in the session is first in the routine, even when the session's own
    /// order isn't saved.
    func testAnExerciseAddedFirstGoesFirst() throws {
        var s = try start()
        s.plan.moveUnit(containing: s.id("Squat"), to: 0)
        let fly = try add("Fly", to: &s, at: 0)
        try finish(s, saving: .init(addedSlotIDs: [fly]))
        XCTAssertEqual(try structure(s), [["Fly"], ["Bench"], ["Row", "Curl"], ["Squat"], ["Plank"]])
    }

    /// Ordinary exercises move one by one, between and around supersets, to any
    /// position the session gives them.
    func testEveryOrderOfTheSessionIsSavedExactly() throws {
        for (from, to) in [("Bench", 3), ("Plank", 0), ("Squat", 1), ("Curl", 3), ("Bench", 2)] {
            tearDown()
            setUp()
            var s = try start()
            s.plan.moveUnit(containing: s.id(from), to: to)
            s.plan.moveUnit(containing: s.id("Squat"), to: 0)
            try finish(s, saving: .init(exerciseOrder: true))
            XCTAssertEqual(
                try structure(s), s.plan.blocks.map { $0.exercises.map(\.name) }, "\(from) to \(to)")
        }
    }

    // MARK: Changes that no longer apply

    func testWhatCannotBeSavedIsShownAndNamed() throws {
        var s = try start()
        try edit(&s, "Bench") { $0.sets = 5 }
        try edit(&s, "Squat") { $0.sets = 6 }
        let fly = try add("Fly", to: &s)
        let dip = try add("Dip", to: &s)
        let all = RoutineChangeSelection(sheet(s))
        var chosen = all.selection
        chosen.addedSlotIDs = [fly, dip]

        // Bench's slot now holds another exercise; Dip left the library.
        try routineSlot(s, s.id("Bench"), in: context).exercise = try library("Plank")
        context.delete(try library("Dip"))
        try context.save()
        let bench = try plan(s, "Bench")

        let sheet = sheet(s)
        XCTAssertEqual(sheet.rows.map(\.isAvailable), [false, true])
        XCTAssertEqual(sheet.added.map(\.isAvailable), [true, false])
        var selection = RoutineChangeSelection(sheet)
        XCTAssertEqual(selection.selected, [sheet.rows[1].id], "can't start checked")
        selection.toggle(sheet.rows[0].id)
        selection.toggleAdded(dip)
        XCTAssertEqual(selection.selection, .init(changes: [sheet.rows[1].id]), "or be checked")

        // Chosen before the routine changed: the rest is saved, these are named.
        let prepared = try Update.prepare(
            requests(s), structure: SessionStructure(plan: s.plan, sessionPlans: s.sessions),
            selection: chosen, in: context)
        XCTAssertFalse(prepared.isEmpty)
        XCTAssertEqual(sheet.titles(of: prepared.skipped), ["Bench plan changes", "Dip"])
        try finish(s, saving: chosen)
        XCTAssertEqual(try plan(s, "Bench"), bench, "never written to another exercise")
        XCTAssertEqual(try plan(s, "Squat").sets, 6)
        XCTAssertNoThrow(try routineSlot(s, fly))
    }

    func testADeletedRoutineLeavesEverythingUnavailable() throws {
        let (s, chosen, _) = try busySession()
        context.delete(s.routine)
        try context.save()
        let sheet = sheet(s)
        XCTAssertEqual(sheet.rows.map(\.isAvailable), [false])
        XCTAssertEqual(sheet.order?.isAvailable, false)
        XCTAssertEqual(sheet.added.map(\.isAvailable), [false])
        XCTAssertNil(RoutineChangeSelection(sheet).saveRequest)
        let prepared = try Update.prepare(
            requests(s), structure: SessionStructure(plan: s.plan, sessionPlans: s.sessions),
            selection: chosen, in: context)
        XCTAssertTrue(prepared.isEmpty)
        XCTAssertEqual(prepared.skipped, chosen)
    }

    // MARK: Conflicts

    func testOnlyTheSameValueChangedInBothPlacesIsAConflict() throws {
        var s = try start()
        try edit(&s, "Bench", fullEdit)
        func conflicts() -> Set<RoutinePlanSection>? { sheet(s).rows.first?.plan?.conflicts }
        XCTAssertEqual(conflicts(), [])

        let p = try XCTUnwrap(try routineSlot(s, s.id("Bench"), in: context).prescription)
        p.repMin = 6
        p.restSecondsAfterExercise = 77
        XCTAssertEqual(conflicts(), [], "the session changed other values of those sections")
        p.repMax = 12
        XCTAssertEqual(conflicts(), [], "the same change")
        p.repMax = 15
        p.restSecondsBetweenSets = 60
        p.tempo = "1-0-1-0"
        try context.save()
        XCTAssertEqual(conflicts(), [.setsAndTargets, .rest, .tempo])

        // Leaving the conflicting parts out keeps the routine's values.
        let row = try XCTUnwrap(sheet(s).rows.first)
        var selection = RoutineChangeSelection(rows: [row])
        for section in [RoutinePlanSection.setsAndTargets, .rest, .tempo] {
            selection.toggle(section, of: row)
        }
        XCTAssertEqual(selection.state(of: row), .mixed)
        try finish(s, saving: selection.selection)
        let saved = try plan(s, "Bench")
        XCTAssertEqual([saved.repMax, saved.restSecondsBetweenSets], [15, 60])
        XCTAssertEqual(saved.tempo, "1-0-1-0")
        XCTAssertEqual(saved.warmupSteps.count, 1)
        XCTAssertEqual(try recorded(s).flatMap(\.items).first?.plannedPrescriptionSnapshot?.sets, 4)
    }

    func testAReorderInBothPlacesIsAConflict() throws {
        var s = try start()
        s.plan.moveUnit(containing: s.id("Plank"), to: 0)
        XCTAssertEqual(sheet(s).order?.isConflicting, false)
        let blocks = try storedRoutine(s, in: context).blocks.sorted { $0.order < $1.order }
        (blocks[0].order, blocks[1].order) = (1, 0)
        try context.save()
        XCTAssertEqual(sheet(s).order?.isConflicting, true)
        // The routine already has the session's order: nothing to offer.
        for (i, name) in [("Plank"), ("Bench"), ("Row"), ("Squat")].enumerated() {
            blocks.first { $0.exercises.contains { $0.exercise?.name == name } }?.order = i
        }
        try context.save()
        XCTAssertNil(sheet(s).order)
    }

    // MARK: Techniques

    /// Techniques the exercise can't use never reach the session. Saving the
    /// techniques must not delete them, or call them a conflict.
    func testTechniquesTheSessionNeverHadAreKept() throws {
        let dip = Exercise(name: "Dip")
        dip.equipmentType = "Bodyweight"
        context.insert(dip)
        let slot = RoutineExercise(exercise: dip, order: 0, setTemplates: [])
        context.insert(slot)
        var stored = AlternativePrescriptionPayload(sets: 3, repMin: 5, repMax: 8)
        stored.techniques = [
            TechniquePlanSnapshot(order: 0, type: .dropset, dropPercent: 20, dropCount: 2),
            TechniquePlanSnapshot(order: 1, type: .restPause, rounds: 2),
        ]
        SlotPlanBundle.apply(stored, to: slot, in: context)
        let block = RoutineBlock(order: 0, exercises: [slot])
        context.insert(block)
        let routine = Routine(name: "Dips", blocks: [block])
        context.insert(routine)
        try context.save()

        let plan = StartWorkoutFromRoutineView.makePlan(from: routine)
        let exercise = try XCTUnwrap(plan.blocks.first?.exercises.first)
        XCTAssertEqual(exercise.techniquePlansSnapshot.map(\.type), [.restPause])
        var session = SlotPlanBundle.sessionBaseline(of: exercise)
        var edited = SessionPrescription.effective(session: session, exercise: exercise)
        edited.techniques[0].rounds = 4
        try SessionPrescription.commitEdit(edited, to: &session, exercise: exercise, logged: .init())

        let requests = routineTemplateRequests(
            exercises: [exercise], sessionPlans: [exercise.routineSlotID: session])
        let review = try XCTUnwrap(try Update.review(requests, in: context).first?.value)
        XCTAssertEqual(review.conflicts, [])
        try Update.apply(
            requests, selected: Set(Update.pendingChanges(for: requests)), in: context)
        let saved = SlotPlanBundle.capture(from: slot).techniques
        XCTAssertEqual(saved.map(\.type), [.restPause, .dropset])
        XCTAssertEqual(saved.map(\.rounds), [4, nil])
        XCTAssertEqual(saved.map(\.dropCount), [nil, 2])
        XCTAssertEqual(saved.map(\.order), [1, 2])
    }
}
