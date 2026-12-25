import Foundation
import SwiftData
import XCTest

@testable import Log

/// P4 slice 1 — full plan edits are stored in `SessionPlan.editedPlan` apart
/// from the frozen base, resolve through the single `effective` rule, survive a
/// cold resume, can't detach logged sets, and follow Keep / Reset.
@MainActor
final class SessionPlanEditingTests: SwiftDataTestHarness {

    // MARK: - Fixtures

    private func exercise(
        _ name: String, equipment: String? = "Barbell", timeBased: Bool = false, cardio: Bool = false
    ) -> Exercise {
        let e = Exercise(name: name)
        e.isTimeBased = timeBased
        e.isCardio = cardio
        e.equipmentType = equipment
        context.insert(e)
        return e
    }

    private func routine(_ ex: Exercise, _ payload: AlternativePrescriptionPayload) -> Routine {
        let re = RoutineExercise(exercise: ex, order: 0, setTemplates: [])
        context.insert(re)
        SlotPlanBundle.apply(payload, to: re, in: context)
        let block = RoutineBlock(isSuperset: false, order: 0, exercises: [re])
        context.insert(block)
        let routine = Routine(name: "R", blocks: [block])
        context.insert(routine)
        return routine
    }

    private func warmup(_ order: Int, reps: Int, weight: Double? = nil) -> WarmupStepSnapshot {
        WarmupStepSnapshot(order: order, kind: .fixedReps, reps: reps, weight: weight)
    }

    private func technique(
        _ order: Int, _ type: TechniqueType, drops: Int? = nil,
        appliesTo: String = "lastWorkingSet", indices: String? = nil
    ) -> TechniquePlanSnapshot {
        TechniquePlanSnapshot(
            order: order, type: type, dropPercent: type == .dropset ? 20 : nil, dropCount: drops,
            appliesToRaw: appliesTo, appliesToSetIndicesRaw: indices, dropsetEffortRaw: "amrap")
    }

    private var strength: AlternativePrescriptionPayload {
        var p = AlternativePrescriptionPayload()
        p.sets = 3
        p.repMin = 5
        p.repMax = 8
        p.restSecondsBetweenSets = 120
        p.restSecondsAfterExercise = 180
        p.effortModeRaw = EffortMode.single.rawValue
        p.rir = 2
        p.rpe = 8
        p.tempo = "3-1-1-0"
        p.slotNotes = "Belt"
        p.warmupSteps = [warmup(0, reps: 8, weight: 40), warmup(1, reps: 3, weight: 80)]
        p.techniques = [technique(0, .dropset, drops: 2)]
        return p
    }

    private func segments(_ seconds: Int) throws -> CardioSegmentPlan {
        try CardioSegmentPlan(groups: [
            CardioSegmentGroup(segments: [CardioSegment(kind: .work, durationSeconds: seconds)])
        ])
    }

    private struct Session {
        var plan: WorkoutPlan
        var sessions: [UUID: SessionPlan]
        var slot: UUID
        var exercise: PlanExercise {
            get { plan.blocks[0].exercises[0] }
            set { plan.blocks[0].exercises[0] = newValue }
        }
        var session: SessionPlan {
            get { sessions[slot] ?? SessionPlan() }
            set { sessions[slot] = newValue }
        }
        var effective: AlternativePrescriptionPayload {
            SessionPrescription.effective(session: session, exercise: exercise)
        }
        mutating func edit(
            logged: LoggedSlotSets = .init(), _ change: (inout AlternativePrescriptionPayload) -> Void
        ) throws {
            var p = effective
            change(&p)
            try SessionPrescription.commitEdit(p, to: &session, exercise: exercise, logged: logged)
        }
    }

    /// The view's start (or, over stored plans, resume) sequence.
    private func open(_ routine: Routine, stored: String? = nil) throws -> Session {
        var plan = StartWorkoutFromRoutineView.makePlan(from: routine)
        let ex = try XCTUnwrap(plan.blocks.first?.exercises.first)
        var sessions = [
            ex.routineSlotID: SessionPlan(
                from: try XCTUnwrap(ex.prescriptionSnapshot), notes: ex.templateNotesSnapshot)
        ]
        for (id, sp) in SessionPrescription.decode(stored, validSlotIDs: [ex.routineSlotID]) {
            sessions[id] = sp
        }
        _ = SessionPrescription.freezeOrRestore(plan: &plan, sessionPlans: &sessions)
        return Session(plan: plan, sessions: sessions, slot: ex.routineSlotID)
    }

