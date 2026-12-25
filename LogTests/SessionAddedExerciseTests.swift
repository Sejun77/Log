import SwiftData
import XCTest

@testable import Log

/// P6 — exercises added to an active session without a routine slot: identity,
/// position, plan, logging, resume, Finish and Discard.
@MainActor
final class SessionAddedExerciseTests: ActiveSessionTestCase {

    // MARK: - Fixtures

    private func library(
        _ name: String, timed: Bool = false, cardio: Bool = false
    ) throws -> Exercise {
        let e = Exercise(name: name)
        e.isTimeBased = timed
        e.isCardio = cardio
        e.equipmentType = timed ? nil : "Dumbbell"
        e.setupDefaults = "Seat 4"
        context.insert(e)
        try context.save()
        return e
    }

    /// The view's `addExercise`, without its entry fields.
    @discardableResult
    private func add(
        _ exercise: Exercise, to s: inout Session,
        prescription: AlternativePrescriptionPayload? = nil, at destination: Int? = nil,
        save: ModelContextSave.Save = ModelContextSave.live,
        state: inout SessionPlanSaveState
    ) -> UUID {
        let added = SessionAddedExercise.make(exercise, prescription: prescription)
        s.plan.insert(added.exercise, at: destination, after: s.current)
        s.sessions[added.exercise.routineSlotID] = added.session
        s.layout.persist(in: context, state: &state, save: save)
        SessionPrescription.persist(s.sessions, in: context, state: &state, save: save)
        return added.exercise.routineSlotID
    }

    @discardableResult
    private func add(
        _ exercise: Exercise, to s: inout Session,
        prescription: AlternativePrescriptionPayload? = nil, at destination: Int? = nil
    ) -> UUID {
        var state = SessionPlanSaveState()
        let id = add(exercise, to: &s, prescription: prescription, at: destination, state: &state)
        XCTAssertFalse(state.isUnsaved)
        return id
    }

    private func slot(_ plan: WorkoutPlan, _ id: UUID) throws -> PlanExercise {
        try XCTUnwrap(plan.blocks.flatMap(\.exercises).first { $0.routineSlotID == id })
    }

    /// Everything the routine and the library hold, for "nothing changed".
    private func routineState() throws -> [String] {
        try persisted(RoutineExercise.self).map {
            "\($0.slotID) \($0.exercise?.name ?? "") \($0.order) \($0.prescription?.sets ?? -1)"
        }.sorted()
            + (try persisted(RoutineBlock.self)).map { "\($0.slotID) \($0.order) \($0.exercises.count)" }.sorted()
            + (try persisted(SlotPrescription.self)).map { "\($0.sets ?? -1)" }.sorted()
    }

    /// Every kind of plan field.
    private var richPlan: AlternativePrescriptionPayload {
        var p = AlternativePrescriptionPayload()
        p.sets = 4
        p.repMin = 5
        p.repMax = 8
        p.restSecondsBetweenSets = 180
        p.restSecondsAfterExercise = 240
        p.rir = 2
        p.rpe = 8
        p.tempo = "3-1-1-0"
        p.effortModeRaw = EffortMode.progression.rawValue
        p.rirStart = 3
        p.rirEnd = 1
        p.rpeStart = 7
        p.rpeEnd = 9
        p.customRIRTargets = [3, 2, 1.5, 0]
        p.customRPETargets = [7, 8, 8.5, 10]
        p.warmupSteps = [
            WarmupStepSnapshot(order: 0, kind: .fixedReps, reps: 8, restSecondsAfter: 60, weight: 40)
        ]
        p.techniques = [
            TechniquePlanSnapshot(
                order: 0, type: .dropset, dropPercent: 20, dropCount: 2,
                appliesToRaw: "lastWorkingSet", dropsetEffortRaw: "amrap")
        ]
        p.slotNotes = "Slow"
        return p
    }

    // MARK: - Identity and position

