import Foundation
import SwiftData
import XCTest

@testable import Log

/// P3 — at Finish, History records every exercise left in the session with
/// its final prescription (P2 base + quick edits), its status and position,
/// and every set's chronological sequence, inside Finish's single save.
@MainActor
final class WorkoutFinalizerTests: SwiftDataTestHarness {

    // MARK: - Fixtures

    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func exercise(_ name: String, equipment: String? = "Barbell",
                          timeBased: Bool = false, cardio: Bool = false) -> Exercise {
        let e = Exercise(name: name)
        e.isTimeBased = timeBased
        e.isCardio = cardio
        e.equipmentType = equipment
        context.insert(e)
        return e
    }

    private func slot(_ name: String, sets: Int, order: Int) -> RoutineExercise {
        let p = SlotPrescription(sets: sets, repMin: 8, repMax: 10, restSecondsBetweenSets: 90)
        context.insert(p)
        let re = RoutineExercise(exercise: exercise(name), order: order, setTemplates: [])
        re.prescription = p
        context.insert(re)
        return re
    }

    /// The bench slot carries every kind of plan field.
    private func richBench() -> RoutineExercise {
        let p = SlotPrescription(
            sets: 4, repMin: 5, repMax: 8,
            restSecondsBetweenSets: 180, restSecondsAfterExercise: 240,
            rir: 2, rpe: 8, tempo: "3-1-1-0",
            effortModeRaw: EffortMode.progression.rawValue,
            rirStart: 3, rirEnd: 1, rpeStart: 7, rpeEnd: 9)
        context.insert(p)
        p.setCustomEffortTargets([3, 2, 1.5, 0], metric: .rir)
        let scheme = WarmupScheme(name: "Ramp")
        context.insert(scheme)
        let s0 = WarmupStep(order: 0, kind: .percentage, reps: 8, percentOfWorking: 40, restSecondsAfter: 60)
        let s1 = WarmupStep(order: 1, kind: .fixedReps, reps: 3, restSecondsAfter: 90, weight: 80)
        context.insert(s0)
        context.insert(s1)
        scheme.steps = [s0, s1]
        p.warmupScheme = scheme
        let drop = TechniquePlan(
            order: 0, type: .dropset, restSeconds: 10, dropPercent: 20, dropCount: 2,
            appliesToRaw: "lastWorkingSet", dropsetEffortRaw: "amrap")
        let pause = TechniquePlan(
            order: 1, type: .restPause, reps: 4, restSeconds: 15, rounds: 3,
            appliesToRaw: "allWorkingSets")
        context.insert(drop)
        context.insert(pause)
        p.techniquePlans = [drop, pause]
        let re = RoutineExercise(exercise: exercise("Bench Press"), order: 0, setTemplates: [])
        re.prescription = p
        re.templateNotes = "Belt on top sets"
        context.insert(re)
        return re
    }

    /// Bench (rich) · Superset [Row 3, Curl 2] · Squat 3.
    private func routine() -> (Routine, bench: RoutineExercise) {
        let bench = richBench()
        let b0 = RoutineBlock(isSuperset: false, order: 0, exercises: [bench])
        let b1 = RoutineBlock(isSuperset: true, order: 1, exercises: [
            slot("Row", sets: 3, order: 0), slot("Curl", sets: 2, order: 1),
        ])
        let b2 = RoutineBlock(isSuperset: false, order: 2, exercises: [slot("Squat", sets: 3, order: 0)])
        [b0, b1, b2].forEach { context.insert($0) }
        let r = Routine(name: "Full", blocks: [b0, b1, b2])
        context.insert(r)
        return (r, bench)
    }

