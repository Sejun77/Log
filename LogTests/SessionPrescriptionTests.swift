import Foundation
import SwiftData
import XCTest

@testable import Log

/// P2 — every active slot's complete prescription is frozen into
/// `SessionPlan.basePlan`, persisted in `AppState.sessionPlansJSON`, restored
/// on cold resume instead of re-reading the live routine, and overlaid by the
/// quick edits through `SlotPlanBundle.overlaying`.
@MainActor
final class SessionPrescriptionTests: SwiftDataTestHarness {

    // MARK: - Fixtures

    private func exercise(_ name: String, timeBased: Bool = false, cardio: Bool = false) -> Exercise {
        let e = Exercise(name: name)
        e.isTimeBased = timeBased
        e.isCardio = cardio
        e.equipmentType = cardio ? nil : "Barbell"
        context.insert(e)
        return e
    }

    private func segments() throws -> CardioSegmentPlan {
        try CardioSegmentPlan(groups: [
            CardioSegmentGroup(segments: [
                CardioSegment(kind: .warmUp, durationSeconds: 300),
                CardioSegment(kind: .work, durationSeconds: 1200),
            ])
        ])
    }

    /// A strength slot loaded with every kind of plan field: progression and
    /// custom per-set effort targets, a warm-up scheme, two techniques, tempo,
    /// a slot note and per-set overrides.
    private func richStrengthRoutine() -> (Routine, RoutineExercise) {
        let p = SlotPrescription(
            sets: 4, repMin: 5, repMax: 8,
            restSecondsBetweenSets: 180, restSecondsAfterExercise: 240,
            rir: 2, rpe: 8, tempo: "3-1-1-0",
            effortModeRaw: EffortMode.progression.rawValue,
            rirStart: 3, rirEnd: 1, rpeStart: 7, rpeEnd: 9)
        context.insert(p)
        p.setCustomEffortTargets([3, 2, 1.5, 0], metric: .rir)

        let scheme = WarmupScheme(name: "Heavy ramp")
        context.insert(scheme)
        let s0 = WarmupStep(
            order: 0, kind: .percentage, reps: 8, percentOfWorking: 40,
            restSecondsAfter: 60, note: "bar")
        let s1 = WarmupStep(
            order: 1, kind: .fixedReps, reps: 3, restSecondsAfter: 90, weight: 80)
        context.insert(s0)
        context.insert(s1)
        scheme.steps = [s0, s1]
        p.warmupScheme = scheme

        let drop = TechniquePlan(
            order: 0, type: .dropset, restSeconds: 10, dropPercent: 20,
            dropCount: 2, note: "last set",
            appliesToRaw: "lastWorkingSet", dropsetEffortRaw: "amrap")
        let pause = TechniquePlan(
            order: 1, type: .restPause, reps: 4, restSeconds: 15, rounds: 3,
            appliesToRaw: "allWorkingSets", appliesToSetIndicesRaw: "0,2")
        context.insert(drop)
        context.insert(pause)
        p.techniquePlans = [drop, pause]

        let re = RoutineExercise(exercise: exercise("Bench Press"), order: 0, setTemplates: [])
        re.prescription = p
        re.templateNotes = "Belt on top sets"
        let t0 = SetTemplate(kind: .working, targetReps: 5, targetWeight: 100, restSecondsAfter: 180)
        t0.order = 0
        let t1 = SetTemplate(kind: .working, targetReps: 5, targetWeight: 102.5, restSecondsAfter: 200)
        t1.order = 1
        context.insert(t0)
        context.insert(t1)
        re.setTemplates = [t0, t1]
        context.insert(re)

        let block = RoutineBlock(isSuperset: false, order: 0, exercises: [re])
        context.insert(block)
        let routine = Routine(name: "Push", blocks: [block])
        context.insert(routine)
        return (routine, re)
    }

    private func cardioRoutine() throws -> Routine {
        let p = SlotPrescription(sets: 1, restSecondsBetweenSets: 0)
        p.usesDuration = true
        p.durationMinSeconds = 1500
        p.durationMaxSeconds = 1800
        p.targetDistanceMeters = 5000
        p.targetDistanceUnitRaw = "km"
        context.insert(p)
        p.cardioSegmentsData = try JSONEncoder().encode(try segments())
        let re = RoutineExercise(
            exercise: exercise("Treadmill", timeBased: true, cardio: true),
            order: 0, setTemplates: [])
        re.prescription = p
        re.templateNotes = "Incline 2%"
        context.insert(re)
        let block = RoutineBlock(isSuperset: false, order: 0, exercises: [re])
        context.insert(block)
        let routine = Routine(name: "Cardio", blocks: [block])
        context.insert(routine)
        return routine
    }