    func testAnAddedExerciseHasItsOwnSlotAndNoRoutineLink() throws {
        var s = try start()
        let before = try routineState()
        let fly = try library("Fly")
        let first = add(fly, to: &s)
        let second = add(fly, to: &s)

        XCTAssertNotEqual(first, second, "the same exercise twice is two slots")
        XCTAssertEqual(Set(s.plan.slotIDs).count, 7)
        for id in [first, second] {
            let ex = try slot(s.plan, id)
            XCTAssertNil(ex.routineExerciseID)
            XCTAssertTrue(ex.isAdded)
            XCTAssertEqual(ex.currentExerciseID, fly.id)
        }
        XCTAssertFalse(s.plan.blocks.flatMap(\.exercises).contains { $0.isAdded && $0.routineExerciseID != nil })
        XCTAssertEqual(try routineState(), before)
        // Save Routine Changes offers the routine's own slots only.
        s.sessions[first]?.sets = 9
        let requests = routineTemplateRequests(
            exercises: s.plan.blocks.flatMap(\.exercises), sessionPlans: s.sessions)
        XCTAssertEqual(requests.count, 5)
        XCTAssertTrue(RoutineTemplateUpdate.pendingChanges(for: requests).isEmpty)
    }

    func testTheDefaultPositionIsAfterTheCurrentExerciseOrItsSuperset() throws {
        var s = try start()
        s.current = s.id("Row")  // first member: must not split it from Curl
        add(try library("Fly"), to: &s)
        XCTAssertEqual(s.names, ["Bench", "Row", "Curl", "Fly", "Squat", "Plank"])
        XCTAssertEqual(s.plan.blocks.map(\.isSuperset), [false, true, false, false, false])
        XCTAssertEqual(s.current, s.id("Row"), "the current exercise stays")
        s.current = s.id("Plank")
        add(try library("Dip"), to: &s)
        XCTAssertEqual(s.names.last, "Dip")
    }

    func testEveryPositionIsValidAndNoneSplitsASuperset() throws {
        let s = try start()
        let fly = try library("Fly")
        for (destination, index) in [(-3, 0), (0, 0), (1, 1), (2, 3), (3, 4), (4, 5), (99, 5)] {
            var plan = s.plan
            plan.insert(SessionAddedExercise.make(fly).exercise, at: destination)
            XCTAssertEqual(names(plan).firstIndex(of: "Fly"), index, "at \(destination)")
            XCTAssertEqual(names(plan).filter { $0 != "Fly" }, s.names)
            XCTAssertTrue(plan.blocks.contains { $0.exercises.map(\.name) == ["Row", "Curl"] })
        }
    }

    func testAddedExercisesNavigateMoveAndSkipLikeAnyOther() throws {
        var s = try start()
        let fly = add(try library("Fly"), to: &s)
        XCTAssertEqual(s.plan.slotID(from: s.id("Bench"), offset: 1), fly)
        XCTAssertEqual(s.plan.slotID(from: fly, offset: 1), s.id("Row"))
        s.plan.moveUnit(containing: fly, to: 3)
        s.current = fly
        s.skipped = [fly]
        try s.layout.persist(in: context)

        let (plan, _) = try resumed(s)
        XCTAssertEqual(names(plan), ["Bench", "Row", "Curl", "Squat", "Fly", "Plank"])
        XCTAssertEqual(try storedLayout(s)?.currentSlotID, fly)
        XCTAssertEqual(try storedLayout(s)?.skippedSlotIDs, [fly])
        s.skipped = []
        try s.layout.persist(in: context)
        XCTAssertEqual(try storedLayout(s)?.skippedSlotIDs, [])
    }

    // MARK: - Prescriptions