    private func start(_ payload: AlternativePrescriptionPayload) throws -> Session {
        try open(routine(exercise("Bench"), payload))
    }

    /// The view's `performPendingSwap`, plan half.
    private func switchTo(
        _ new: Exercise, _ choice: ExerciseSwitchPlanAdapter.Choice, _ s: inout Session,
        from oldMode: TrackingMode = .strength
    ) {
        let previous = s.session
        let outcome = ExerciseSwitchPlanAdapter.outcome(
            choice: choice, current: previous, oldMode: oldMode, newMode: new.trackingMode,
            resetSource: .appDefaults(for: new.trackingMode))
        s.session = sessionPlanAfterSwitch(
            adapted: outcome.sessionPlan, previous: previous, appliedAlternativeID: nil)
        applySwitchSnapshots(
            to: &s.exercise, outcome: outcome, previousSession: previous,
            equipment: new.equipmentType, setupNotes: nil, usesDuration: new.isTimeBased)
        s.session.basePlan = SessionPrescription.capture(s.exercise)
    }

    /// Every live accessor must say what `effective` says.
    private func assertLiveMatchesEffective(_ s: Session, line: UInt = #line) {
        let e = s.effective
        let live = s.session
        let ex = s.exercise
        XCTAssertEqual(SessionPrescription.warmupSteps(session: live, exercise: ex), e.warmupSteps, line: line)
        XCTAssertEqual(SessionPrescription.techniques(session: live, exercise: ex), e.techniques, line: line)
        XCTAssertEqual(SessionPrescription.cardioSegments(session: live, exercise: ex), e.cardioSegments, line: line)
        XCTAssertEqual(SessionPrescription.restBetweenSets(session: live, exercise: ex) ?? 0,
                       e.restSecondsBetweenSets ?? 0, line: line)
        if let sets = e.sets {
            XCTAssertEqual(SessionPrescription.workingSetCount(session: live, exercise: ex), sets, line: line)
        }
        let rows = WorkoutEffortTargetResolver.effectiveFields(
            snapshot: SessionPrescription.effortBase(session: live, exercise: ex),
            sessionRIR: live.rir, sessionRPE: live.rpe)
        let recorded = SessionPrescription.effortFields(of: e)
        for mode in [AutoregMode.rir, .rpe] {
            XCTAssertEqual(
                WorkoutEffortTargetResolver.perSetLabels(fields: rows, autoregMode: mode, workingSetCount: 3),
                WorkoutEffortTargetResolver.perSetLabels(fields: recorded, autoregMode: mode, workingSetCount: 3),
                line: line)
        }
    }

    private func assertRejected(
        _ s: Session, logged: LoggedSlotSets, _ expected: PlanEditViolation, line: UInt = #line,
        _ change: (inout AlternativePrescriptionPayload) -> Void
    ) {
        var copy = s
        XCTAssertThrowsError(try copy.edit(logged: logged, change), line: line) {
            XCTAssertEqual($0 as? PlanEditRejection, PlanEditRejection(violations: [expected]), line: line)
        }
        XCTAssertEqual(copy.sessions, s.sessions, "a refused edit changes nothing", line: line)
    }

    // MARK: - Precedence

    func testAFullEditIsEffectiveEverywhereAndLeavesTheBaseAlone() throws {
        var s = try start(strength)
        let base = s.session.basePlan
        let start = s.effective
        try s.edit {
            $0.sets = 5
            $0.warmupSteps = [self.warmup(0, reps: 10)]
            $0.techniques = [self.technique(0, .restPause, appliesTo: "allWorkingSets")]
            $0.effortModeRaw = EffortMode.progression.rawValue
            $0.rirStart = 3
            $0.rirEnd = 0
            $0.rpeStart = 7
            $0.rpeEnd = 10
        }
        XCTAssertEqual(s.effective.sets, 5)
        XCTAssertEqual(s.effective.warmupSteps.map(\.reps), [10])
        XCTAssertEqual(s.effective.techniques.map(\.type), [.restPause])
        XCTAssertEqual(s.effective.rirEnd, 0)
        XCTAssertEqual(s.effective.tempo, "3-1-1-0", "untouched")
        assertLiveMatchesEffective(s)

        XCTAssertEqual(s.session.basePlan, base)
        XCTAssertEqual(SlotPlanBundle.switchTimePlan(of: s.exercise), start,
                       "the starting plan stays available to compare against")
    }

