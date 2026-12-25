import SwiftData
import XCTest

@testable import Log

/// P5 — the session's own exercise order, current exercise and skipped
/// exercises: moving, navigating, storing, resuming and finishing.
@MainActor
final class SessionLayoutTests: SwiftDataTestHarness {

    // MARK: - Fixtures

    private struct SaveFailed: Error {}
    private let failingSave: ModelContextSave.Save = { _ in throw SaveFailed() }

    private func slot(_ name: String, sets: Int = 3, order: Int = 0) -> RoutineExercise {
        let e = Exercise(name: name)
        context.insert(e)
        let p = SlotPrescription(sets: sets, repMin: 8, repMax: 10, restSecondsBetweenSets: 90)
        context.insert(p)
        let re = RoutineExercise(exercise: e, order: order, setTemplates: [])
        re.prescription = p
        context.insert(re)
        return re
    }

    /// Bench · Superset [Row 3, Curl 2] · Squat · Plank.
    private func routine() -> Routine {
        let blocks = [
            RoutineBlock(isSuperset: false, order: 0, exercises: [slot("Bench")]),
            RoutineBlock(
                isSuperset: true, order: 1,
                exercises: [slot("Row"), slot("Curl", sets: 2, order: 1)]),
            RoutineBlock(isSuperset: false, order: 2, exercises: [slot("Squat")]),
            RoutineBlock(isSuperset: false, order: 3, exercises: [slot("Plank")]),
        ]
        blocks.forEach { context.insert($0) }
        let r = Routine(name: "Full", blocks: blocks)
        context.insert(r)
        return r
    }

    private struct Session {
        var plan: WorkoutPlan
        var sessions: [UUID: SessionPlan]
        var current: UUID?
        var skipped: Set<UUID> = []
        let routine: Routine
        let workout: Workout
        let appState: AppState

        func id(_ name: String) -> UUID {
            plan.blocks.flatMap(\.exercises).first { $0.name == name }?.routineSlotID ?? UUID()
        }
        var names: [String] { plan.blocks.flatMap { $0.exercises.map(\.name) } }
        var layout: SessionLayout {
            SessionLayout(
                workoutID: workout.id, plan: plan, currentSlotID: current, skippedSlotIDs: skipped)
        }
    }

    private func start() throws -> Session {
        let routine = routine()
        var plan = StartWorkoutFromRoutineView.makePlan(from: routine)
        var sessions: [UUID: SessionPlan] = [:]
        for ex in plan.blocks.flatMap(\.exercises) {
            sessions[ex.routineSlotID] = SessionPlan(
                from: try XCTUnwrap(ex.prescriptionSnapshot), notes: nil, alternatives: [])
        }
        _ = SessionPrescription.freezeOrRestore(plan: &plan, sessionPlans: &sessions)
        let workout = Workout(routineName: routine.name, routineID: routine.id, items: [])
        context.insert(workout)
        let appState = BootstrapRoot.fetchOrCreateAppState(in: context)
        appState.workoutState = .active
        appState.activeWorkoutID = workout.id
        try SessionPrescription.persist(sessions, in: context)
        return Session(
            plan: plan, sessions: sessions, current: plan.slotIDs.first, routine: routine,
            workout: workout, appState: appState)
    }

    @discardableResult
    private func log(_ s: Session, _ name: String, index: Int, at t: Double) throws -> SetLog {
        let planEx = try XCTUnwrap(s.plan.blocks.flatMap(\.exercises).first { $0.name == name })
        let item: WorkoutItem
        if let existing = s.workout.items.first(where: { $0.routineSlotID == planEx.routineSlotID }) {
            item = existing
        } else {
            let id = planEx.currentExerciseID
            let exercise = try XCTUnwrap(
                try context.fetch(FetchDescriptor<Exercise>()).first { $0.id == id })
            item = WorkoutItem(exercise: exercise, setLogs: [])
            WorkoutItemSnapshotWriter.populate(
                item, from: planEx, liveSwappedExercise: nil, in: context)
            s.workout.items.append(item)
        }
        let set = SetLog(
            indexInExercise: index, kind: .working, reps: 8, weight: 60,
            timestamp: Date(timeIntervalSince1970: 1_800_000_000 + t))
        item.setLogs.append(set)
        try context.save()
        return set
    }

    /// The plan a relaunched app rebuilds, in a context that saw none of this.
    private func coldPlan(_ s: Session) throws -> WorkoutPlan {
        let fresh = ModelContext(container)
        let workoutID = s.workout.id
        let workout = try XCTUnwrap(
            try fresh.fetch(FetchDescriptor<Workout>()).first { $0.id == workoutID })
        return try XCTUnwrap(WorkoutResumeService.rebuildPlan(for: workout, in: fresh))
    }