    private func cardioRoutine() throws -> Routine {
        let p = SlotPrescription(sets: 1, restSecondsBetweenSets: 0)
        p.usesDuration = true
        p.durationMinSeconds = 1500
        p.durationMaxSeconds = 1800
        p.targetDistanceMeters = 5000
        p.targetDistanceUnitRaw = "km"
        context.insert(p)
        p.cardioSegmentsData = try JSONEncoder().encode(try CardioSegmentPlan(groups: [
            CardioSegmentGroup(segments: [
                CardioSegment(kind: .warmUp, durationSeconds: 300),
                CardioSegment(kind: .work, durationSeconds: 1200),
            ])
        ]))
        let re = RoutineExercise(
            exercise: exercise("Treadmill", equipment: nil, timeBased: true, cardio: true),
            order: 0, setTemplates: [])
        re.prescription = p
        context.insert(re)
        let block = RoutineBlock(isSuperset: false, order: 0, exercises: [re])
        context.insert(block)
        let r = Routine(name: "Run", blocks: [block])
        context.insert(r)
        return r
    }

    /// A started session: the view's start sequence, its workout and AppState,
    /// and the session plans stored.
    private struct Session {
        var plan: WorkoutPlan
        var sessions: [UUID: SessionPlan]
        let workout: Workout
        let appState: AppState
    }

    private func start(_ routine: Routine) throws -> Session {
        var plan = StartWorkoutFromRoutineView.makePlan(from: routine)
        var sessions: [UUID: SessionPlan] = [:]
        for ex in plan.blocks.flatMap(\.exercises) {
            if let snap = ex.prescriptionSnapshot {
                sessions[ex.routineSlotID] = SessionPlan(
                    from: snap, notes: ex.templateNotesSnapshot, alternatives: ex.alternativesSnapshot)
            } else {
                var p = SessionPlan()
                p.slotNotes = ex.templateNotesSnapshot
                sessions[ex.routineSlotID] = p
            }
        }
        _ = SessionPrescription.freezeOrRestore(plan: &plan, sessionPlans: &sessions)
        let workout = Workout(date: t0, routineName: routine.name, routineID: routine.id, items: [])
        context.insert(workout)
        let appState = BootstrapRoot.fetchOrCreateAppState(in: context)
        appState.workoutState = .active
        appState.activeWorkoutID = workout.id
        try SessionPrescription.persist(sessions, in: context)
        return Session(plan: plan, sessions: sessions, workout: workout, appState: appState)
    }

    private func slotExercise(_ s: Session, _ name: String) throws -> PlanExercise {
        try XCTUnwrap(s.plan.blocks.flatMap(\.exercises).first { $0.name == name })
    }

    private func fetchExercise(_ id: UUID) throws -> Exercise {
        try XCTUnwrap(try context.fetch(FetchDescriptor<Exercise>()).first { $0.id == id })
    }

    /// The view's `appendSetLog`: the slot's item is created on its first set
    /// with the plan's (base) snapshots, then the set is appended and saved.
    @discardableResult
    private func log(
        _ s: Session, _ name: String, index: Int, kind: SetKind = .working,
        sub: Int? = nil, at seconds: TimeInterval, reps: Int = 8, weight: Double? = 60
    ) throws -> SetLog {
        let planEx = try slotExercise(s, name)
        let item: WorkoutItem
        if let existing = s.workout.items.first(where: { $0.routineSlotID == planEx.routineSlotID }) {
            item = existing
        } else {
            item = WorkoutItem(exercise: try fetchExercise(planEx.currentExerciseID), setLogs: [])
            WorkoutItemSnapshotWriter.populate(item, from: planEx, liveSwappedExercise: nil, in: context)
            s.workout.items.append(item)
        }
        let set = SetLog(
            indexInExercise: index, kind: kind, reps: reps, weight: weight,
            timestamp: t0.addingTimeInterval(seconds), subIndex: sub)
        item.setLogs.append(set)
        try context.save()
        return set
    }

    /// Finish from the Active Workout screen.
    private func finish(_ s: Session, save: ModelContextSave.Save = ModelContextSave.live) throws {
        let (plan, sessions, workout) = (s.plan, s.sessions, s.workout)
        try WorkoutLifecycleService.finish(
            workout: workout, appState: s.appState, in: context, save: save,
            history: HistoryRevision(),
            finalize: { WorkoutFinalizer.finalize(workout, plan: plan, sessionPlans: sessions, in: self.context) })
    }

    /// The finished workout as the store holds it.
    private func stored(_ s: Session) throws -> Workout {
        let id = s.workout.id
        return try XCTUnwrap(try persisted(Workout.self).first { $0.id == id })
    }