    /// The defaults are what the same exercise gets when added to a routine.
    func testDefaultsMatchANewRoutineSlot() throws {
        for e in [
            try library("Fly"), try library("Hold", timed: true),
            try library("Bike", timed: true, cardio: true),
        ] {
            let r = Routine(name: "R", blocks: [])
            context.insert(r)
            RoutineBlockBuilder.addSingleExerciseBlocks([e], to: r, in: context)
            let routineSlot = try XCTUnwrap(
                StartWorkoutFromRoutineView.makePlan(from: r).blocks.first?.exercises.first)
            let routineSession = SessionPlan(
                from: try XCTUnwrap(routineSlot.prescriptionSnapshot), notes: nil, alternatives: [])
            let (added, session) = SessionAddedExercise.make(e)

            let a = SessionPrescription.effective(session: session, exercise: added)
            let b = SessionPrescription.effective(session: routineSession, exercise: routineSlot)
            XCTAssertEqual(a.sets, b.sets, e.name)
            XCTAssertEqual(a.repMin, b.repMin, e.name)
            XCTAssertEqual(a.repMax, b.repMax, e.name)
            XCTAssertEqual(a.restSecondsBetweenSets, b.restSecondsBetweenSets, e.name)
            XCTAssertEqual(a.restSecondsAfterExercise, b.restSecondsAfterExercise, e.name)
            XCTAssertEqual(a.rir, b.rir, e.name)
            XCTAssertEqual(a.rpe, b.rpe, e.name)
            XCTAssertEqual(a.usesDuration, b.usesDuration, e.name)
            XCTAssertEqual(added.templates.count, max(1, a.sets ?? 1), e.name)
            XCTAssertEqual(added.prescriptionSnapshot?.equipment, e.equipmentType)
            XCTAssertEqual(added.prescriptionSnapshot?.setupNotes, "Seat 4")
            XCTAssertFalse(sessionPlanHasEdits(session, for: added), "\(e.name): no phantom edit")
        }
    }

    /// A complete plan, given when adding and edited in the full editor later,
    /// survives a relaunch and is what History records.
    func testTheCompletePlanSurvivesEditingResumeAndFinish() throws {
        var s = try start()
        let fly = add(try library("Fly"), to: &s, prescription: richPlan)
        let ex = try slot(s.plan, fly)
        XCTAssertEqual(
            SessionPrescription.effective(session: s.sessions[fly], exercise: ex).warmupSteps,
            richPlan.warmupSteps)

        // Full editor: more sets and a second warm-up. Then a quick edit.
        let draft = try SessionPlanDraft(
            exercise: ex, session: s.sessions[fly], mode: .strength, equipment: "Dumbbell", logged: LoggedSlotSets())
        var edited = try draft.payload()
        edited.sets = 5
        edited.warmupSteps.append(WarmupStepSnapshot(order: 1, kind: .fixedReps, reps: 3, weight: 60))
        var session = try XCTUnwrap(s.sessions[fly])
        try SessionPrescription.commitEdit(edited, to: &session, exercise: ex, logged: LoggedSlotSets())
        session.repMax = 9
        s.sessions[fly] = session
        try SessionPrescription.persist(s.sessions, in: context)

        let cold = try resumed(s)
        let effective = SessionPrescription.effective(
            session: cold.sessions[fly], exercise: try slot(cold.plan, fly))
        XCTAssertEqual(
            effective, SessionPrescription.effective(session: s.sessions[fly], exercise: ex))
        XCTAssertEqual(effective.sets, 5)
        XCTAssertEqual(effective.repMax, 9)
        XCTAssertEqual(effective.warmupSteps.count, 2)
        XCTAssertEqual(effective.techniques, richPlan.techniques)
        XCTAssertEqual(effective.effortModeRaw, EffortMode.progression.rawValue)
        XCTAssertEqual(effective.customRIRTargets, [3, 2, 1.5, 0])
        XCTAssertEqual(effective.slotNotes, "Slow")
        XCTAssertTrue(try slot(cold.plan, fly).isAdded)
        XCTAssertNil(try slot(cold.plan, fly).routineExerciseID)

        try finish(s)
        let item = try XCTUnwrap(try recorded(s).flatMap(\.items).first { $0.routineSlotID == fly })
        XCTAssertEqual(item.plannedPrescriptionSnapshot?.sets, 5)
        XCTAssertEqual(item.plannedPrescriptionSnapshot?.repMax, 9)
        XCTAssertEqual(item.plannedPrescriptionSnapshot?.tempo, "3-1-1-0")
        XCTAssertEqual(item.plannedPrescriptionSnapshot?.rirEnd, 1)
        XCTAssertEqual(item.templateNotesSnapshot, "Slow")
        XCTAssertEqual(
            try JSONDecoder().decode(
                [WarmupStepSnapshot].self, from: try XCTUnwrap(item.warmupStepsSnapshotData)).count, 2)
        XCTAssertNotNil(item.techniquePlansSnapshotData)
    }