    private func storedLayout(_ s: Session) throws -> SessionLayout? {
        let state = try ModelContext(container).fetch(FetchDescriptor<AppState>()).first
        return SessionLayout.decode(state?.sessionLayoutJSON, workoutID: s.workout.id)
    }

    private func names(_ plan: WorkoutPlan) -> [String] {
        plan.blocks.flatMap { $0.exercises.map(\.name) }
    }

    private func finish(_ s: Session, save: ModelContextSave.Save = ModelContextSave.live) throws {
        try WorkoutLifecycleService.finish(
            workout: s.workout, appState: s.appState, in: context, save: save,
            history: HistoryRevision(),
            finalize: {
                WorkoutFinalizer.finalize(
                    s.workout, plan: s.plan, sessionPlans: s.sessions, in: self.context)
            })
    }

    private func recorded(_ s: Session) throws -> [WorkoutItemGroup] {
        let id = s.workout.id
        let w = try XCTUnwrap(
            try ModelContext(container).fetch(FetchDescriptor<Workout>()).first { $0.id == id })
        return groupItemsBySourceBlock(w.items)
    }

    // MARK: - Reordering

    func testAnExerciseMovesToAnyPositionAndClampsAtTheEnds() throws {
        var s = try start()
        XCTAssertTrue(s.plan.moveUnit(containing: s.id("Squat"), to: 0))
        XCTAssertEqual(s.names, ["Squat", "Bench", "Row", "Curl", "Plank"])
        XCTAssertTrue(s.plan.moveUnit(containing: s.id("Squat"), to: 99))
        XCTAssertEqual(s.names, ["Bench", "Row", "Curl", "Plank", "Squat"])
        XCTAssertTrue(s.plan.moveUnit(containing: s.id("Squat"), to: -5))
        XCTAssertEqual(s.names, ["Squat", "Bench", "Row", "Curl", "Plank"])
        XCTAssertFalse(s.plan.moveUnit(containing: s.id("Squat"), to: 0), "already there")
        XCTAssertFalse(s.plan.moveUnit(containing: UUID(), to: 0), "unknown slot")
    }

    func testMovingAnyMemberMovesTheWholeSupersetInItsOrder() throws {
        var s = try start()
        XCTAssertTrue(s.plan.moveUnit(containing: s.id("Curl"), to: 2))
        XCTAssertEqual(s.names, ["Bench", "Squat", "Row", "Curl", "Plank"])
        XCTAssertEqual(s.plan.blocks.map(\.exercises.count), [1, 1, 2, 1])
        XCTAssertTrue(s.plan.blocks[2].isSuperset)
    }

    func testNoMoveCanLandInsideASuperset() throws {
        let s = try start()
        for name in s.names {
            for destination in -1...5 {
                var plan = s.plan
                plan.moveUnit(containing: s.id(name), to: destination)
                let order = names(plan)
                let row = try XCTUnwrap(order.firstIndex(of: "Row"))
                XCTAssertEqual(order[safe: row + 1], "Curl", "\(name) to \(destination)")
                XCTAssertEqual(Set(order), Set(s.names))
            }
        }
    }

    /// Without its routine a session has one block per exercise; superset
    /// members must still move together.
    func testSupersetMembersInSeparateBlocksStillMoveTogether() throws {
        var s = try start()
        s.plan.blocks = s.plan.blocks.flatMap { block in
            block.exercises.map {
                PlanBlock(
                    isSuperset: false, restAfterSeconds: nil, supersetRoundRestSeconds: nil,
                    exercises: [$0])
            }
        }
        XCTAssertEqual(s.plan.movableUnits, [[0], [1, 2], [3], [4]])
        XCTAssertTrue(s.plan.moveUnit(containing: s.id("Plank"), to: 1))
        XCTAssertTrue(s.plan.moveUnit(containing: s.id("Row"), to: 0))
        XCTAssertEqual(s.names, ["Row", "Curl", "Bench", "Plank", "Squat"])
    }

    /// The Reorder sheet's drags: `onMove` counts rows before removal.
    func testListMovesMatchTheRowsTheyWereDroppedOn() throws {
        let s = try start()  // rows: Bench, Row+Curl, Squat, Plank
        for (from, to, expected) in [
            (3, 0, ["Plank", "Bench", "Row", "Curl", "Squat"]),
            (0, 2, ["Row", "Curl", "Bench", "Squat", "Plank"]),
            (1, 4, ["Bench", "Squat", "Plank", "Row", "Curl"]),
            (2, 2, s.names), (2, 3, s.names), (9, 0, s.names),
        ] {
            var plan = s.plan
            plan.moveUnits(from: IndexSet(integer: from), to: to)
            XCTAssertEqual(names(plan), expected, "\(from) to \(to)")
        }
    }