    private func item(_ w: Workout, _ name: String) throws -> WorkoutItem {
        try XCTUnwrap(w.items.first { $0.exerciseNameSnapshot == name }, "no item for \(name)")
    }

    private func groupedNames(_ w: Workout) -> [[String]] {
        groupItemsBySourceBlock(w.items).map { $0.items.map { $0.exerciseNameSnapshot ?? "?" } }
    }

    // MARK: - Final prescription

    func testTheFinalSnapshotRecordsTheCompleteSessionPrescription() throws {
        let (r, _) = routine()
        var s = try start(r)
        let bench = try slotExercise(s, "Bench Press")
        let performed = try log(s, "Bench Press", index: 0, at: 10, reps: 5, weight: 100)
        XCTAssertEqual(s.workout.items.first?.plannedPrescriptionSnapshot?.sets, 4, "created with the base")
        // Quick edits made after the item was created.
        s.sessions[bench.routineSlotID]?.sets = 5
        s.sessions[bench.routineSlotID]?.tempo = "2-0-2-0"
        s.sessions[bench.routineSlotID]?.restSecondsBetweenSets = 150
        s.sessions[bench.routineSlotID]?.slotNotes = "Session note"

        try finish(s)

        let rec = try item(try stored(s), "Bench Press")
        let snap = try XCTUnwrap(rec.plannedPrescriptionSnapshot)
        XCTAssertEqual(snap.sets, 5)
        XCTAssertEqual(snap.tempo, "2-0-2-0")
        XCTAssertEqual(snap.restSecondsBetweenSets, 150)
        XCTAssertEqual(snap.restSecondsAfterExercise, 240)
        XCTAssertEqual(snap.repMin, 5)
        XCTAssertEqual(snap.repMax, 8)
        XCTAssertEqual(snap.effortModeRaw, EffortMode.progression.rawValue)
        XCTAssertEqual(snap.rirStart, 3)
        XCTAssertEqual(snap.rirEnd, 1)
        XCTAssertEqual(snap.customRIRTargetsRaw, bench.prescriptionSnapshot?.customRIRTargetsRaw)
        XCTAssertEqual(snap.equipment, "Barbell")
        XCTAssertEqual(rec.templateNotesSnapshot, "Session note")
        let warmups = try JSONDecoder().decode(
            [WarmupStepSnapshot].self, from: try XCTUnwrap(rec.warmupStepsSnapshotData))
        XCTAssertEqual(warmups, bench.warmupStepsSnapshot)
        XCTAssertEqual(warmups.count, 2)
        let techniques = try JSONDecoder().decode(
            [TechniquePlanSnapshot].self, from: try XCTUnwrap(rec.techniquePlansSnapshotData))
        XCTAssertEqual(techniques, bench.techniquePlansSnapshot)
        XCTAssertEqual(techniques.count, 2)
        // One snapshot per item: the replaced one is gone.
        XCTAssertEqual(try persisted(PlannedPrescriptionSnapshot.self).count, 4)
        // Performance untouched.
        let set = try XCTUnwrap(rec.setLogs.first)
        XCTAssertEqual(set.reps, 5)
        XCTAssertEqual(set.weight, 100)
        XCTAssertEqual(set.timestamp, performed.timestamp)
    }

    func testARoutineEditedMidWorkoutNeitherLeaksIntoHistoryNorIsChangedByFinish() throws {
        let (r, benchSlot) = routine()
        var s = try start(r)
        let bench = try slotExercise(s, "Bench Press")
        s.sessions[bench.routineSlotID]?.sets = 6
        // The routine is edited during the workout.
        benchSlot.prescription?.sets = 9
        benchSlot.prescription?.tempo = "1-1-1-1"
        benchSlot.prescription?.techniquePlans = []
        try context.save()

        try finish(s)

        let rec = try item(try stored(s), "Bench Press")
        XCTAssertEqual(rec.plannedPrescriptionSnapshot?.sets, 6, "the session's plan")
        XCTAssertEqual(rec.plannedPrescriptionSnapshot?.tempo, "3-1-1-0", "the frozen base, not the routine")
        XCTAssertNotNil(rec.techniquePlansSnapshotData)
        let routineSlot = try XCTUnwrap(
            try persisted(RoutineExercise.self).first { $0.slotID == benchSlot.slotID })
        XCTAssertEqual(routineSlot.prescription?.sets, 9, "Finish never writes the routine")
        XCTAssertEqual(routineSlot.prescription?.tempo, "1-1-1-1")
        XCTAssertEqual(routineSlot.prescription?.techniquePlans.count, 0)
    }