    func testCardioSegmentsAndDistanceSurviveResumeAndFinish() throws {
        var s = try start()
        var plan = AlternativePrescriptionPayload()
        plan.sets = 1
        plan.usesDuration = true
        plan.durationMaxSeconds = 1200
        plan.targetDistanceMeters = 5000
        plan.targetDistanceUnitRaw = "km"
        plan.cardioSegments = try CardioSegmentPlan(groups: [
            CardioSegmentGroup(segments: [
                CardioSegment(kind: .warmUp, durationSeconds: 300),
                CardioSegment(kind: .work, durationSeconds: 900),
            ])
        ])
        let bike = add(try library("Bike", timed: true, cardio: true), to: &s, prescription: plan)

        let cold = try resumed(s)
        let effective = SessionPrescription.effective(
            session: cold.sessions[bike], exercise: try slot(cold.plan, bike))
        XCTAssertEqual(effective.cardioSegments, plan.cardioSegments)
        XCTAssertEqual(effective.targetDistanceMeters, 5000)
        XCTAssertTrue(try slot(cold.plan, bike).isTimeBased)

        try finish(s)
        let item = try XCTUnwrap(try recorded(s).flatMap(\.items).first { $0.routineSlotID == bike })
        XCTAssertEqual(item.plannedPrescriptionSnapshot?.structuredCardioPlan, plan.cardioSegments)
        XCTAssertEqual(item.plannedPrescriptionSnapshot?.durationMaxSeconds, 1200)
        XCTAssertEqual(item.status, .skipped)
    }

    // MARK: - Logging and rest

    func testRestFollowsTheAddedExercisesOwnPlan() throws {
        var s = try start()
        s.current = s.id("Plank")
        let fly = add(try library("Fly"), to: &s, prescription: richPlan)
        let ex = try slot(s.plan, fly)
        let session = try XCTUnwrap(s.sessions[fly])
        func rest(after set: Int, last: Bool) -> Int? {
            RestPlanner.restSecondsAfterLog(RestContext(
                setIndex: set, nextTemplateKind: set < 3 ? .working : nil, effectiveSetCount: 4,
                plannedRestBetweenSets: session.restSecondsBetweenSets,
                plannedRestAfterExercise: session.restSecondsAfterExercise,
                templateRestSecondsAfter: ex.templates[set].restSecondsAfter,
                isLastSetOfWorkout: last))
        }
        XCTAssertEqual(rest(after: 0, last: false), 180)
        XCTAssertEqual(rest(after: 3, last: false), 240)
        // Added last, it is what ends the workout now, not Plank.
        XCTAssertFalse(s.plan.isLastRemainingBlock(of: s.id("Plank"), skipped: [], hasSetsLeft: { _ in false }))
        XCTAssertTrue(s.plan.isLastRemainingBlock(of: fly, skipped: [], hasSetsLeft: { _ in false }))
    }