    /// The view's `initializeSessionPlans`.
    private func initialSessionPlans(_ plan: WorkoutPlan) -> [UUID: SessionPlan] {
        var plans: [UUID: SessionPlan] = [:]
        for ex in plan.blocks.flatMap(\.exercises) {
            if let snap = ex.prescriptionSnapshot {
                plans[ex.routineSlotID] = SessionPlan(
                    from: snap, notes: ex.templateNotesSnapshot,
                    alternatives: ex.alternativesSnapshot)
            } else {
                var p = SessionPlan()
                p.slotNotes = ex.templateNotesSnapshot
                plans[ex.routineSlotID] = p
            }
        }
        return plans
    }

    private func slotIDs(_ plan: WorkoutPlan) -> Set<UUID> {
        Set(plan.blocks.flatMap { $0.exercises.map(\.routineSlotID) })
    }

    private func only(_ plan: WorkoutPlan) throws -> PlanExercise {
        try XCTUnwrap(plan.blocks.first?.exercises.first)
    }

    /// The view's start sequence: build, initialize, freeze.
    private func startedSession(_ routine: Routine) -> (WorkoutPlan, [UUID: SessionPlan]) {
        var plan = StartWorkoutFromRoutineView.makePlan(from: routine)
        var sessions = initialSessionPlans(plan)
        XCTAssertTrue(SessionPrescription.freezeOrRestore(plan: &plan, sessionPlans: &sessions))
        return (plan, sessions)
    }

    /// The fields a plan carries that `capture` does not (it reads only the
    /// plan's own snapshots): compared separately.
    private func assertSamePlan(
        _ a: PlanExercise, _ b: PlanExercise, file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertEqual(SessionPrescription.capture(a), SessionPrescription.capture(b), file: file, line: line)
        XCTAssertEqual(a.prescriptionSnapshot?.customRIRTargetsRaw,
                       b.prescriptionSnapshot?.customRIRTargetsRaw, file: file, line: line)
        XCTAssertEqual(a.prescriptionSnapshot?.structuredCardioPlan,
                       b.prescriptionSnapshot?.structuredCardioPlan, file: file, line: line)
        XCTAssertEqual(a.prescriptionSnapshot?.equipment, b.prescriptionSnapshot?.equipment,
                       file: file, line: line)
    }

    // MARK: - Encoding and preservation

    func testACompleteStrengthPrescriptionRoundTripsThroughSessionJSON() throws {
        let (routine, _) = richStrengthRoutine()
        let (plan, sessions) = startedSession(routine)
        let ex = try only(plan)

        let base = try XCTUnwrap(sessions[ex.routineSlotID]?.basePlan)
        let p = try XCTUnwrap(base.prescription)
        XCTAssertEqual(p.sets, 4)
        XCTAssertEqual(p.effortModeRaw, EffortMode.progression.rawValue)
        XCTAssertEqual([p.rirStart, p.rirEnd, p.rpeStart, p.rpeEnd], [3, 1, 7, 9])
        XCTAssertEqual(p.customRIRTargets, [3, 2, 1.5, 0])
        XCTAssertEqual(p.customRPETargets, [7, 8, 8.5, 10], "mirrored list kept")
        XCTAssertEqual(p.tempo, "3-1-1-0")
        XCTAssertEqual(p.slotNotes, "Belt on top sets")
        XCTAssertEqual(p.warmupSteps.map(\.reps), [8, 3])
        XCTAssertEqual(p.warmupSteps.last?.weight, 80)
        XCTAssertEqual(p.techniques.map(\.type), [.dropset, .restPause])
        XCTAssertEqual(p.techniques.last?.appliesToSetIndicesRaw, "0,2")
        XCTAssertEqual(base.templates?.map(\.targetWeight), [100, 103],
                       "per-set overrides, as the plan rounds them")

        let json = try SessionPrescription.encode(sessions)
        let decoded = SessionPrescription.decode(json, validSlotIDs: slotIDs(plan))
        XCTAssertEqual(decoded, sessions)
    }

    func testRestoringABaseReproducesWarmupsTechniquesEffortAndTemplates() throws {
        let (routine, _) = richStrengthRoutine()
        let (plan, sessions) = startedSession(routine)
        let original = try only(plan)
        let decoded = SessionPrescription.decode(
            try SessionPrescription.encode(sessions), validSlotIDs: slotIDs(plan))
        let base = try XCTUnwrap(decoded[original.routineSlotID]?.basePlan)

        var blank = original
        blank.prescriptionSnapshot = PrescriptionSnapshotPayload(
            sets: 1, usesDuration: false, equipment: "Barbell")
        blank.warmupStepsSnapshot = []
        blank.techniquePlansSnapshot = []
        blank.templates = []
        blank.templateNotesSnapshot = nil
        SessionPrescription.restore(base, into: &blank)

        assertSamePlan(blank, original)
        XCTAssertEqual(blank.templates.map(\.id), original.templates.map(\.id))
        XCTAssertEqual(blank.prescriptionSnapshot?.rirStart, 3)
        XCTAssertFalse(
            sessionPlanHasEdits(decoded[original.routineSlotID], for: blank),
            "no phantom edit after a restore")
    }