    func testFullAndQuickEditsNeverOverwriteEachOthersFields() throws {
        var s = try start(strength)
        s.session.repMax = 12                                   // quick
        try s.edit { $0.warmupSteps.removeLast() }              // full
        XCTAssertEqual(s.effective.repMax, 12, "the earlier quick edit survives")

        s.session.sets = 6                                      // quick, after
        s.session.rir = 1
        s.session.rpe = 9
        XCTAssertEqual(s.effective.sets, 6)
        XCTAssertEqual(s.effective.rir, 1)
        XCTAssertEqual(s.effective.warmupSteps.count, 1, "the full edit survives")
        XCTAssertEqual(s.effective.techniques.count, 1)
        assertLiveMatchesEffective(s)

        try s.edit { $0.techniques = [] }                       // full again
        XCTAssertEqual(s.effective.sets, 6)
        XCTAssertEqual(s.effective.repMax, 12)
        XCTAssertEqual(s.effective.rir, 1)
        XCTAssertEqual(s.effective.warmupSteps.count, 1)
        XCTAssertTrue(s.effective.techniques.isEmpty)

        s.session.sets = 3                                      // back to the start
        XCTAssertEqual(s.effective.sets, 3, "a quick edit wins even when it equals the base")
        assertLiveMatchesEffective(s)
    }

    func testCustomTargetsAndClearedValuesReachTheLiveRows() throws {
        var s = try start(strength)
        try s.edit {
            $0.effortModeRaw = EffortMode.custom.rawValue
            $0.customRIRTargets = [3, 2, 0]
            $0.customRPETargets = [7, 8, 10]
            $0.restSecondsBetweenSets = nil
        }
        assertLiveMatchesEffective(s)
        XCTAssertEqual(SessionPrescription.restBetweenSets(session: s.session, exercise: s.exercise), 0,
                       "a cleared rest isn't brought back from the base or its templates")
    }

    func testAQuickTargetOverAStoredNoneModeIsRecordedAsSingle() throws {
        var p = strength
        p.effortModeRaw = EffortMode.none.rawValue
        p.rir = nil
        p.rpe = nil
        var s = try start(p)
        s.session.rir = 1
        s.session.rpe = 9
        XCTAssertEqual(s.effective.effortModeRaw, EffortMode.single.rawValue)
        assertLiveMatchesEffective(s)
    }

    func testCardioSegmentsCanBeReplacedAndRemoved() throws {
        var p = AlternativePrescriptionPayload()
        p.sets = 1
        p.usesDuration = true
        p.durationMaxSeconds = 1800
        p.targetDistanceMeters = 5000
        p.targetDistanceUnitRaw = "km"
        p.cardioSegments = try segments(600)
        var s = try open(routine(exercise("Run", equipment: nil, timeBased: true, cardio: true), p))
        assertLiveMatchesEffective(s)

        let replacement = try segments(900)
        try s.edit { $0.cardioSegments = replacement }
        XCTAssertEqual(s.effective.cardioSegments, replacement)
        assertLiveMatchesEffective(s)

        try s.edit { $0.cardioSegments = nil }
        XCTAssertNil(SessionPrescription.cardioSegments(session: s.session, exercise: s.exercise))
        XCTAssertEqual(s.effective.targetDistanceMeters, 5000)
        assertLiveMatchesEffective(s)
    }