    func testReorderingTouchesNoPerformanceData() throws {
        var s = try start()
        for (i, name) in ["Bench", "Curl", "Squat"].enumerated() { try log(s, name, index: 0, at: Double(i)) }
        func sets() throws -> [String] {
            try persisted(WorkoutItem.self).map { item in
                "\(item.routineSlotID?.uuidString ?? "") \(item.exercise?.name ?? "") "
                    + item.setLogs.map { "\($0.indexInExercise) \($0.reps) \($0.weight ?? 0) \($0.timestamp)" }
                    .joined()
            }.sorted()
        }
        let before = try sets()
        s.plan.moveUnits(from: IndexSet(integer: 1), to: 4)
        s.plan.moveUnits(from: IndexSet(integer: 0), to: 2)
        s.skipped = [s.id("Curl")]
        try s.layout.persist(in: context)
        XCTAssertEqual(try sets(), before)
    }

    // MARK: - Navigation

    func testSteppingFollowsTheSessionOrderThroughSupersets() throws {
        var s = try start()
        s.plan.moveUnit(containing: s.id("Row"), to: 0)
        var visited = ["Row"]
        var at = s.id("Row")
        while let next = s.plan.slotID(from: at, offset: 1) {
            at = next
            visited.append(s.plan.blocks.flatMap(\.exercises).first { $0.routineSlotID == at }?.name ?? "?")
        }
        XCTAssertEqual(visited, ["Row", "Curl", "Bench", "Squat", "Plank"])
        XCTAssertEqual(s.plan.slotID(from: s.id("Bench"), offset: -1), s.id("Curl"), "enters at the end")
        XCTAssertNil(s.plan.slotID(from: s.id("Row"), offset: -1))
        XCTAssertNil(s.plan.slotID(from: UUID(), offset: 1))
    }

    /// Navigation is by slot, so the same exercise used twice stays two stops.
    func testTheSameExerciseTwiceIsTwoStops() throws {
        var s = try start()
        s.plan.blocks[3].exercises[0].id = s.plan.blocks[0].exercises[0].id
        s.plan.blocks[3].exercises[0].currentExerciseID = s.plan.blocks[0].exercises[0].currentExerciseID
        XCTAssertEqual(s.plan.slotID(from: s.id("Squat"), offset: 1), s.id("Plank"))
        XCTAssertNil(s.plan.slotID(from: s.id("Plank"), offset: 1))
    }

    func testTheCurrentExerciseStaysTheSameWhenTheOrderAroundItChanges() throws {
        var s = try start()
        s.current = s.id("Curl")
        s.plan.moveUnit(containing: s.id("Plank"), to: 0)
        s.plan.moveUnit(containing: s.id("Curl"), to: 3)
        XCTAssertEqual(s.names, ["Plank", "Bench", "Squat", "Row", "Curl"])
        try s.layout.persist(in: context)

        XCTAssertEqual(try storedLayout(s)?.currentSlotID, s.id("Curl"))
        XCTAssertEqual(s.appState.activeBlockIndex, 3, "the position older builds read")
        XCTAssertEqual(s.appState.activeExerciseIndex, 1)
    }

    func testJumpingToASupersetLandsOnItsCurrentRound() throws {
        let s = try start()
        let block = s.plan.blocks[1]
        func target(_ logged: [String: Set<Int>], skipped: Set<UUID> = []) -> UUID? {
            block.jumpTarget(
                skipped: skipped, setCount: { $0.name == "Curl" ? 2 : 3 },
                isComplete: { logged[$0.name, default: []].contains($1) })
        }
        XCTAssertEqual(target([:]), s.id("Row"))
        XCTAssertEqual(target(["Row": [0]]), s.id("Curl"))
        XCTAssertEqual(target(["Row": [0, 1], "Curl": [0, 1]]), s.id("Row"), "Curl has no third set")
        XCTAssertEqual(target(["Row": [0, 1, 2], "Curl": [0, 1]]), s.id("Row"), "all done")
        XCTAssertEqual(target([:], skipped: [s.id("Row")]), s.id("Curl"))
        XCTAssertEqual(target([:], skipped: [s.id("Row"), s.id("Curl")]), s.id("Row"), "still reachable")
        XCTAssertEqual(
            s.plan.blocks[0].jumpTarget(skipped: [], setCount: { _ in 3 }, isComplete: { _, _ in true }),
            s.id("Bench"))
    }

    // MARK: - Skipping