    func testLoggedSetsStayWithTheirOwnSlotAcrossMovesAndResume() throws {
        var s = try start()
        let e = try library("Fly")
        let first = add(e, to: &s), second = add(e, to: &s)
        try log(s, slot: first, index: 0, at: 1, reps: 11)
        try log(s, slot: second, index: 0, at: 2, reps: 12)
        try log(s, slot: second, index: 1, at: 3, reps: 13)
        s.plan.moveUnit(containing: first, to: 0)
        s.plan.moveUnit(containing: second, to: 9)
        s.skipped = [second]
        try s.layout.persist(in: context)

        let plan = try resumed(s).plan
        XCTAssertEqual(plan.slotIDs.first, first)
        XCTAssertEqual(plan.slotIDs.last, second)
        func reps(_ id: UUID) throws -> [Int] {
            try XCTUnwrap(try persisted(WorkoutItem.self).first { $0.routineSlotID == id })
                .setLogs.sorted { $0.indexInExercise < $1.indexInExercise }.map(\.reps)
        }
        XCTAssertEqual(try reps(first), [11])
        XCTAssertEqual(try reps(second), [12, 13])
        XCTAssertEqual(try slot(plan, second).templates.count, s.sessions[second]?.sets, "the plan, not the logs")
    }

    /// Switching an added slot keeps the slot, its place, and that it was added.
    func testASwitchedAddedExerciseStaysItsSlot() throws {
        var s = try start()
        let id = add(try library("Fly"), to: &s)
        let dip = try library("Dip")
        guard let (b, e) = findSlotIndex(in: s.plan, routineSlotID: id) else { return XCTFail() }
        let outcome = ExerciseSwitchPlanAdapter.outcome(
            choice: .keepCurrentPlan, current: s.sessions[id], oldMode: .strength,
            newMode: .strength, resetSource: .appDefaults(for: .strength))
        applySwitchSnapshots(
            to: &s.plan.blocks[b].exercises[e], outcome: outcome, equipment: dip.equipmentType,
            setupNotes: dip.setupDefaults, usesDuration: false)
        s.plan.blocks[b].exercises[e].currentExerciseID = dip.id
        s.plan.blocks[b].exercises[e].name = dip.name
        s.sessions[id] = sessionPlanAfterSwitch(
            adapted: outcome.sessionPlan, previous: s.sessions[id], appliedAlternativeID: nil)
        s.sessions[id]?.basePlan = SessionPrescription.capture(s.plan.blocks[b].exercises[e])
        try log(s, slot: id, index: 0, at: 1, reps: 9)
        try SessionPrescription.persist(s.sessions, in: context)

        let ex = try slot(try resumed(s).plan, id)
        XCTAssertEqual(ex.name, "Dip")
        XCTAssertNotEqual(ex.originalExerciseID, dip.id)
        XCTAssertTrue(ex.isAdded)
        XCTAssertEqual(
            routineTemplateRequests(exercises: [ex], sessionPlans: s.sessions).count, 0)
        try finish(s)
        XCTAssertEqual(
            try recorded(s).flatMap(\.items).first { $0.routineSlotID == id }?.exercise?.name, "Dip")
    }

    // MARK: - Finish and Discard

    func testFinishRecordsEveryAddedExerciseInPlace() throws {
        var s = try start()
        let before = try routineState()
        let e = try library("Fly")
        let done = add(e, to: &s, at: 0), partial = add(e, to: &s, at: 3), none = add(e, to: &s)
        let sets = try XCTUnwrap(s.sessions[done]?.sets)
        try log(s, "Squat", index: 0, at: 50)
        for i in 0..<sets { try log(s, slot: done, index: i, at: 60 + Double(i), reps: 8) }
        try log(s, slot: partial, index: 0, at: 10, reps: 8)

        XCTAssertThrowsError(try finish(s, save: failingSave))
        XCTAssertNotNil(try storedLayout(s))
        XCTAssertEqual(names(try resumed(s).plan), s.names, "a failed Finish keeps them")

        try finish(s)

        let items = try recorded(s).flatMap(\.items)
        XCTAssertEqual(items.map(\.routineSlotID), s.plan.slotIDs)
        XCTAssertEqual(items.map(\.sessionOrder), Array(0..<8))
        func item(_ id: UUID) -> WorkoutItem? { items.first { $0.routineSlotID == id } }
        XCTAssertEqual(item(done)?.status, .completed)
        XCTAssertEqual(item(partial)?.status, .partial)
        XCTAssertEqual(item(none)?.status, .skipped)
        XCTAssertEqual(item(none)?.exercise?.id, e.id)
        XCTAssertEqual(item(none)?.plannedPrescriptionSnapshot?.sets, sets)
        // Chronological, whatever the exercise order.
        XCTAssertEqual(item(partial)?.setLogs.first?.sequence, 0)
        XCTAssertEqual(items.first { $0.exercise?.name == "Squat" }?.setLogs.first?.sequence, 1)
        XCTAssertEqual(item(done)?.setLogs.compactMap(\.sequence).sorted(), Array(2..<(2 + sets)))
        XCTAssertEqual(try routineState(), before)
        XCTAssertNil(s.appState.sessionLayoutJSON)
    }