    func testCardioRecordsSegmentsDistanceAndDurationEvenWithNoSetLogged() throws {
        let r = try cardioRoutine()
        var s = try start(r)
        let run = try slotExercise(s, "Treadmill")
        s.sessions[run.routineSlotID]?.durationMaxSeconds = 2000

        try finish(s)

        let rec = try item(try stored(s), "Treadmill")
        XCTAssertEqual(rec.status, .skipped)
        XCTAssertTrue(rec.setLogs.isEmpty)
        let snap = try XCTUnwrap(rec.plannedPrescriptionSnapshot)
        XCTAssertTrue(snap.usesDuration)
        XCTAssertEqual(snap.durationMinSeconds, 1500)
        XCTAssertEqual(snap.durationMaxSeconds, 2000)
        XCTAssertEqual(snap.targetDistanceMeters, 5000)
        XCTAssertEqual(snap.targetDistanceUnitRaw, "km")
        XCTAssertEqual(snap.structuredCardioPlan, run.prescriptionSnapshot?.structuredCardioPlan)
        XCTAssertNotNil(snap.structuredCardioPlan)
    }

    func testASubstitutedExerciseRecordsTheNewExerciseAndItsSessionPlan() throws {
        let (r, _) = routine()
        var s = try start(r)
        let slotID = try slotExercise(s, "Bench Press").routineSlotID
        let incline = exercise("Incline Press", equipment: "Dumbbell")
        // The view's Keep Current Plan switch, then a fresh item for the slot.
        let outcome = ExerciseSwitchPlanAdapter.outcome(
            choice: .keepCurrentPlan, current: s.sessions[slotID], oldMode: .strength,
            newMode: .strength, resetSource: .appDefaults(for: .strength))
        applySwitchSnapshots(
            to: &s.plan.blocks[0].exercises[0], outcome: outcome,
            equipment: incline.equipmentType, setupNotes: incline.setupDefaults, usesDuration: false)
        s.sessions[slotID] = sessionPlanAfterSwitch(
            adapted: outcome.sessionPlan, previous: s.sessions[slotID], appliedAlternativeID: nil)
        s.plan.blocks[0].exercises[0].currentExerciseID = incline.id
        s.plan.blocks[0].exercises[0].name = incline.name
        s.sessions[slotID]?.basePlan = SessionPrescription.capture(s.plan.blocks[0].exercises[0])
        let switchItem = WorkoutItem(exercise: incline, setLogs: [])
        WorkoutItemSnapshotWriter.populate(
            switchItem, from: s.plan.blocks[0].exercises[0], liveSwappedExercise: incline, in: context)
        s.workout.items.append(switchItem)
        try context.save()
        s.sessions[slotID]?.sets = 6
        try log(s, "Incline Press", index: 0, at: 5)

        try finish(s)

        let w = try stored(s)
        XCTAssertEqual(w.items.filter { $0.routineSlotID == slotID }.count, 1)
        let rec = try item(w, "Incline Press")
        XCTAssertEqual(rec.exercise?.id, incline.id)
        XCTAssertEqual(rec.plannedPrescriptionSnapshot?.sets, 6)
        XCTAssertEqual(rec.plannedPrescriptionSnapshot?.equipment, "Dumbbell")
        XCTAssertEqual(rec.status, .partial)
        XCTAssertNil(w.items.first { $0.exerciseNameSnapshot == "Bench Press" })
    }

    // MARK: - Every exercise, status, order