    func testSkippingIsReversibleAndKeepsPositionAndSets() throws {
        var s = try start()
        try log(s, "Squat", index: 0, at: 1)
        s.skipped = [s.id("Squat"), UUID()]
        try s.layout.persist(in: context)

        XCTAssertEqual(try storedLayout(s)?.skippedSlotIDs, [s.id("Squat")], "unknown slots dropped")
        XCTAssertEqual(names(try coldPlan(s)), s.names)
        XCTAssertEqual(s.plan.slotID(from: s.id("Curl"), offset: 1), s.id("Squat"), "can return to it")
        XCTAssertEqual(s.workout.items.first?.setLogs.count, 1)

        s.skipped.remove(s.id("Squat"))
        try s.layout.persist(in: context)
        XCTAssertEqual(try storedLayout(s)?.skippedSlotIDs, [])
    }

    /// A skipped superset member neither blocks the others nor is waited for.
    func testASkippedMemberSitsOutTheSupersetRounds() throws {
        let s = try start()
        let block = s.plan.blocks[1]
        let count: (PlanExercise) -> Int = { $0.name == "Curl" ? 2 : 3 }
        XCTAssertEqual(block.roundSetCounts(skipped: [], setCount: count), [3, 2])
        let skipped: Set<UUID> = [s.id("Row")]
        let counts = block.roundSetCounts(skipped: skipped, setCount: count)
        XCTAssertEqual(counts, [0, 2])
        XCTAssertTrue(SupersetRoundMath.isSetLoggable(
            isSuperset: true, exerciseIndex: 1, setIndex: 1, setCounts: counts,
            alreadyLogged: false, isComplete: { $0 == 1 && $1 == 0 }))
        XCTAssertEqual(
            SupersetRoundMath.nextLoggableSlot(setCounts: counts, isComplete: { _, _ in false })?.exercise, 1)
        XCTAssertEqual(
            block.roundSetCounts(skipped: skipped, logging: s.id("Row"), setCount: count), [3, 2],
            "logged anyway: takes part in its round")
        // Switching another member must not delete sets logged past the skipped one.
        XCTAssertTrue(supersetLogsToInvalidate(
            slotOrder: [s.id("Row"), s.id("Curl")],
            setCounts: [s.id("Row"): 0, s.id("Curl"): 2],
            loggedBySlot: [s.id("Curl"): [0, 1]]).isEmpty)
    }

    // MARK: - Rest

    /// Only the set that ends the workout has no rest, wherever the user
    /// jumped from and whatever the order.
    func testOnlyTheLastRemainingBlockEndsTheWorkout() throws {
        var s = try start()
        func isLast(_ name: String, left: Set<String>, skipped: Set<String> = []) -> Bool {
            s.plan.isLastRemainingBlock(
                of: s.id(name), skipped: Set(skipped.map(s.id)), hasSetsLeft: { left.contains($0.name) })
        }
        XCTAssertTrue(isLast("Plank", left: ["Plank"]))
        XCTAssertFalse(isLast("Plank", left: ["Bench"]), "jumped ahead: Bench is still to do")
        XCTAssertFalse(isLast("Squat", left: []), "Plank follows")
        XCTAssertTrue(isLast("Plank", left: ["Bench"], skipped: ["Bench"]))
        XCTAssertTrue(isLast("Squat", left: ["Plank"], skipped: ["Plank"]), "nothing after it")
        XCTAssertFalse(isLast("Curl", left: ["Row"]))
        s.plan.moveUnit(containing: s.id("Row"), to: 3)
        XCTAssertTrue(isLast("Curl", left: ["Row"]), "the superset is last now")
        XCTAssertFalse(isLast("Plank", left: []))
    }

    func testLayoutChangesLeaveTheRunningRestAlone() throws {
        var s = try start()
        let ends = Date(timeIntervalSince1970: 1_900_000_000)
        s.appState.activeRestEndsAt = ends
        s.appState.activeRestSlotID = s.id("Bench")
        try context.save()

        s.plan.moveUnit(containing: s.id("Bench"), to: 3)
        s.current = s.id("Plank")
        s.skipped = [s.id("Bench")]
        try s.layout.persist(in: context)

        let state = try XCTUnwrap(try ModelContext(container).fetch(FetchDescriptor<AppState>()).first)
        XCTAssertEqual(state.activeRestEndsAt, ends)
        XCTAssertEqual(state.activeRestSlotID, s.id("Bench"))
    }

    // MARK: - Cold resume