    func testACardioPrescriptionKeepsItsSegmentsDistanceAndDuration() throws {
        let routine = try cardioRoutine()
        let (plan, sessions) = startedSession(routine)
        let original = try only(plan)
        let decoded = SessionPrescription.decode(
            try SessionPrescription.encode(sessions), validSlotIDs: slotIDs(plan))
        let base = try XCTUnwrap(decoded[original.routineSlotID]?.basePlan)
        let routinePlan = try XCTUnwrap(original.prescriptionSnapshot?.structuredCardioPlan)
        XCTAssertEqual(routinePlan.groups.first?.segments.count, 2)
        XCTAssertEqual(base.prescription?.cardioSegments, routinePlan, "segment IDs included")
        XCTAssertEqual(base.prescription?.targetDistanceMeters, 5000)
        XCTAssertEqual(base.prescription?.durationMaxSeconds, 1800)

        var blank = original
        blank.prescriptionSnapshot = .empty
        blank.templateNotesSnapshot = nil
        SessionPrescription.restore(base, into: &blank)

        assertSamePlan(blank, original)
        XCTAssertEqual(blank.prescriptionSnapshot?.structuredCardioPlan, routinePlan)
        XCTAssertEqual(blank.prescriptionSnapshot?.targetDistanceUnitRaw, "km")
        XCTAssertTrue(blank.prescriptionSnapshot?.usesDuration ?? false)
    }

    func testASlotWithoutAPrescriptionIsNotGivenAnEmptyOne() throws {
        let re = RoutineExercise(exercise: exercise("Curl"), order: 0, setTemplates: [])
        re.templateNotes = "slow"
        context.insert(re)
        let block = RoutineBlock(isSuperset: false, order: 0, exercises: [re])
        context.insert(block)
        let routine = Routine(name: "Arms", blocks: [block])
        context.insert(routine)

        let (plan, sessions) = startedSession(routine)
        let ex = try only(plan)
        XCTAssertNil(ex.prescriptionSnapshot)
        let base = try XCTUnwrap(sessions[ex.routineSlotID]?.basePlan)
        XCTAssertFalse(base.hasPrescriptionSnapshot)

        var copy = ex
        SessionPrescription.restore(base, into: &copy)
        XCTAssertNil(copy.prescriptionSnapshot)
        XCTAssertEqual(copy.templateNotesSnapshot, "slow")
    }

    // MARK: - Legacy session JSON

    /// A session plan written by a pre-P2 build: no `basePlan` key.
    func testLegacySessionJSONDecodesAndIsFrozenFromTheResumedPlan() throws {
        let (routine, _) = richStrengthRoutine()
        var plan = StartWorkoutFromRoutineView.makePlan(from: routine)
        let slot = try only(plan).routineSlotID
        let legacy = """
            {"\(slot.uuidString)":{"sets":6,"repMin":5,"repMax":8,"rir":2,"rpe":8,\
            "tempo":"3-1-1-0","usesDuration":false,"restSecondsBetweenSets":150,\
            "slotNotes":"Belt on top sets"}}
            """

        var sessions = initialSessionPlans(plan)
        for (id, sp) in SessionPrescription.decode(legacy, validSlotIDs: slotIDs(plan)) {
            sessions[id] = sp
        }
        XCTAssertEqual(sessions[slot]?.sets, 6, "the legacy quick edit survives")
        XCTAssertNil(sessions[slot]?.basePlan)

        XCTAssertTrue(SessionPrescription.freezeOrRestore(plan: &plan, sessionPlans: &sessions))
        XCTAssertEqual(sessions[slot]?.sets, 6)
        XCTAssertEqual(sessions[slot]?.restSecondsBetweenSets, 150)
        XCTAssertEqual(sessions[slot]?.basePlan?.prescription?.warmupSteps.count, 2,
                       "frozen from the plan resume built, as before P2")
        let effective = SessionPrescription.effective(session: sessions[slot], exercise: try only(plan))
        XCTAssertEqual(effective.sets, 6)
        XCTAssertEqual(effective.restSecondsBetweenSets, 150)
    }

    func testOneUnreadableSlotOrBaseCostsOnlyThatSlot() throws {
        let a = UUID(), b = UUID(), c = UUID()
        let json = """
            {"\(a.uuidString)":{"sets":3,"usesDuration":false},\
            "\(b.uuidString)":{"sets":"three"},\
            "\(c.uuidString)":{"sets":4,"usesDuration":false,"basePlan":5},\
            "not-a-uuid":{"sets":1,"usesDuration":false}}
            """
        let decoded = SessionPrescription.decode(json, validSlotIDs: [a, b, c])
        XCTAssertEqual(decoded[a]?.sets, 3)
        XCTAssertNil(decoded[b], "the malformed slot falls back to the routine plan")
        XCTAssertEqual(decoded[c]?.sets, 4, "an unreadable base keeps the quick edits")
        XCTAssertNil(decoded[c]?.basePlan?.prescription, "and is frozen again on resume")
        XCTAssertEqual(SessionPrescription.decode("{", validSlotIDs: [a]), [:])
        XCTAssertEqual(SessionPrescription.decode(nil, validSlotIDs: [a]), [:])
    }