    func testUnloggedExercisesAreRecordedAsSkippedInTheirFinalPosition() throws {
        let (r, _) = routine()
        let s = try start(r)
        for i in 0..<3 { try log(s, "Squat", index: i, at: Double(i)) }

        try finish(s)

        let w = try stored(s)
        XCTAssertEqual(w.items.count, 4)
        XCTAssertEqual(groupedNames(w), [["Bench Press"], ["Row", "Curl"], ["Squat"]])
        XCTAssertEqual(try item(w, "Bench Press").status, .skipped)
        XCTAssertEqual(try item(w, "Row").status, .skipped)
        XCTAssertEqual(try item(w, "Curl").status, .skipped)
        XCTAssertEqual(try item(w, "Squat").status, .completed)
        XCTAssertEqual(w.items.compactMap(\.sessionOrder).sorted(), [0, 1, 2, 3])
        XCTAssertEqual(try item(w, "Bench Press").sessionOrder, 0)
        XCTAssertEqual(try item(w, "Squat").sessionOrder, 3)
        for name in ["Bench Press", "Row", "Curl"] {
            XCTAssertNotNil(try item(w, name).plannedPrescriptionSnapshot, "\(name) has its plan")
        }
    }

    func testStatusCountsWorkingSetsOnlyNotWarmupsOrDropSets() throws {
        let (r, _) = routine()
        var s = try start(r)
        let bench = try slotExercise(s, "Bench Press")
        s.sessions[bench.routineSlotID]?.sets = 3
        // Bench: 2 warm-ups, 2 working sets, 2 drops → partial (2 of 3).
        try log(s, "Bench Press", index: -1, kind: .warmup, at: 1)
        try log(s, "Bench Press", index: -2, kind: .warmup, at: 2)
        try log(s, "Bench Press", index: 0, at: 3)
        try log(s, "Bench Press", index: 1, at: 4)
        try log(s, "Bench Press", index: 1, kind: .dropset, sub: 0, at: 5)
        try log(s, "Bench Press", index: 1, kind: .dropset, sub: 1, at: 6)
        // Row: warm-up only → partial, not skipped and not completed.
        try log(s, "Row", index: -1, kind: .warmup, at: 7)
        // Curl: both prescribed sets → completed.
        try log(s, "Curl", index: 0, at: 8)
        try log(s, "Curl", index: 1, at: 9)

        try finish(s)

        let w = try stored(s)
        XCTAssertEqual(try item(w, "Bench Press").status, .partial)
        XCTAssertEqual(try item(w, "Row").status, .partial)
        XCTAssertEqual(try item(w, "Curl").status, .completed)
        XCTAssertEqual(try item(w, "Squat").status, .skipped)
    }

    func testTheStatusRule() {
        func logs(_ specs: [(Int, Int?)]) -> [SetLog] {
            specs.map { SetLog(indexInExercise: $0.0, reps: 5, weight: nil, subIndex: $0.1) }
        }
        typealias F = WorkoutFinalizer
        XCTAssertEqual(F.status(of: [], prescribedWorkingSets: 3), .skipped)
        XCTAssertEqual(F.status(of: logs([(-1, nil)]), prescribedWorkingSets: 3), .partial)
        XCTAssertEqual(F.status(of: logs([(0, nil), (0, 0), (0, 1)]), prescribedWorkingSets: 2), .partial)
        XCTAssertEqual(F.status(of: logs([(0, nil), (1, nil)]), prescribedWorkingSets: 2), .completed)
        XCTAssertEqual(F.status(of: logs([(0, nil), (1, nil), (2, nil)]), prescribedWorkingSets: 2), .completed)
        // A duplicate row for the same set counts once.
        XCTAssertEqual(F.status(of: logs([(0, nil), (0, nil)]), prescribedWorkingSets: 2), .partial)
    }

    // MARK: - Set sequence