    /// Routine Editor → Start New after a relaunch.
    func testEndingAColdSessionRecordsAddedExercises() throws {
        var s = try start()
        let fly = add(try library("Fly"), to: &s, prescription: richPlan)
        _ = try WorkoutLifecycleService.endActiveSession(
            workoutID: s.workout.id, in: context, history: HistoryRevision())
        let items = try recorded(s).flatMap(\.items)
        XCTAssertEqual(items.map(\.routineSlotID), s.plan.slotIDs)
        XCTAssertEqual(items.first { $0.routineSlotID == fly }?.plannedPrescriptionSnapshot?.sets, 4)
    }

    func testDiscardRemovesOnlyTheSession() throws {
        var s = try start()
        let before = try routineState()
        let fly = add(try library("Fly"), to: &s)
        try log(s, slot: fly, index: 0, at: 1, reps: 8)
        let exercises = try persisted(Exercise.self).count
        try WorkoutLifecycleService.saveAndExit(in: context)
        XCTAssertEqual(names(try resumed(s).plan), s.names, "Save & Exit keeps them")

        try WorkoutLifecycleService.discard(
            workout: s.workout, appState: s.appState, in: context, history: HistoryRevision())

        XCTAssertEqual(try persisted(Exercise.self).count, exercises)
        XCTAssertEqual(try routineState(), before)
        XCTAssertEqual(try persisted(WorkoutItem.self).count, 0)
        XCTAssertEqual(try persisted(SetLog.self).count, 0)
        XCTAssertNil(s.appState.sessionLayoutJSON)
        XCTAssertNil(s.appState.sessionPlansJSON)
    }

    // MARK: - Removing

    /// The view's `removeExercise`.
    private func remove(
        _ slotID: UUID, from s: inout Session,
        save: ModelContextSave.Save = ModelContextSave.live
    ) throws {
        let rest = try SessionAddedExercise.remove(
            slotID: slotID,
            from: .init(
                plan: s.plan, sessionPlans: s.sessions, currentSlotID: s.current,
                skippedSlotIDs: s.skipped),
            workout: s.workout, in: context, save: save)
        s.plan = rest.plan
        s.sessions = rest.sessionPlans
        s.current = rest.currentSlotID
        s.skipped = rest.skippedSlotIDs
    }

    func testThePositionOfferedFirstIsAfterTheCurrentExerciseOrItsSuperset() throws {
        let s = try start()
        for (name, position) in [("Bench", 1), ("Row", 2), ("Curl", 2), ("Squat", 3), ("Plank", 4)] {
            XCTAssertEqual(s.plan.defaultInsertion(after: s.id(name)), position, name)
        }
        XCTAssertEqual(s.plan.defaultInsertion(after: nil), 4)
    }

    func testRemovingAnEmptyAddedExerciseLeavesNoTrace() throws {
        var s = try start()
        let before = try routineState()
        let e = try library("Fly")
        let keep = add(e, to: &s), gone = add(e, to: &s, prescription: richPlan)
        s.skipped = [gone]
        s.current = s.id("Curl")
        try s.layout.persist(in: context)
        let exercises = try persisted(Exercise.self).count

        try remove(gone, from: &s)

        XCTAssertFalse(s.plan.slotIDs.contains(gone))
        XCTAssertTrue(s.plan.slotIDs.contains(keep), "the other copy stays")
        XCTAssertEqual(s.current, s.id("Curl"), "the exercise on screen stays")
        XCTAssertNil(s.sessions[gone])
        XCTAssertEqual(try storedLayout(s), s.layout)
        XCTAssertEqual(try storedLayout(s)?.skippedSlotIDs, [])
        XCTAssertEqual(s.appState.sessionPlansJSON?.contains(gone.uuidString), false)
        XCTAssertEqual(try resumed(s).plan.slotIDs, s.plan.slotIDs)
        XCTAssertEqual(try persisted(Exercise.self).count, exercises)
        XCTAssertEqual(try routineState(), before)

        try finish(s)
        XCTAssertEqual(try recorded(s).flatMap(\.items).map(\.routineSlotID), s.plan.slotIDs)
    }