    // MARK: - Cold resume and routine independence

    func testColdResumeRestoresTheFrozenPlanAfterTheRoutineChanged() throws {
        let (routine, re) = richStrengthRoutine()
        let workout = Workout(routineName: routine.name, routineID: routine.id, items: [])
        context.insert(workout)
        try context.save()

        var plan = try XCTUnwrap(WorkoutResumeService.rebuildPlan(for: workout, in: context))
        var sessions = initialSessionPlans(plan)
        XCTAssertTrue(SessionPrescription.freezeOrRestore(plan: &plan, sessionPlans: &sessions))
        let slot = try only(plan).routineSlotID
        sessions[slot]?.sets = 5
        sessions[slot]?.rir = 1
        try SessionPrescription.persist(sessions, in: context)
        let started = try only(plan)

        // The routine is edited while the workout is in flight.
        let p = try XCTUnwrap(re.prescription)
        p.sets = 2
        p.effortModeRaw = EffortMode.single.rawValue
        p.setCustomEffortTargets([], metric: .rir)
        p.warmupScheme?.steps = []
        p.techniquePlans = []
        re.templateNotes = "changed"
        re.setTemplates.first { $0.order == 0 }?.targetWeight = 60
        try context.save()

        // Cold resume: a fresh context, the plan rebuilt from the routine.
        let fresh = ModelContext(container)
        let freshWorkout = try XCTUnwrap(
            fresh.fetch(FetchDescriptor<Workout>()).first { $0.id == workout.id })
        var resumed = try XCTUnwrap(WorkoutResumeService.rebuildPlan(for: freshWorkout, in: fresh))
        XCTAssertEqual(try only(resumed).warmupStepsSnapshot.count, 0, "routine-built plan sees the edit")
        let stored = try XCTUnwrap(fresh.fetch(FetchDescriptor<AppState>()).first?.sessionPlansJSON)
        var resumedSessions = initialSessionPlans(resumed)
        for (id, sp) in SessionPrescription.decode(stored, validSlotIDs: slotIDs(resumed)) {
            resumedSessions[id] = sp
        }

        XCTAssertFalse(
            SessionPrescription.freezeOrRestore(plan: &resumed, sessionPlans: &resumedSessions),
            "restoring writes nothing")
        let ex = try only(resumed)
        assertSamePlan(ex, started)
        XCTAssertEqual(ex.templates.first?.targetWeight, 100)
        XCTAssertEqual(resumedSessions[slot]?.sets, 5)
        let effective = SessionPrescription.effective(session: resumedSessions[slot], exercise: ex)
        XCTAssertEqual(effective.sets, 5)
        XCTAssertEqual(effective.rir, 1)
        XCTAssertEqual(effective.effortModeRaw, EffortMode.progression.rawValue)
        XCTAssertEqual(effective.warmupSteps.count, 2)
        XCTAssertEqual(effective.techniques.count, 2)
        XCTAssertEqual(effective.slotNotes, "Belt on top sets")
    }

    func testSessionChangesNeverWriteTheSavedRoutine() throws {
        let (routine, re) = richStrengthRoutine()
        try context.save()
        let before = SlotPlanBundle.capture(from: re)

        var (plan, sessions) = startedSession(routine)
        let slot = try only(plan).routineSlotID
        sessions[slot]?.sets = 7
        sessions[slot]?.tempo = "2-0-2-0"
        sessions[slot]?.slotNotes = "session only"
        plan.blocks[0].exercises[0].warmupStepsSnapshot = []
        sessions[slot]?.basePlan = SessionPrescription.capture(try only(plan))
        try SessionPrescription.persist(sessions, in: context)

        let routineSlot = try XCTUnwrap(
            persisted(RoutineExercise.self).first { $0.slotID == re.slotID })
        XCTAssertEqual(SlotPlanBundle.capture(from: routineSlot), before)
        XCTAssertEqual(routineSlot.prescription?.sets, 4)
        XCTAssertEqual(routineSlot.templateNotes, "Belt on top sets")
    }

    // MARK: - Keep Current Plan / Reset Plan