    func testUndoingEveryChangeOrChangingNothingLeavesNoEdit() throws {
        var p = strength
        p.tempo = " 3-1-1-0 "
        let r = routine(exercise("Bench"), p)
        r.blocks[0].exercises[0].prescription?.tempo = " 3-1-1-0 "
        var s = try open(r)
        let before = s.session

        try s.edit { _ in }
        XCTAssertEqual(s.session, before)
        try s.edit { $0.sets = 5; $0.warmupSteps = [] }
        XCTAssertNotNil(s.session.editedPlan)
        XCTAssertTrue(sessionPlanHasEdits(s.session, for: s.exercise))
        try s.edit { $0.sets = 3; $0.warmupSteps = self.strength.warmupSteps }
        XCTAssertEqual(s.session, before)
        XCTAssertFalse(sessionPlanHasEdits(s.session, for: s.exercise))
    }

    /// The editor slice 2 will use is lossless over an effective plan.
    func testTheScratchEditorReturnsTheEffectivePlanUnchanged() throws {
        var s = try start(strength)
        try s.edit {
            $0.warmupSteps.append(self.warmup(2, reps: 1, weight: 92.5))
            $0.techniques.append(self.technique(1, .restPause, indices: "0,2"))
        }
        let store = try AlternativeDraftStore(
            exerciseName: "Bench", trackingMode: .strength, equipmentType: "Barbell",
            includesBodyweightInLoad: false, payload: s.effective)
        XCTAssertEqual(store.payload(), s.effective)
    }

    // MARK: - Persistence and cold resume

    func testAnEditSurvivesAColdResumeAndNeverTouchesTheRoutine() throws {
        let r = routine(exercise("Bench"), strength)
        let slot = r.blocks[0].exercises[0]
        var s = try open(r)
        try s.edit {
            $0.warmupSteps = [self.warmup(0, reps: 12)]
            $0.techniques = []
            $0.sets = 4
        }
        s.session.repMax = 10
        XCTAssertEqual(SlotPlanBundle.capture(from: slot), strength, "the routine is untouched")

        try SessionPrescription.persist(s.sessions, in: context)
        let stored = try XCTUnwrap(
            ModelContext(container).fetch(FetchDescriptor<AppState>()).first?.sessionPlansJSON)

        slot.prescription?.sets = 9
        slot.prescription?.warmupScheme = nil
        let resumed = try open(r, stored: stored)
        XCTAssertEqual(resumed.sessions, s.sessions)
        XCTAssertEqual(resumed.effective, s.effective)
        XCTAssertEqual(SlotPlanBundle.switchTimePlan(of: resumed.exercise),
                       SlotPlanBundle.switchTimePlan(of: s.exercise), "and so is the base")
        assertLiveMatchesEffective(resumed)
    }