    func testRemovingTheCurrentExerciseMovesToItsNeighbor() throws {
        var s = try start()
        let e = try library("Fly")
        s.current = add(e, to: &s)  // after Bench
        try remove(try XCTUnwrap(s.current), from: &s)
        XCTAssertEqual(s.current, s.id("Row"), "the next one")
        s.current = add(e, to: &s, at: 99)
        try remove(try XCTUnwrap(s.current), from: &s)
        XCTAssertEqual(s.current, s.id("Plank"), "the previous one at the end")
    }

    /// Working, warm-up and drop sets all count; undoing them allows it again.
    func testLoggedOrRoutineExercisesCannotBeRemoved() throws {
        var s = try start()
        let fly = add(try library("Fly"), to: &s)
        for (index, kind, sub) in [(0, SetKind.working, nil), (-1, .warmup, nil), (0, .dropset, 1)] as [(Int, SetKind, Int?)] {
            let set = try log(s, slot: fly, index: index, at: 1, reps: 8)
            set.kindRaw = kind.rawValue
            set.subIndex = sub
            try context.save()
            let before = s.plan.slotIDs
            XCTAssertThrowsError(try remove(fly, from: &s)) {
                XCTAssertEqual($0 as? SessionAddedExercise.RemoveError, .notRemovable)
            }
            XCTAssertEqual(s.plan.slotIDs, before)
            XCTAssertEqual(try persisted(SetLog.self).count, 1)
            s.workout.items.first?.setLogs.removeAll()
            context.delete(set)
            try context.save()
        }
        for name in ["Bench", "Row"] {
            XCTAssertThrowsError(try remove(s.id(name), from: &s), name)
        }
        XCTAssertThrowsError(try remove(UUID(), from: &s))

        // Undoing leaves an empty record of the slot; that goes too.
        XCTAssertEqual(s.workout.items.count, 1)
        try remove(fly, from: &s)
        XCTAssertEqual(try persisted(WorkoutItem.self).count, 0)
        XCTAssertEqual(try persisted(PlannedPrescriptionSnapshot.self).count, 0)
        XCTAssertFalse(try resumed(s).plan.slotIDs.contains(fly))
    }

    func testAFailedRemovalChangesNothingAndCanBeRetried() throws {
        var s = try start()
        let fly = add(try library("Fly"), to: &s, prescription: richPlan)
        let set = try log(s, slot: fly, index: 0, at: 1, reps: 8)
        s.workout.items.first?.setLogs.removeAll()
        context.delete(set)
        try s.layout.persist(in: context)
        let layout = s.layout, plans = s.sessions

        XCTAssertThrowsError(try remove(fly, from: &s, save: failingSave))

        XCTAssertTrue(s.plan.slotIDs.contains(fly))
        XCTAssertEqual(s.sessions, plans)
        XCTAssertEqual(try storedLayout(s), layout)
        XCTAssertEqual(s.appState.sessionPlansJSON?.contains(fly.uuidString), true)
        XCTAssertEqual(s.workout.items.count, 1)
        XCTAssertFalse(context.hasChanges)

        try remove(fly, from: &s)
        XCTAssertEqual(try resumed(s).plan.slotIDs, s.plan.slotIDs)
        XCTAssertEqual(s.workout.items.count, 0)
    }

    // MARK: - Failure and damage