    func testColdResumeRestoresOrderCurrentSkippedSetsAndPrescriptions() throws {
        var s = try start()
        let bench = s.id("Bench")
        try log(s, "Bench", index: 0, at: 1)
        s.sessions[bench]?.sets = 5
        try SessionPrescription.persist(s.sessions, in: context)
        s.plan.moveUnit(containing: bench, to: 3)
        s.plan.moveUnit(containing: s.id("Curl"), to: 0)
        s.current = s.id("Curl")
        s.skipped = [s.id("Squat")]
        try s.layout.persist(in: context)
        // The routine is reordered during the workout: blocks and members.
        s.routine.blocks.forEach { $0.order = 3 - $0.order }
        for re in s.routine.blocks.flatMap(\.exercises) where re.exercise?.name == "Row" {
            re.order = 9
        }
        try context.save()

        var plan = try coldPlan(s)

        XCTAssertEqual(names(plan), ["Row", "Curl", "Squat", "Plank", "Bench"])
        XCTAssertEqual(plan.blocks.map(\.isSuperset), [true, false, false, false])
        let stored = try XCTUnwrap(try storedLayout(s))
        XCTAssertEqual(stored, s.layout)
        let json = try ModelContext(container).fetch(FetchDescriptor<AppState>()).first?.sessionPlansJSON
        var sessions = SessionPrescription.decode(json, validSlotIDs: Set(plan.slotIDs))
        XCTAssertFalse(SessionPrescription.freezeOrRestore(plan: &plan, sessionPlans: &sessions))
        XCTAssertEqual(sessions[bench]?.sets, 5)
        XCTAssertEqual(s.workout.items.first { $0.routineSlotID == bench }?.setLogs.count, 1)
        // The routine kept its own order.
        XCTAssertEqual(
            s.routine.blocks.sorted { $0.order < $1.order }.first?.exercises.first?.exercise?.name, "Plank")
    }

    func testColdResumeWithoutTheRoutineKeepsTheOrder() throws {
        var s = try start()
        for (i, name) in ["Bench", "Row", "Curl", "Squat", "Plank"].enumerated() {
            try log(s, name, index: 0, at: Double(i))
        }
        s.plan.moveUnit(containing: s.id("Row"), to: 3)
        s.plan.moveUnit(containing: s.id("Plank"), to: 0)
        try s.layout.persist(in: context)
        context.delete(s.routine)
        try context.save()

        XCTAssertEqual(names(try coldPlan(s)), ["Plank", "Bench", "Squat", "Row", "Curl"])
    }

    // MARK: - Removed from the routine during the workout

    private func removeFromRoutine(_ s: Session, _ name: String) throws {
        let block = try XCTUnwrap(s.routine.blocks.first { block in
            block.exercises.contains { $0.exercise?.name == name }
        })
        if block.exercises.count == 1 {
            RoutineBlockBuilder.deleteBlock(block, from: s.routine, in: context)
        } else {
            let slot = try XCTUnwrap(block.exercises.first { $0.exercise?.name == name })
            block.exercises.removeAll { $0 === slot }
            context.delete(slot)
        }
        try context.save()
    }

    /// The cold-resumed session with its frozen plans restored, as the Active
    /// Workout screen and the Routine Editor finish both do it.
    private func resumed(_ s: Session) throws -> (plan: WorkoutPlan, sessions: [UUID: SessionPlan]) {
        var plan = try coldPlan(s)
        let json = try ModelContext(container).fetch(FetchDescriptor<AppState>()).first?.sessionPlansJSON
        var sessions = SessionPrescription.decode(json, validSlotIDs: Set(plan.slotIDs))
        XCTAssertFalse(SessionPrescription.freezeOrRestore(plan: &plan, sessionPlans: &sessions))
        return (plan, sessions)
    }

    func testExercisesRemovedFromTheRoutineStayInTheSession() throws {
        var s = try start()
        try log(s, "Squat", index: 0, at: 1)
        s.sessions[s.id("Plank")]?.sets = 7
        try SessionPrescription.persist(s.sessions, in: context)
        s.plan.moveUnit(containing: s.id("Squat"), to: 0)
        s.current = s.id("Squat")
        s.skipped = [s.id("Plank")]
        try s.layout.persist(in: context)
        try removeFromRoutine(s, "Squat")  // logged
        try removeFromRoutine(s, "Plank")  // never logged

        let (plan, sessions) = try resumed(s)

        XCTAssertEqual(names(plan), ["Squat", "Bench", "Row", "Curl", "Plank"])
        XCTAssertEqual(plan.slotIDs, s.plan.slotIDs)
        XCTAssertEqual(try storedLayout(s)?.currentSlotID, s.id("Squat"))
        XCTAssertEqual(try storedLayout(s)?.skippedSlotIDs, [s.id("Plank")])
        for name in ["Squat", "Plank"] {
            let ex = try XCTUnwrap(plan.blocks.flatMap(\.exercises).first { $0.name == name })
            XCTAssertEqual(ex.prescriptionSnapshot?.sets, 3, "the frozen plan, not a default")
            XCTAssertEqual(ex.prescriptionSnapshot?.restSecondsBetweenSets, 90)
            XCTAssertEqual(ex.templates.count, 3)
            XCTAssertFalse(ex.isInRoutine)
        }
        XCTAssertEqual(
            SessionPrescription.effective(
                session: sessions[s.id("Plank")],
                exercise: try XCTUnwrap(plan.blocks.last?.exercises.first)).sets, 7)

        // Nothing offers to write a plan to a slot the routine no longer has.
        let requests = routineTemplateRequests(
            exercises: plan.blocks.flatMap(\.exercises), sessionPlans: sessions)
        XCTAssertEqual(requests.count, 3)

        // The routine wasn't given them back.
        XCTAssertEqual(try persisted(Routine.self).first?.blocks.count, 2)
    }