    func testOlderAndDamagedSessionDataCostOnlyTheEdit() throws {
        var s = try start(strength)
        s.session.sets = 5
        let older = try SessionPrescription.encode(s.sessions)
        XCTAssertFalse(older.contains("editedPlan"), "absent unless used")
        XCTAssertNil(SessionPrescription.decode(older, validSlotIDs: [s.slot])[s.slot]?.editedPlan)

        try s.edit { $0.warmupSteps = [] }
        let json = try SessionPrescription.encode(s.sessions)
        var root = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: [String: Any]])
        root[s.slot.uuidString]?["editedPlan"] = "garbage"
        let damaged = String(
            decoding: try JSONSerialization.data(withJSONObject: root), as: UTF8.self)
        var read = s
        read.sessions = SessionPrescription.decode(damaged, validSlotIDs: [s.slot])
        XCTAssertEqual(read.effective.sets, 5, "quick edits kept")
        XCTAssertEqual(read.effective.warmupSteps.count, 2, "the rest falls back to the base")
        assertLiveMatchesEffective(read)
    }

    // MARK: - Validation

    func testSetsCannotDropBelowTheHighestLoggedSet() throws {
        var p = strength
        p.sets = 5
        p.techniques = []
        var s = try start(p)
        let logged = LoggedSlotSets(rows: [3])
        XCTAssertEqual(logged.minimumWorkingSets, 4, "set 4 logged alone")
        assertRejected(s, logged: logged, .belowLoggedSets(minimum: 4)) { $0.sets = 3 }
        try s.edit(logged: logged) { $0.sets = 4 }
        XCTAssertEqual(s.effective.sets, 4)

        XCTAssertEqual(allowed(s, logged), 4...20)
        XCTAssertEqual(allowed(s, .init()), 0...20)
        XCTAssertEqual(allowed(s, .init(rows: [-1])), 0...20, "a warm-up isn't a working set")
        XCTAssertEqual(allowed(s, .init(rows: [24])), 25...25)
    }

    private func allowed(_ s: Session, _ logged: LoggedSlotSets) -> ClosedRange<Int> {
        SessionPrescription.allowedSetCounts(session: s.session, exercise: s.exercise, logged: logged)
    }

    func testLoggedWarmupsCannotBeRemovedMovedOrChanged() throws {
        var s = try start(strength)
        let second = LoggedSlotSets(rows: [-2])
        let rejected = PlanEditViolation.loggedWarmupsChanged(orders: [1])
        assertRejected(s, logged: second, rejected) { $0.warmupSteps.removeLast() }
        assertRejected(s, logged: second, rejected) {
            $0.warmupSteps.removeFirst()
            $0.warmupSteps[0].order = 0
        }
        assertRejected(s, logged: second, rejected) {
            $0.warmupSteps[0].order = 1
            $0.warmupSteps[1].order = 0
        }
        assertRejected(s, logged: second, rejected) { $0.warmupSteps[1].weight = 85 }

        try s.edit(logged: second) {
            $0.warmupSteps[0].reps = 6
            $0.warmupSteps.append(self.warmup(2, reps: 1))
        }
        XCTAssertEqual(s.effective.warmupSteps.map(\.reps), [6, 3, 1], "unlogged steps are free")
    }

    func testLoggedDropsKeepTheirDropSet() throws {
        var s = try start(strength)
        let logged = LoggedSlotSets(rows: [2], drops: [2: [1, 2]])
        let lost = PlanEditViolation.loggedDropsLost(sets: [2])
        assertRejected(s, logged: logged, lost) { $0.techniques = [] }
        assertRejected(s, logged: logged, lost) { $0.techniques[0].dropCount = 1 }
        assertRejected(s, logged: logged, lost) { $0.techniques[0].appliesToSetIndicesRaw = "0" }
        assertRejected(s, logged: logged, lost) { $0.sets = 4 }
        XCTAssertEqual(allowed(s, logged), 3...3, "a last-set drop set would move away from its drops")

        try s.edit(logged: logged) {
            $0.techniques[0].appliesToSetIndicesRaw = "2"
            $0.techniques[0].dropCount = 3
            $0.sets = 4
        }
        XCTAssertEqual(s.effective.sets, 4)
        XCTAssertEqual(allowed(s, logged), 3...20, "pinned to set 3, so sets can be added")
        XCTAssertEqual(LoggedSlotSets(rows: [], drops: [3: [1]]).minimumWorkingSets, 4)
    }

    func testRecordedSetsKeepTheirValuesAndHistoryGetsTheEditedPlan() throws {
        let bench = exercise("Bench")
        var s = try open(routine(bench, strength))
        let workout = Workout(date: Date(), items: [], notes: "")
        context.insert(workout)
        let item = WorkoutItem(exercise: bench, setLogs: [])
        workout.items.append(item)
        WorkoutItemSnapshotWriter.populate(item, from: s.exercise, liveSwappedExercise: nil, in: context)
        let warm = SetLog(indexInExercise: -1, kind: .warmup, reps: 8, weight: 40)
        let work = SetLog(indexInExercise: 0, kind: .working, reps: 7, weight: 102.5)
        item.setLogs = [warm, work]

        try s.edit(logged: LoggedSlotSets(rows: [-1, 0])) {
            $0.sets = 1
            $0.repMax = 20
            $0.warmupSteps.removeLast()
            $0.techniques = []
        }
        WorkoutFinalizer.finalize(workout, plan: s.plan, sessionPlans: s.sessions, in: context)

        XCTAssertEqual([warm.reps, work.reps], [8, 7])
        XCTAssertEqual([warm.weight, work.weight], [40, 102.5])
        XCTAssertEqual([warm.indexInExercise, work.indexInExercise], [-1, 0])
        XCTAssertEqual(item.plannedPrescriptionSnapshot?.repMax, 20)
        XCTAssertEqual(item.plannedPrescriptionSnapshot?.sets, 1)
        XCTAssertNil(item.techniquePlansSnapshotData)
        let steps = try JSONDecoder().decode(
            [WarmupStepSnapshot].self, from: XCTUnwrap(item.warmupStepsSnapshotData))
        XCTAssertEqual(steps, [warmup(0, reps: 8, weight: 40)])
        XCTAssertEqual(item.status, .completed, "judged against the edited set count")
    }

    // MARK: - The full editor's draft (slice 2)

    private func draft(_ s: Session, logged: LoggedSlotSets = .init()) throws -> SessionPlanDraft {
        try SessionPlanDraft(
            exercise: s.exercise, session: s.session, mode: .strength,
            equipment: "Barbell", logged: logged)
    }

    func testSavingADraftCommitsEveryKindOfEditMadeWithTheRealEditors() throws {
        let r = routine(exercise("Bench"), strength)
        var s = try open(r)
        s.session.repMax = 12
        let draft = try draft(s)
        let p = draft.store.prescription
        XCTAssertEqual(p.repMax, 12, "opens on the effective plan, quick edits included")

        p.sets = 5
        p.restSecondsBetweenSets = 45
        p.tempo = "2-0-1-0"
        p.setCustomEffortTargets([4, 3, 2, 1, 0], metric: .rir)
        p.effortModeRaw = EffortMode.custom.rawValue
        WarmupSchemeAuthoring.addStep(
            to: p, kind: .fixedReps, reps: 1, percentOfWorking: nil, restSecondsAfter: 30,
            note: "single", weight: 95, fallbackContext: context)
        TechniquePlanAuthoring.addPlan(type: .restPause, to: p, fallbackContext: context)
        draft.notes.stage("Pause on chest")                     // still being typed
        XCTAssertEqual(s.effective.sets, 3, "nothing leaves the draft before Save")

        try draft.commit(to: &s.session)
        let e = s.effective
        XCTAssertEqual([e.sets, e.repMax, e.restSecondsBetweenSets], [5, 12, 45])
        XCTAssertEqual(e.tempo, "2-0-1-0")
        XCTAssertEqual(e.customRIRTargets, [4, 3, 2, 1, 0])
        XCTAssertEqual(e.warmupSteps.map(\.reps), [8, 3, 1])
        XCTAssertEqual(e.techniques.map(\.type), [.dropset, .restPause])
        XCTAssertEqual(e.slotNotes, "Pause on chest")
        assertLiveMatchesEffective(s)
        XCTAssertEqual(try self.draft(s).payload(), e, "reopening shows the latest plan")

        XCTAssertEqual(SlotPlanBundle.capture(from: r.blocks[0].exercises[0]), strength)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<TechniquePlan>()), 1,
                       "nothing was written into the user's store")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<WarmupStep>()), 2)
    }

    func testCardioSegmentsEditedInADraftReachTheSession() throws {
        var p = AlternativePrescriptionPayload()
        p.sets = 1
        p.usesDuration = true
        p.durationMaxSeconds = 1800
        p.cardioSegments = try segments(600)
        var s = try open(routine(exercise("Run", equipment: nil, timeBased: true, cardio: true), p))
        let draft = try SessionPlanDraft(
            exercise: s.exercise, session: s.session, mode: .cardio, equipment: nil, logged: .init())
        let replacement = try segments(900)
        draft.store.prescription.setStructuredCardioPlan(replacement)
        try draft.commit(to: &s.session)
        XCTAssertEqual(s.effective.cardioSegments, replacement)
        assertLiveMatchesEffective(s)
    }

    func testAnAbandonedOrUnchangedDraftLeavesTheSessionAsItWas() throws {
        var s = try start(strength)
        s.session.sets = 4
        let before = s.sessions

        let abandoned = try draft(s)
        abandoned.store.prescription.sets = 9
        abandoned.notes.stage("dropped")
        XCTAssertEqual(s.sessions, before)
        XCTAssertEqual(try draft(s).payload().sets, 4, "a new draft starts over")

        try draft(s).commit(to: &s.session)
        XCTAssertEqual(s.sessions, before, "Save without a change writes nothing")
    }

    func testARefusedDraftLeavesTheSessionAndCanBeCorrected() throws {
        var s = try start(strength)
        let before = s.sessions
        let draft = try draft(s, logged: LoggedSlotSets(rows: [-1, 0, 1]))
        draft.store.prescription.sets = 1
        XCTAssertThrowsError(try draft.commit(to: &s.session)) {
            XCTAssertEqual(($0 as? PlanEditRejection)?.violations, [.belowLoggedSets(minimum: 2)])
            XCTAssertEqual(($0 as? PlanEditRejection)?.message.isEmpty, false)
        }
        XCTAssertEqual(s.sessions, before)
        draft.store.prescription.sets = 2
        try draft.commit(to: &s.session)
        XCTAssertEqual(s.effective.sets, 2)
    }

    func testEditorLimitsMatchWhatTheCommitRefuses() throws {
        var s = try start(strength)
        let logged = LoggedSlotSets(rows: [-1, 2], drops: [2: [1, 2]])
        let draft = try draft(s, logged: logged)
        let limits = draft.limits
        let techniques = draft.payload().techniques

        XCTAssertTrue(limits.isWarmupPositionLocked(0))
        XCTAssertFalse(limits.isWarmupPositionLocked(1))
        XCTAssertEqual(limits.firstFreeWarmupPosition, 1)
        XCTAssertEqual(limits.setsDepending(on: techniques[0], in: techniques, sets: 3), [2])
        XCTAssertEqual(limits.minimumDrops(for: [2]), 2)
        XCTAssertEqual(techniques[0].appliesToSetIndices, [2], "pinned where it was performed")
        XCTAssertEqual(limits.allowedSetCounts(techniques: techniques, sets: 3), 3...20)

        try draft.commit(to: &s.session)
        XCTAssertNil(s.session.editedPlan, "pinning alone isn't an edit")
        draft.store.prescription.sets = 5
        try draft.commit(to: &s.session)
        XCTAssertEqual(s.effective.sets, 5)

        let free = PlanEditLimits(logged: .init(), templates: [])
        XCTAssertFalse(free.isWarmupPositionLocked(0))
        XCTAssertEqual(free.allowedSetCounts(techniques: techniques, sets: 3), 0...20)
    }

    // MARK: - Keep and Reset

    private func lost(_ s: Session, to new: Exercise, from old: TrackingMode = .strength) -> [PlanPart] {
        SessionPrescription.partsLostByKeeping(
            exercise: s.exercise, session: s.session, oldMode: old,
            newMode: new.trackingMode, newEquipment: new.equipmentType)
    }

    func testKeepCarriesTheEditedPlanIntoTheNewBase() throws {
        var s = try start(strength)
        try s.edit {
            $0.warmupSteps = [self.warmup(0, reps: 12, weight: 30)]
            $0.techniques.append(self.technique(1, .restPause, indices: "0"))
            $0.effortModeRaw = EffortMode.progression.rawValue
            $0.rirStart = 4
            $0.rirEnd = 1
            $0.rpeStart = 6
            $0.rpeEnd = 9
        }
        s.session.sets = 5
        let before = s.effective
        let incline = exercise("Incline")
        XCTAssertEqual(lost(s, to: incline), [.notes])

        switchTo(incline, .keepCurrentPlan, &s)
        var expected = before
        expected.slotNotes = nil
        XCTAssertEqual(s.effective, expected)
        XCTAssertEqual(s.session.basePlan?.prescription?.warmupSteps.map(\.reps), [12])
        XCTAssertNil(s.session.editedPlan, "the edits are part of the new base")
        XCTAssertFalse(sessionPlanHasEdits(s.session, for: s.exercise))
        assertLiveMatchesEffective(s)
    }

    func testKeepNamesWhatItCannotCarryAndThatIsExactlyWhatGoes() throws {
        var s = try start(strength)
        try s.edit { $0.warmupSteps.append(self.warmup(2, reps: 1)) }

        XCTAssertEqual(lost(s, to: exercise("Dip", equipment: "Bodyweight")), [.techniques, .notes],
                       "drop sets need load")
        XCTAssertEqual(lost(s, to: exercise("Plank", timeBased: true)),
                       [.reps, .tempo, .warmups, .techniques, .notes])
        let run = exercise("Run", equipment: nil, timeBased: true, cardio: true)
        XCTAssertEqual(lost(s, to: run), [.reps, .effort, .tempo, .warmups, .techniques, .notes])

        switchTo(run, .keepCurrentPlan, &s)
        XCTAssertTrue(s.effective.warmupSteps.isEmpty)
        XCTAssertTrue(s.effective.techniques.isEmpty)
        XCTAssertNil(s.effective.rir)
        XCTAssertEqual(s.effective.sets, 3, "sets and rest are kept")
        XCTAssertEqual(s.effective.restSecondsBetweenSets, 120)

        var plain = strength
        plain.slotNotes = nil
        let nothing = lost(try start(plain), to: exercise("Row"))
        XCTAssertEqual(nothing, [])
        XCTAssertNil(SessionPrescription.keepMessage(for: nothing))
        XCTAssertNotNil(SessionPrescription.keepMessage(for: [.warmups, .tempo]))
        XCTAssertNotNil(SessionPrescription.keepMessage(for: [], keepsWarmupWeights: true))
    }

    func testResetDropsEveryEditForTheNewExercisesDefaults() throws {
        var s = try start(strength)
        try s.edit {
            $0.sets = 9
            $0.warmupSteps.append(self.warmup(2, reps: 1))
        }
        switchTo(exercise("Plank", timeBased: true), .resetPlan, &s)
        XCTAssertNil(s.session.editedPlan)
        let defaults = ExerciseSwitchPlanAdapter.ResetSource.appDefaults(for: .timedHold)
        XCTAssertEqual(s.effective.sets, defaults.sets)
        XCTAssertEqual(s.effective.durationMaxSeconds, defaults.durationMaxSeconds)
        XCTAssertTrue(s.effective.usesDuration)
        XCTAssertTrue(s.effective.warmupSteps.isEmpty)
        XCTAssertTrue(s.effective.techniques.isEmpty)
        XCTAssertNil(s.effective.tempo)
        XCTAssertNil(s.effective.slotNotes)
        assertLiveMatchesEffective(s)
    }

    // MARK: - Save Routine Changes (unchanged until P8)

    func testSaveRoutineChangesStillOffersOnlyTheQuickFields() throws {
        var s = try start(strength)
        try s.edit { $0.warmupSteps = [] }
        func request() throws -> RoutineTemplateUpdate.SlotRequest {
            try XCTUnwrap(routineTemplateRequests(
                exercises: [s.exercise], sessionPlans: s.sessions).first)
        }
        XCTAssertFalse(try request().hasPlanEdits, "a warm-up edit is session-only for now")

        try s.edit {
            $0.effortModeRaw = EffortMode.progression.rawValue
            $0.rir = nil
            $0.rpe = nil
            $0.rirStart = 3
            $0.rirEnd = 1
        }
        XCTAssertFalse(try request().hasPlanEdits, "half an effort change is never offered")

        s.session.sets = 4
        let offered = try request()
        XCTAssertTrue(offered.hasPlanEdits)
        let written = SlotPlanBundle.overlaying(
            try XCTUnwrap(offered.sessionPlan), over: offered.sessionBaseline, onto: strength)
        var expected = strength
        expected.sets = 4
        XCTAssertEqual(written, expected)
    }

    // MARK: - Copy

    func testNewCopyIsTranslated() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "ko", ofType: "lproj"))
        let ko = try XCTUnwrap(Bundle(path: path))
        for key in [
            "Keeping the current plan won’t carry over: %@.",
            "Sets you’ve logged stay in the plan. Undo a logged set to remove it.",
            "Edit Full Plan", "Can’t Save This Plan", "Logged",
            "Warm-ups, techniques, effort targets and more, for this workout only.",
            "Cardio segments and every other target, for this workout only.",
            "To add sets after a logged drop set, use Edit Full Plan.",
            "Set %lld is logged, so it has to stay in the plan.",
            "Logged warm-up steps can’t be changed, moved or deleted. Undo them first.",
            "Logged drops use this drop set. Undo them to remove it or its sets.",
            "Check the warm-up weights after switching.",
            "Reps", "Duration", "Target distance", "Cardio Plan", "Effort", "Tempo", "Warmup",
            "Techniques", "Plan notes",
        ] {
            XCTAssertNotEqual(ko.localizedString(forKey: key, value: key, table: nil), key, key)
        }
    }
}