    /// The view's switch sequence: adapter, snapshots, templates, session
    /// plan, then the P2 base refresh.
    private func switched(
        _ choice: ExerciseSwitchPlanAdapter.Choice, to newEx: Exercise,
        plan: inout WorkoutPlan, sessions: inout [UUID: SessionPlan]
    ) throws -> ExerciseSwitchPlanAdapter.Outcome {
        let old = try only(plan)
        let slot = old.routineSlotID
        let oldMode: TrackingMode = old.isTimeBased ? .timedHold : .strength
        let outcome = ExerciseSwitchPlanAdapter.outcome(
            choice: choice, current: sessions[slot], oldMode: oldMode,
            newMode: newEx.trackingMode, resetSource: .appDefaults(for: newEx.trackingMode))
        applySwitchSnapshots(
            to: &plan.blocks[0].exercises[0], outcome: outcome,
            equipment: newEx.equipmentType, setupNotes: newEx.setupDefaults,
            usesDuration: newEx.isTimeBased)
        sessions[slot] = sessionPlanAfterSwitch(
            adapted: outcome.sessionPlan, previous: sessions[slot], appliedAlternativeID: nil)
        let sp = sessions[slot]
        let snap = plan.blocks[0].exercises[0].prescriptionSnapshot
        plan.blocks[0].exercises[0].templates = makeSwapDefaultTemplates(
            forExerciseID: newEx.id, isTimeBased: newEx.isTimeBased,
            setsHint: sp?.sets ?? snap?.sets,
            restBetweenSetsHint: sp?.restSecondsBetweenSets ?? snap?.restSecondsBetweenSets,
            durationMinHint: sp?.durationMinSeconds ?? snap?.durationMinSeconds,
            durationMaxHint: sp?.durationMaxSeconds ?? snap?.durationMaxSeconds)
        plan.blocks[0].exercises[0].currentExerciseID = newEx.id
        plan.blocks[0].exercises[0].isTimeBased = newEx.isTimeBased
        sessions[slot]?.basePlan = SessionPrescription.capture(try only(plan))
        return outcome
    }

    private func assertSurvivesResume(
        _ plan: WorkoutPlan, _ sessions: [UUID: SessionPlan],
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let decoded = SessionPrescription.decode(
            try SessionPrescription.encode(sessions), validSlotIDs: slotIDs(plan))
        XCTAssertEqual(decoded, sessions, file: file, line: line)
        var stale = try only(plan)
        stale.warmupStepsSnapshot = [WarmupStepSnapshot(order: 0, kind: .fixedReps, reps: 99)]
        stale.techniquePlansSnapshot = []
        stale.templates = []
        let base = try XCTUnwrap(decoded[stale.routineSlotID]?.basePlan, file: file, line: line)
        SessionPrescription.restore(base, into: &stale)
        assertSamePlan(stale, try only(plan), file: file, line: line)
        XCTAssertEqual(stale.templates.count, try only(plan).templates.count, file: file, line: line)
    }

    func testKeepCurrentPlanProducesACompletePersistableBase() throws {
        let (routine, _) = richStrengthRoutine()
        var (plan, sessions) = startedSession(routine)
        let slot = try only(plan).routineSlotID
        sessions[slot]?.sets = 5

        _ = try switched(.keepCurrentPlan, to: exercise("Incline Press"), plan: &plan, sessions: &sessions)

        let base = try XCTUnwrap(sessions[slot]?.basePlan?.prescription)
        XCTAssertEqual(base.sets, 5, "Keep carries the session's set count")
        XCTAssertEqual(base.warmupSteps.count, 2, "same tracking type keeps warm-ups")
        XCTAssertEqual(try only(plan).templates.count, 5)
        XCTAssertFalse(sessionPlanHasEdits(sessions[slot], for: try only(plan)))
        XCTAssertEqual(
            SessionPrescription.effective(session: sessions[slot], exercise: try only(plan)).sets, 5)
        try assertSurvivesResume(plan, sessions)
    }

    func testResetPlanProducesACompletePersistableBase() throws {
        let (routine, _) = richStrengthRoutine()
        var (plan, sessions) = startedSession(routine)
        let slot = try only(plan).routineSlotID

        let plank = exercise("Plank", timeBased: true)
        let outcome = try switched(.resetPlan, to: plank, plan: &plan, sessions: &sessions)

        let base = try XCTUnwrap(sessions[slot]?.basePlan?.prescription)
        XCTAssertTrue(base.usesDuration)
        XCTAssertEqual(base.sets, outcome.sessionPlan.sets)
        XCTAssertTrue(base.warmupSteps.isEmpty, "reset supplies no warm-ups")
        XCTAssertNil(base.tempo, "no tempo on a duration exercise")
        XCTAssertNil(base.customRIRTargets, "the replaced exercise's custom targets are gone")
        XCTAssertFalse(sessionPlanHasEdits(sessions[slot], for: try only(plan)))
        try assertSurvivesResume(plan, sessions)
    }

    // MARK: - Quick edits and the complete prescription