    func testSetSequenceFollowsLoggingOrderAcrossExercisesWithDeterministicTies() throws {
        let (r, _) = routine()
        let s = try start(r)
        // A superset alternates; Squat's warm-up and first set and Bench's
        // first set share one timestamp.
        let row0 = try log(s, "Row", index: 0, at: 10)
        let curl0 = try log(s, "Curl", index: 0, at: 20)
        let row1 = try log(s, "Row", index: 1, at: 30)
        let curl1 = try log(s, "Curl", index: 1, at: 40)
        let squat0 = try log(s, "Squat", index: 0, at: 50)
        let squatWarm = try log(s, "Squat", index: -1, kind: .warmup, at: 50)
        let bench0 = try log(s, "Bench Press", index: 0, at: 50)
        let before = [row0, curl0, row1, curl1, squat0, squatWarm, bench0].map(\.timestamp)

        try finish(s)

        let expected = [row0, curl0, row1, curl1, bench0, squatWarm, squat0].map(\.id)
        XCTAssertEqual(SetSequence.chronological(s.workout.items.flatMap(\.setLogs)).map(\.id), expected)
        let w = try stored(s)
        let all = w.items.flatMap(\.setLogs)
        XCTAssertEqual(all.compactMap(\.sequence).sorted(), Array(0..<7))
        XCTAssertEqual(SetSequence.chronological(all).map(\.id), expected)
        XCTAssertEqual([row0, curl0, row1, curl1, squat0, squatWarm, bench0].map(\.timestamp), before)
    }

    // MARK: - Finish paths

    func testRoutineEditorEndRecordsHistoryFromTheStoredSession() throws {
        let (r, _) = routine()
        var s = try start(r)
        let bench = try slotExercise(s, "Bench Press")
        s.sessions[bench.routineSlotID]?.sets = 7
        try SessionPrescription.persist(s.sessions, in: context)
        try log(s, "Row", index: 0, at: 1)

        // Cold path: no live plan, no unsaved plans.
        try WorkoutLifecycleService.endActiveSession(
            workoutID: s.workout.id, in: context, history: HistoryRevision())

        let w = try stored(s)
        XCTAssertNotNil(w.completedAt)
        XCTAssertEqual(w.items.count, 4)
        XCTAssertEqual(try item(w, "Bench Press").plannedPrescriptionSnapshot?.sets, 7)
        XCTAssertEqual(try item(w, "Bench Press").status, .skipped)
        XCTAssertEqual(try item(w, "Row").status, .partial)
        XCTAssertEqual(groupedNames(w), [["Bench Press"], ["Row", "Curl"], ["Squat"]])
        XCTAssertEqual(w.items.flatMap(\.setLogs).compactMap(\.sequence), [0])
        XCTAssertNil(try persisted(AppState.self).first?.sessionPlansJSON)
    }

    /// P2.1 safeguard on the Routine Editor path: plans the Active Workout
    /// screen couldn't store are what History records, never the older stored
    /// ones, and the live plan is used when there is one.
    func testRoutineEditorEndUsesUnsavedSessionPlansAndTheLivePlan() throws {
        let (r, _) = routine()
        var s = try start(r)
        let bench = try slotExercise(s, "Bench Press")
        var unsaved = s.sessions
        unsaved[bench.routineSlotID]?.sets = 8
        unsaved[bench.routineSlotID]?.slotNotes = "Unsaved note"
        s.sessions = unsaved

        try WorkoutLifecycleService.endActiveSession(
            workoutID: s.workout.id, in: context, history: HistoryRevision(),
            livePlan: s.plan, unsavedSessionPlans: unsaved)

        let rec = try item(try stored(s), "Bench Press")
        XCTAssertEqual(rec.plannedPrescriptionSnapshot?.sets, 8)
        XCTAssertEqual(rec.templateNotesSnapshot, "Unsaved note")
    }

    func testAFailedFinishWritesNothingAndARetrySucceeds() throws {
        let (r, _) = routine()
        var s = try start(r)
        let bench = try slotExercise(s, "Bench Press")
        try log(s, "Bench Press", index: 0, at: 1)
        s.sessions[bench.routineSlotID]?.sets = 6
        try SessionPrescription.persist(s.sessions, in: context)
        let storedPlans = try XCTUnwrap(s.appState.sessionPlansJSON)

        // The pending-changes save passes, Finish's own save fails.
        XCTAssertThrowsError(try finish(s, save: ScriptedSave(failOn: [1]).save))

        for w in [s.workout, try stored(s)] {
            XCTAssertNil(w.completedAt)
            XCTAssertEqual(w.items.count, 1, "no item created")
            let only = try XCTUnwrap(w.items.first)
            XCTAssertNil(only.sessionOrder)
            XCTAssertNil(only.statusRaw)
            XCTAssertEqual(only.plannedPrescriptionSnapshot?.sets, 4, "snapshot not replaced")
            XCTAssertNil(only.setLogs.first?.sequence)
        }
        XCTAssertEqual(try persisted(AppState.self).first?.sessionPlansJSON, storedPlans)
        XCTAssertEqual(try persisted(AppState.self).first?.workoutState, .active)
        XCTAssertEqual(try persisted(PlannedPrescriptionSnapshot.self).count, 1)

        try finish(s)

        let w = try stored(s)
        XCTAssertNotNil(w.completedAt)
        XCTAssertEqual(w.items.count, 4)
        XCTAssertEqual(try item(w, "Bench Press").plannedPrescriptionSnapshot?.sets, 6)
        XCTAssertEqual(try persisted(PlannedPrescriptionSnapshot.self).count, 4)
    }