    func testARemovedSupersetMemberReturnsToItsSuperset() throws {
        let s = try start()
        try s.layout.persist(in: context)
        try removeFromRoutine(s, "Row")

        let plan = try resumed(s).plan

        XCTAssertEqual(names(plan), s.names)
        XCTAssertEqual(plan.blocks.map(\.isSuperset), [false, true, false, false])
        XCTAssertEqual(plan.movableUnits.count, 4)
    }

    func testADeletedRoutineLeavesTheWholeSession() throws {
        var s = try start()
        try log(s, "Curl", index: 0, at: 1)
        s.plan.moveUnit(containing: s.id("Row"), to: 0)
        try s.layout.persist(in: context)
        context.delete(s.routine)
        try context.save()

        let plan = try resumed(s).plan

        XCTAssertEqual(names(plan), ["Row", "Curl", "Bench", "Squat", "Plank"])
        XCTAssertEqual(plan.blocks.map(\.isSuperset), [true, false, false, false])
        XCTAssertEqual(plan.routineName, "Full")
    }

    /// Finish after a relaunch records removed exercises like any other.
    func testFinishRecordsExercisesRemovedFromTheRoutine() throws {
        var s = try start()
        try log(s, "Squat", index: 0, at: 1)
        s.plan.moveUnit(containing: s.id("Plank"), to: 0)
        try s.layout.persist(in: context)
        try removeFromRoutine(s, "Squat")
        try removeFromRoutine(s, "Curl")

        _ = try WorkoutLifecycleService.endActiveSession(
            workoutID: s.workout.id, in: context, history: HistoryRevision())

        let groups = try recorded(s)
        XCTAssertEqual(
            groups.map { $0.items.map { $0.exerciseNameSnapshot ?? "?" } },
            [["Plank"], ["Bench"], ["Row", "Curl"], ["Squat"]])
        XCTAssertEqual(groups.last?.items.first?.status, .partial)
        XCTAssertEqual(groups.last?.items.first?.setLogs.first?.reps, 8)
        XCTAssertEqual(groups[2].items.last?.plannedPrescriptionSnapshot?.sets, 2)
    }

    /// The one case that can't be rebuilt: the exercise itself is gone. The
    /// rest of the session is unaffected, and logged sets stay in the workout.
    func testADeletedExerciseIsLeftOutSafely() throws {
        let s = try start()
        try log(s, "Squat", index: 0, at: 1)
        try s.layout.persist(in: context)
        try removeFromRoutine(s, "Plank")
        try removeFromRoutine(s, "Squat")
        for e in try context.fetch(FetchDescriptor<Exercise>()) where ["Plank", "Squat"].contains(e.name) {
            s.workout.items.filter { $0.exercise === e }.forEach { $0.exercise = nil }
            context.delete(e)
        }
        try context.save()

        XCTAssertEqual(names(try coldPlan(s)), ["Bench", "Row", "Curl"])
        XCTAssertEqual(s.workout.items.first?.setLogs.count, 1)
    }

    /// A layout from slice 1 has no block details: order only, as before.
    func testALayoutWithoutDetailsStillRestoresTheOrder() throws {
        var s = try start()
        s.plan.moveUnit(containing: s.id("Plank"), to: 0)
        var layout = s.layout
        for i in layout.blocks.indices { layout.blocks[i].details = nil }
        try layout.persist(in: context)
        try removeFromRoutine(s, "Squat")
        XCTAssertEqual(names(try coldPlan(s)), ["Plank", "Bench", "Row", "Curl"])
    }

    // MARK: - Legacy, malformed, obsolete