    func testQuickEditsOverrideTheirFieldsAndEverythingElseComesFromTheBase() throws {
        let (routine, _) = richStrengthRoutine()
        let (plan, sessions) = startedSession(routine)
        let ex = try only(plan)
        let slot = ex.routineSlotID

        let untouched = SessionPrescription.effective(session: sessions[slot], exercise: ex)
        XCTAssertEqual(untouched, SlotPlanBundle.switchTimePlan(of: ex))

        var edited = try XCTUnwrap(sessions[slot])
        edited.sets = 6
        edited.restSecondsBetweenSets = 120
        edited.tempo = "2-0-2-0"
        edited.rir = 0
        edited.slotNotes = "light day"
        let effective = SessionPrescription.effective(session: edited, exercise: ex)
        XCTAssertEqual(effective.sets, 6)
        XCTAssertEqual(effective.restSecondsBetweenSets, 120)
        XCTAssertEqual(effective.tempo, "2-0-2-0")
        XCTAssertEqual(effective.rir, 0)
        XCTAssertEqual(effective.slotNotes, "light day")
        XCTAssertEqual(effective.repMin, 5)
        XCTAssertEqual(effective.effortModeRaw, EffortMode.progression.rawValue)
        XCTAssertEqual(effective.customRIRTargets, [3, 2, 1.5, 0])
        XCTAssertEqual(effective.warmupSteps, ex.warmupStepsSnapshot)
        XCTAssertEqual(effective.techniques, ex.techniquePlansSnapshot)
        XCTAssertEqual(edited.basePlan, sessions[slot]?.basePlan, "quick edits never touch the base")
        XCTAssertTrue(sessionPlanHasEdits(edited, for: ex))
    }

    func testUntrimmedTempoAndBlankNotesRestoreWithoutAPhantomEdit() throws {
        let (routine, re) = richStrengthRoutine()
        re.prescription?.tempo = " 3-1-1-0 "
        re.templateNotes = "   "
        let (plan, sessions) = startedSession(routine)
        let original = try only(plan)
        let slot = original.routineSlotID
        var copy = original
        copy.prescriptionSnapshot?.tempo = nil
        copy.templateNotesSnapshot = nil

        SessionPrescription.restore(try XCTUnwrap(sessions[slot]?.basePlan), into: &copy)

        XCTAssertEqual(copy.prescriptionSnapshot?.tempo, original.prescriptionSnapshot?.tempo)
        XCTAssertEqual(copy.templateNotesSnapshot, original.templateNotesSnapshot)
        XCTAssertFalse(sessionPlanHasEdits(sessions[slot], for: copy))
    }

    // MARK: - Persistence failures

    func testAFailedSaveKeepsThePlansPendingAndARetryStoresThem() throws {
        let (routine, _) = richStrengthRoutine()
        let (plan, sessions) = startedSession(routine)
        _ = BootstrapRoot.fetchOrCreateAppState(in: context)
        try context.save()
        let script = ScriptedSave(failOn: [1])

        XCTAssertThrowsError(try SessionPrescription.persist(sessions, in: context, save: script.save))
        XCTAssertTrue(context.hasChanges, "nothing rolled back: the write stays pending")
        XCTAssertNil(try persisted(AppState.self).first?.sessionPlansJSON)

        try SessionPrescription.persist(sessions, in: context, save: script.save)
        let stored = try persisted(AppState.self).first?.sessionPlansJSON
        XCTAssertEqual(SessionPrescription.decode(stored, validSlotIDs: slotIDs(plan)), sessions)
    }