    func testAFailedRoutineEditorEndLeavesTheSessionActiveAndUnchanged() throws {
        let (r, _) = routine()
        let s = try start(r)
        try log(s, "Row", index: 0, at: 1)

        XCTAssertThrowsError(try WorkoutLifecycleService.endActiveSession(
            workoutID: s.workout.id, in: context,
            save: ScriptedSave(failOn: [1]).save, history: HistoryRevision()))

        let w = try stored(s)
        XCTAssertNil(w.completedAt)
        XCTAssertEqual(w.items.count, 1)
        XCTAssertNil(w.items.first?.statusRaw)
        XCTAssertEqual(try persisted(AppState.self).first?.workoutState, .active)
        XCTAssertNotNil(try persisted(AppState.self).first?.sessionPlansJSON)

        try WorkoutLifecycleService.endActiveSession(
            workoutID: s.workout.id, in: context, history: HistoryRevision())
        XCTAssertEqual(try stored(s).items.count, 4)
    }

    // MARK: - Legacy and summaries

    func testLegacyWorkoutsKeepTheirPresentationAndAreNotTouched() throws {
        let legacyEx = exercise("Legacy Lift")
        let a = WorkoutItem(exercise: legacyEx, setLogs: [
            SetLog(indexInExercise: 0, reps: 5, weight: 50, timestamp: t0),
        ])
        a.sourceBlockOrder = 1
        let empty = WorkoutItem(exercise: exercise("Legacy Empty"), setLogs: [])
        empty.sourceBlockOrder = 0
        let legacy = Workout(date: t0, items: [a, empty])
        legacy.completedAt = t0
        context.insert(legacy)
        try context.save()
        let summaryBefore = WorkoutSummary(workout: legacy)
        let orderBefore = groupItemsBySourceBlock(legacy.items).map { $0.items.map(\.exerciseNameSnapshot) }

        let (r, _) = routine()
        let s = try start(r)
        try finish(s)

        let id = legacy.id
        let stored = try XCTUnwrap(try persisted(Workout.self).first { $0.id == id })
        XCTAssertTrue(stored.items.allSatisfy { $0.sessionOrder == nil && $0.statusRaw == nil })
        XCTAssertTrue(stored.items.flatMap(\.setLogs).allSatisfy { $0.sequence == nil })
        XCTAssertEqual(WorkoutSummary(workout: stored), summaryBefore)
        XCTAssertEqual(summaryBefore.exerciseCount, 2, "a legacy empty item still counts")
        XCTAssertEqual(
            groupItemsBySourceBlock(stored.items).map { $0.items.map(\.exerciseNameSnapshot) },
            orderBefore)
    }

    func testTheSummaryCountsPerformedExercisesNotSkippedOnes() throws {
        let (r, _) = routine()
        let s = try start(r)
        try log(s, "Squat", index: -1, kind: .warmup, at: 1)
        try log(s, "Squat", index: 0, at: 2)
        try log(s, "Row", index: 0, at: 3)
        try log(s, "Row", index: 0, kind: .dropset, sub: 0, at: 4)

        try finish(s)

        let summary = WorkoutSummary(workout: try stored(s))
        XCTAssertEqual(summary.exerciseCount, 2, "Bench and Curl were skipped")
        XCTAssertEqual(summary.setCount, 3, "working and drop sets, not warm-ups")
    }
}