    func testLegacyAndUnreadableLayoutsKeepTheRoutineOrder() throws {
        var s = try start()
        let original = s.names
        s.plan.moveUnit(containing: s.id("Plank"), to: 0)
        try s.layout.write(to: s.appState)
        let foreign = s.appState.sessionLayoutJSON?
            .replacingOccurrences(of: s.workout.id.uuidString, with: UUID().uuidString)
        for json in [nil, "", "not json", "[]", "{}", "{\"blocks\":[]}", foreign] {
            s.appState.sessionLayoutJSON = json
            try context.save()
            XCTAssertNil(try storedLayout(s))
            XCTAssertEqual(names(try coldPlan(s)), original, json ?? "nil")
        }
    }

    func testDamagedEntriesCostOnlyThemselves() throws {
        let s = try start()
        s.appState.sessionLayoutJSON = """
            {"workoutID":"\(s.workout.id)","currentSlotID":7,"skippedSlotIDs":["x","\(s.id("Row"))"],
             "blocks":[{"slotIDs":["\(s.id("Plank"))"]},{"nope":1},"junk",
                       {"slotIDs":["\(s.id("Bench"))"]}],"added":[1]}
            """
        try context.save()
        let layout = try XCTUnwrap(try storedLayout(s))
        XCTAssertEqual(layout.blocks.count, 2)
        XCTAssertNil(layout.currentSlotID)
        XCTAssertEqual(layout.skippedSlotIDs, [s.id("Row")])
        XCTAssertEqual(
            names(try coldPlan(s)), ["Plank", "Bench", "Row", "Curl", "Squat"], "unlisted ones follow")
    }

    func testObsoleteDuplicateAndSplitEntriesNeverLoseOrSplitExercises() throws {
        let s = try start()
        var layout = s.layout
        layout.blocks = [
            .init(slotIDs: [UUID()]), .init(slotIDs: []), .init(slotIDs: [s.id("Curl")]),
            .init(slotIDs: [s.id("Squat")]), .init(slotIDs: [s.id("Row"), s.id("Squat")]),
        ]
        var plan = s.plan
        layout.apply(to: &plan)
        XCTAssertEqual(names(plan), ["Curl", "Row", "Squat", "Bench", "Plank"])
        XCTAssertEqual(plan.blocks.first?.exercises.count, 2, "still one superset")
    }

    // MARK: - Persistence and lifecycle

    func testAFailedSaveKeepsTheStoredLayoutAndARetryStoresTheLatest() throws {
        var s = try start()
        try s.layout.persist(in: context)
        let before = s.layout
        s.plan.moveUnit(containing: s.id("Plank"), to: 0)
        XCTAssertThrowsError(try s.layout.persist(in: context, save: failingSave))
        XCTAssertEqual(try storedLayout(s), before)

        context.rollback()  // another operation's failure discards the pending write
        try s.layout.persist(in: context)
        XCTAssertEqual(try storedLayout(s), s.layout)
        XCTAssertEqual(names(try coldPlan(s)).first, "Plank")
    }

    /// The banner, Retry and Save & Exit follow what is actually unsaved.
    func testTheSaveStateSaysWhatIsUnsaved() throws {
        var s = try start()
        var state = SessionPlanSaveState()
        s.plan.moveUnit(containing: s.id("Plank"), to: 0)

        s.layout.persist(in: context, state: &state, save: failingSave)
        XCTAssertTrue(state.isUnsaved)
        XCTAssertNil(state.failure, "the plans are fine")
        XCTAssertEqual(state.bannerTitle, "Exercise list changes not saved")
        XCTAssertEqual(state.saveAndExitBlocker, .saveAndExit)

        s.sessions[s.id("Bench")]?.rir = .nan
        SessionPrescription.persist(s.sessions, in: context, state: &state)
        XCTAssertEqual(state.bannerTitle, "Plan and exercise list changes not saved")

        // The layout is stored although the plans still can't be.
        s.layout.persist(in: context, state: &state)
        XCTAssertEqual(try storedLayout(s), s.layout)
        XCTAssertEqual(state.bannerTitle, "Plan changes not saved")
        XCTAssertEqual(state.saveAndExitBlocker, .sessionPlansNotSaved)

        s.sessions[s.id("Bench")]?.rir = 2
        SessionPrescription.persist(s.sessions, in: context, state: &state)
        XCTAssertFalse(state.isUnsaved)
        XCTAssertNil(state.saveAndExitBlocker)
    }

    func testSaveAndExitKeepsTheLayoutAndDiscardClearsIt() throws {
        var s = try start()
        s.plan.moveUnit(containing: s.id("Plank"), to: 0)
        try s.layout.persist(in: context)
        try WorkoutLifecycleService.saveAndExit(in: context)
        XCTAssertEqual(try storedLayout(s), s.layout)

        XCTAssertThrowsError(try WorkoutLifecycleService.discard(
            workout: s.workout, appState: s.appState, in: context, save: failingSave,
            history: HistoryRevision()))
        XCTAssertNotNil(s.appState.sessionLayoutJSON, "still active, still ordered")
        try WorkoutLifecycleService.discard(
            workout: s.workout, appState: s.appState, in: context, history: HistoryRevision())
        XCTAssertNil(s.appState.sessionLayoutJSON)
    }