    func testAnEncodingFailureLeavesThePreviouslyStoredPlansInPlace() throws {
        let (routine, _) = richStrengthRoutine()
        let (plan, sessions) = startedSession(routine)
        try SessionPrescription.persist(sessions, in: context)
        let stored = try XCTUnwrap(try persisted(AppState.self).first?.sessionPlansJSON)

        var broken = sessions
        broken[try only(plan).routineSlotID]?.rir = .nan
        XCTAssertThrowsError(try SessionPrescription.persist(broken, in: context))

        XCTAssertEqual(BootstrapRoot.fetchOrCreateAppState(in: context).sessionPlansJSON, stored)
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try persisted(AppState.self).first?.sessionPlansJSON, stored)
    }

    /// The session plans, base included, live in AppState: a failed Finish
    /// keeps them for the retry, Save & Exit keeps them for resume, a
    /// successful Finish clears them.
    func testFinishSaveAndExitAndFailureKeepOrClearTheSessionPlansConsistently() throws {
        let (routine, _) = richStrengthRoutine()
        let (_, sessions) = startedSession(routine)
        let workout = Workout(routineName: routine.name, routineID: routine.id, items: [])
        context.insert(workout)
        let state = BootstrapRoot.fetchOrCreateAppState(in: context)
        state.workoutState = .active
        state.activeWorkoutID = workout.id
        try SessionPrescription.persist(sessions, in: context)
        let stored = try XCTUnwrap(state.sessionPlansJSON)

        try WorkoutLifecycleService.saveAndExit(in: context)
        XCTAssertEqual(try persisted(AppState.self).first?.sessionPlansJSON, stored)

        XCTAssertThrowsError(try WorkoutLifecycleService.finish(
            workout: workout, appState: state, in: context,
            save: ScriptedSave(failOn: [1]).save, history: HistoryRevision()))
        XCTAssertEqual(state.sessionPlansJSON, stored)
        XCTAssertEqual(try persisted(AppState.self).first?.sessionPlansJSON, stored)

        try WorkoutLifecycleService.finish(
            workout: workout, appState: state, in: context, history: HistoryRevision())
        XCTAssertNil(try persisted(AppState.self).first?.sessionPlansJSON)
    }

    // MARK: - P2.1 save state and recovery

    /// The last successfully stored plans, as a cold resume would read them.
    private func storedPlans(_ plan: WorkoutPlan) throws -> [UUID: SessionPlan] {
        SessionPrescription.decode(
            try persisted(AppState.self).first?.sessionPlansJSON, validSlotIDs: slotIDs(plan))
    }

    /// The saved plans, and an edited copy (a quick edit to the set count).
    private func savedAndEdited() throws
        -> (WorkoutPlan, saved: [UUID: SessionPlan], edited: [UUID: SessionPlan])
    {
        let (routine, _) = richStrengthRoutine()
        let (plan, saved) = startedSession(routine)
        var state = SessionPlanSaveState()
        XCTAssertTrue(SessionPrescription.persist(saved, in: context, state: &state))
        XCTAssertFalse(state.isUnsaved)
        var edited = saved
        edited[try only(plan).routineSlotID]?.sets = 7
        XCTAssertNotEqual(edited, saved)
        return (plan, saved, edited)
    }

    func testAnEncodingFailureIsReportedAsEncodingAndTheLastSavedPlansStayRecoverable() throws {
        let (plan, saved, edited) = try savedAndEdited()
        var broken = edited
        broken[try only(plan).routineSlotID]?.rpe = .infinity
        var state = SessionPlanSaveState()

        XCTAssertFalse(SessionPrescription.persist(broken, in: context, state: &state))

        XCTAssertEqual(state.failure, .encoding)
        XCTAssertFalse(context.hasChanges, "an encoding failure writes nothing")
        XCTAssertEqual(try storedPlans(plan), saved)
        XCTAssertThrowsError(try SessionPrescription.persist(broken, in: context)) { error in
            guard case SessionPrescription.PersistError.encoding = error else {
                return XCTFail("expected .encoding, got \(error)")
            }
        }
        // Once the plans are encodable again, the next persist stores them.
        XCTAssertTrue(SessionPrescription.persist(edited, in: context, state: &state))
        XCTAssertNil(state.failure)
        XCTAssertEqual(try storedPlans(plan), edited)
    }

    func testASaveFailureIsReportedAsSaveAndTheLastSavedPlansStayRecoverable() throws {
        let (plan, saved, edited) = try savedAndEdited()
        var state = SessionPlanSaveState()
        let script = ScriptedSave(failOn: [1])

        XCTAssertFalse(SessionPrescription.persist(edited, in: context, state: &state, save: script.save))

        XCTAssertEqual(state.failure, .save)
        XCTAssertTrue(state.isUnsaved)
        XCTAssertEqual(try storedPlans(plan), saved, "the store keeps the last saved plans")
        XCTAssertThrowsError(try SessionPrescription.persist(
            edited, in: context, save: ScriptedSave(failOn: [1]).save)) { error in
            guard case SessionPrescription.PersistError.save = error else {
                return XCTFail("expected .save, got \(error)")
            }
        }
    }

    func testARetryStoresTheUnsavedPlansAndClearsTheState() throws {
        let (plan, _, edited) = try savedAndEdited()
        var state = SessionPlanSaveState()
        let script = ScriptedSave(failOn: [1])
        XCTAssertFalse(SessionPrescription.persist(edited, in: context, state: &state, save: script.save))

        XCTAssertTrue(SessionPrescription.persist(edited, in: context, state: &state, save: script.save))

        XCTAssertNil(state.failure)
        XCTAssertEqual(try storedPlans(plan), edited)
    }

    /// A failed lifecycle operation rolls back the whole context, the pending
    /// session JSON included. The in-memory plans are what a retry encodes, so
    /// nothing is lost, and until then the store keeps the last saved plans.
    func testARetryAfterAnotherOperationsRollbackRewritesThePlansFromMemory() throws {
        let (plan, saved, edited) = try savedAndEdited()
        var state = SessionPlanSaveState()
        XCTAssertFalse(SessionPrescription.persist(
            edited, in: context, state: &state, save: ScriptedSave(failOn: [1]).save))

        context.rollback()
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try storedPlans(plan), saved)
        XCTAssertTrue(state.isUnsaved, "still unsaved: the banner stays")

        XCTAssertTrue(SessionPrescription.persist(edited, in: context, state: &state))
        XCTAssertEqual(try storedPlans(plan), edited)
    }

    func testSaveAndExitStopsWhileThePlansCannotBeStored() {
        var state = SessionPlanSaveState()
        XCTAssertNil(state.saveAndExitBlocker)
        state.failure = .save
        XCTAssertEqual(state.saveAndExitBlocker, .saveAndExit)
        state.failure = .encoding
        XCTAssertEqual(state.saveAndExitBlocker, .sessionPlansNotSaved)
        // The encoding case asks; it never completes a finish on its own.
        XCTAssertNil(WorkoutExitFailure.sessionPlansNotSaved.finishOnAcknowledge)
    }

    /// The view's Save & Exit: retry unsaved plans, then save. A save failure
    /// that has cleared by then stores the edits for resume; one that hasn't
    /// stops Save & Exit with the last saved plans still stored.
    func testSaveAndExitRetriesUnsavedPlansBeforeLeaving() throws {
        let (plan, saved, edited) = try savedAndEdited()
        var state = SessionPlanSaveState()
        XCTAssertFalse(SessionPrescription.persist(
            edited, in: context, state: &state, save: ScriptedSave(failOn: [1]).save))
        context.rollback()

        // Still failing: blocked, nothing changes on disk.
        SessionPrescription.persist(
            edited, in: context, state: &state, save: ScriptedSave(failOn: [1]).save)
        XCTAssertEqual(state.saveAndExitBlocker, .saveAndExit)
        XCTAssertEqual(try storedPlans(plan), saved)

        // Recovered: the retry stores the edits, then Save & Exit proceeds.
        SessionPrescription.persist(edited, in: context, state: &state)
        XCTAssertNil(state.saveAndExitBlocker)
        try WorkoutLifecycleService.saveAndExit(in: context)
        XCTAssertEqual(try storedPlans(plan), edited)
    }

    /// "Exit Anyway" after an encoding failure leaves with the last saved
    /// plans, which a resume then reads, and the workout stays resumable.
    func testExitAnywayAfterAnEncodingFailureResumesWithTheLastSavedPlans() throws {
        let (plan, saved, edited) = try savedAndEdited()
        let state0 = BootstrapRoot.fetchOrCreateAppState(in: context)
        state0.workoutState = .active
        try context.save()
        var broken = edited
        broken[try only(plan).routineSlotID]?.rir = .nan
        var state = SessionPlanSaveState()
        SessionPrescription.persist(broken, in: context, state: &state)
        XCTAssertEqual(state.saveAndExitBlocker, .sessionPlansNotSaved)

        try WorkoutLifecycleService.saveAndExit(in: context)

        XCTAssertEqual(try storedPlans(plan), saved)
        XCTAssertEqual(try persisted(AppState.self).first?.workoutState, .active)
    }

    /// Finish with unsaved plans. A Finish that fails keeps the workout and
    /// its stored plans for resume; the view retries the plans first. A save
    /// that commits a still-pending JSON makes the store newer than the state
    /// knows: the state errs toward "unsaved", never toward "saved".
    func testFinishWithUnsavedPlansNeverLosesThemSilently() throws {
        let (plan, saved, edited) = try savedAndEdited()
        let workout = Workout(routineName: "R", items: [])
        context.insert(workout)
        let appState = BootstrapRoot.fetchOrCreateAppState(in: context)
        appState.workoutState = .active
        appState.activeWorkoutID = workout.id
        try context.save()
        var state = SessionPlanSaveState()
        XCTAssertFalse(SessionPrescription.persist(
            edited, in: context, state: &state, save: ScriptedSave(failOn: [1]).save))

        // Finish fails at its first save: nothing is rolled back, the pending
        // plans and the stored ones are both intact.
        XCTAssertThrowsError(try WorkoutLifecycleService.finish(
            workout: workout, appState: appState, in: context,
            save: ScriptedSave(failOn: [1]).save, history: HistoryRevision()))
        XCTAssertEqual(try storedPlans(plan), saved)
        XCTAssertNil(workout.completedAt)

        // Finish fails at its own save: its first save commits the pending
        // plans before the rollback, so the store holds the edits.
        XCTAssertThrowsError(try WorkoutLifecycleService.finish(
            workout: workout, appState: appState, in: context,
            save: ScriptedSave(failOn: [2]).save, history: HistoryRevision()))
        XCTAssertEqual(try storedPlans(plan), edited)
        XCTAssertEqual(try persisted(AppState.self).first?.workoutState, .active)
        XCTAssertTrue(state.isUnsaved, "conservative until a persist reports success")

        // The retry the view makes confirms it, and Finish then clears them.
        XCTAssertTrue(SessionPrescription.persist(edited, in: context, state: &state))
        try WorkoutLifecycleService.finish(
            workout: workout, appState: appState, in: context, history: HistoryRevision())
        XCTAssertNil(try persisted(AppState.self).first?.sessionPlansJSON)
    }
}