    func testAFailedSaveKeepsTheExerciseForTheRetry() throws {
        var s = try start()
        try s.layout.persist(in: context)
        var state = SessionPlanSaveState()
        let fly = add(
            try library("Fly"), to: &s, prescription: richPlan, save: failingSave, state: &state)
        XCTAssertTrue(state.isLayoutUnsaved)
        XCTAssertEqual(state.failure, .save)
        XCTAssertEqual(state.saveAndExitBlocker, .saveAndExit)
        context.rollback()
        XCTAssertFalse(try coldPlan(s).slotIDs.contains(fly), "the store has the last saved session")

        s.layout.persist(in: context, state: &state)
        SessionPrescription.persist(s.sessions, in: context, state: &state)
        XCTAssertFalse(state.isUnsaved)
        let cold = try resumed(s)
        XCTAssertEqual(
            SessionPrescription.effective(
                session: cold.sessions[fly], exercise: try slot(cold.plan, fly)).techniques,
            richPlan.techniques)
    }

    /// With the layout lost, a logged added exercise still comes back, last.
    func testLoggedSetsBringAnAddedExerciseBackWithoutItsLayout() throws {
        var s = try start()
        let fly = add(try library("Fly"), to: &s, at: 0)
        let empty = add(try library("Dip"), to: &s)
        try log(s, slot: fly, index: 0, at: 1, reps: 8)
        for json in [nil, "junk", "{\"workoutID\":\"\(s.workout.id)\",\"blocks\":[{\"slotIDs\":[7]}]}"] {
            s.appState.sessionLayoutJSON = json
            try context.save()
            let plan = try resumed(s).plan
            XCTAssertEqual(names(plan), ["Bench", "Row", "Curl", "Squat", "Plank", "Fly"], json ?? "nil")
            XCTAssertTrue(try slot(plan, fly).isAdded)
            XCTAssertFalse(plan.slotIDs.contains(empty))
        }
        XCTAssertEqual(s.workout.items.count, 1)
    }

    /// With only its plan lost, it falls back to the defaults.
    func testAMissingPlanFallsBackToTheDefaults() throws {
        var s = try start()
        let e = try library("Fly")
        let fly = add(e, to: &s, prescription: richPlan)
        s.sessions[fly] = nil
        try SessionPrescription.persist(s.sessions, in: context)
        let plan = try coldPlan(s)
        XCTAssertEqual(names(plan), s.names)
        XCTAssertEqual(
            try slot(plan, fly).prescriptionSnapshot?.sets,
            SessionAddedExercise.make(e).exercise.prescriptionSnapshot?.sets)
    }

    func testAnAddedExerciseDeletedFromTheLibraryDoesNotHarmTheRest() throws {
        var s = try start()
        let e = try library("Fly")
        add(e, to: &s)
        context.delete(e)
        try context.save()
        XCTAssertEqual(names(try resumed(s).plan), ["Bench", "Row", "Curl", "Squat", "Plank"])
        try finish(s)
        XCTAssertEqual(try recorded(s).flatMap(\.items).count, 5)
    }

    func testAddedExercisesSurviveADeletedRoutine() throws {
        var s = try start()
        let fly = add(try library("Fly"), to: &s)
        context.delete(s.routine)
        try context.save()
        let plan = try resumed(s).plan
        XCTAssertEqual(names(plan), s.names)
        XCTAssertEqual(plan.blocks.flatMap(\.exercises).filter(\.isAdded).map(\.routineSlotID), [fly])
    }

    /// A P5 layout has no `isAdded`; nothing in it is taken for an addition.
    func testOlderLayoutsHaveNoAddedExercises() throws {
        let s = try start()
        try s.layout.persist(in: context)
        XCTAssertEqual(s.appState.sessionLayoutJSON?.contains("isAdded"), false)
        let plan = try resumed(s).plan
        XCTAssertEqual(plan.slotIDs, s.plan.slotIDs)
        XCTAssertFalse(plan.blocks.flatMap(\.exercises).contains { $0.isAdded || $0.routineExerciseID == nil })
    }
}