    func testFinishRecordsTheSessionOrderAndStatusFromWorkDone() throws {
        var s = try start()
        for i in 0..<3 { try log(s, "Squat", index: i, at: Double(i)) }
        try log(s, "Bench", index: 0, at: 10)
        s.plan.moveUnit(containing: s.id("Plank"), to: 0)
        s.plan.moveUnit(containing: s.id("Curl"), to: 3)
        s.skipped = [s.id("Squat"), s.id("Bench")]
        try s.layout.persist(in: context)

        XCTAssertThrowsError(try finish(s, save: failingSave))
        XCTAssertNotNil(try storedLayout(s), "a failed Finish keeps the session")
        XCTAssertTrue(s.workout.items.allSatisfy { $0.sessionOrder == nil })

        try finish(s)

        let groups = try recorded(s)
        XCTAssertEqual(
            groups.map { $0.items.map { $0.exerciseNameSnapshot ?? "?" } },
            [["Plank"], ["Bench"], ["Squat"], ["Row", "Curl"]])
        let items = groups.flatMap(\.items)
        XCTAssertEqual(items.map(\.status), [.skipped, .partial, .completed, .skipped, .skipped])
        XCTAssertEqual(items.map { $0.exercise?.name ?? "?" }, ["Plank", "Bench", "Squat", "Row", "Curl"])
        XCTAssertEqual(items.map(\.routineSlotID), s.plan.slotIDs)
        XCTAssertEqual(items.map(\.setLogs.count), [0, 1, 3, 0, 0])
        XCTAssertNil(s.appState.sessionLayoutJSON)
        XCTAssertEqual(
            s.routine.blocks.sorted { $0.order < $1.order }.map { $0.exercises.count }, [1, 2, 1, 1])
        XCTAssertEqual(
            s.routine.blocks.sorted { $0.order < $1.order }.first?.exercises.first?.exercise?.name, "Bench")
    }

    /// Routine Editor → Start New after a relaunch: no screen holds the plan.
    func testEndingAColdSessionRecordsTheStoredOrder() throws {
        var s = try start()
        try log(s, "Bench", index: 0, at: 1)
        s.plan.moveUnit(containing: s.id("Bench"), to: 3)
        try s.layout.persist(in: context)
        // Members swapped in the routine meanwhile: History keeps the session's.
        for re in s.routine.blocks.flatMap(\.exercises) where re.exercise?.name == "Row" {
            re.order = 9
        }
        try context.save()

        _ = try WorkoutLifecycleService.endActiveSession(
            workoutID: s.workout.id, in: context, history: HistoryRevision())

        XCTAssertEqual(
            try recorded(s).map { $0.items.map { $0.exerciseNameSnapshot ?? "?" } },
            [["Row", "Curl"], ["Squat"], ["Plank"], ["Bench"]])
    }

    /// A switched exercise and a full plan edit keep their slot, so they move
    /// with it and survive a cold resume and Finish.
    func testASwitchedAndEditedSlotKeepsItsPlaceAndPlan() throws {
        var s = try start()
        let squat = s.id("Squat")
        let legPress = Exercise(name: "Leg Press")
        context.insert(legPress)
        guard let (b, e) = findSlotIndex(in: s.plan, routineSlotID: squat) else { return XCTFail() }
        s.plan.blocks[b].exercises[e].currentExerciseID = legPress.id
        s.plan.blocks[b].exercises[e].name = legPress.name
        let item = WorkoutItem(exercise: legPress, setLogs: [])
        WorkoutItemSnapshotWriter.populate(
            item, from: s.plan.blocks[b].exercises[e], liveSwappedExercise: legPress, in: context)
        s.workout.items.append(item)
        s.plan.moveUnit(containing: squat, to: 0)
        s.sessions[squat]?.sets = 6
        try SessionPrescription.persist(s.sessions, in: context)
        try s.layout.persist(in: context)

        let cold = try coldPlan(s)
        XCTAssertEqual(names(cold), ["Leg Press", "Bench", "Row", "Curl", "Plank"])
        XCTAssertEqual(cold.slotIDs.first, squat)

        try finish(s)
        let first = try XCTUnwrap(try recorded(s).first?.items.first)
        XCTAssertEqual(first.exercise?.name, "Leg Press")
        XCTAssertEqual(first.plannedPrescriptionSnapshot?.sets, 6)
    }
}
