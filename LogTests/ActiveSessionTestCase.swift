import SwiftData
import XCTest

@testable import Log

/// A started session to test layouts, added exercises and lifecycle on.
@MainActor
class ActiveSessionTestCase: SwiftDataTestHarness {

    // MARK: - Fixtures

    struct SaveFailed: Error {}
    let failingSave: ModelContextSave.Save = { _ in throw SaveFailed() }

    func slot(_ name: String, sets: Int = 3, order: Int = 0) -> RoutineExercise {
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
    func routine() -> Routine {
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

    struct Session {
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

    func start() throws -> Session {
        let routine = routine()
        // As in the app: a slot's identifier is only permanent once saved.
        try context.save()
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
    func log(_ s: Session, _ name: String, index: Int, at t: Double) throws -> SetLog {
        try log(s, slot: s.id(name), index: index, at: t, reps: 8)
    }

    /// The view's `appendSetLog`: the slot's item is created on its first set.
    @discardableResult
    func log(_ s: Session, slot slotID: UUID, index: Int, at t: Double, reps: Int) throws -> SetLog {
        let planEx = try XCTUnwrap(
            s.plan.blocks.flatMap(\.exercises).first { $0.routineSlotID == slotID })
        let item: WorkoutItem
        if let existing = s.workout.items.first(where: { $0.routineSlotID == slotID }) {
            item = existing
        } else {
            let id = planEx.currentExerciseID
            let exercise = try XCTUnwrap(
                try context.fetch(FetchDescriptor<Exercise>()).first { $0.id == id })
            item = WorkoutItem(exercise: exercise, setLogs: [])
            WorkoutItemSnapshotWriter.populate(
                item, from: planEx,
                liveSwappedExercise: planEx.currentExerciseID == planEx.originalExerciseID
                    ? nil : exercise, in: context)
            s.workout.items.append(item)
        }
        let set = SetLog(
            indexInExercise: index, kind: .working, reps: reps, weight: 60,
            timestamp: Date(timeIntervalSince1970: 1_800_000_000 + t))
        item.setLogs.append(set)
        try context.save()
        return set
    }

    /// The plan a relaunched app rebuilds, in a context that saw none of this.
    func coldPlan(_ s: Session) throws -> WorkoutPlan {
        let fresh = ModelContext(container)
        let workoutID = s.workout.id
        let workout = try XCTUnwrap(
            try fresh.fetch(FetchDescriptor<Workout>()).first { $0.id == workoutID })
        return try XCTUnwrap(WorkoutResumeService.rebuildPlan(for: workout, in: fresh))
    }

    func storedLayout(_ s: Session) throws -> SessionLayout? {
        let state = try ModelContext(container).fetch(FetchDescriptor<AppState>()).first
        return SessionLayout.decode(state?.sessionLayoutJSON, workoutID: s.workout.id)
    }

    func names(_ plan: WorkoutPlan) -> [String] {
        plan.blocks.flatMap { $0.exercises.map(\.name) }
    }

    func finish(_ s: Session, save: ModelContextSave.Save = ModelContextSave.live) throws {
        try WorkoutLifecycleService.finish(
            workout: s.workout, appState: s.appState, in: context, save: save,
            history: HistoryRevision(),
            finalize: {
                WorkoutFinalizer.finalize(
                    s.workout, plan: s.plan, sessionPlans: s.sessions, in: self.context)
            })
    }

    func recorded(_ s: Session) throws -> [WorkoutItemGroup] {
        let id = s.workout.id
        let w = try XCTUnwrap(
            try ModelContext(container).fetch(FetchDescriptor<Workout>()).first { $0.id == id })
        return groupItemsBySourceBlock(w.items)
    }

    /// The cold-resumed session with its frozen plans restored, as the Active
    /// Workout screen and the Routine Editor finish both do it.
    func resumed(_ s: Session) throws -> (plan: WorkoutPlan, sessions: [UUID: SessionPlan]) {
        var plan = try coldPlan(s)
        let json = try ModelContext(container).fetch(FetchDescriptor<AppState>()).first?.sessionPlansJSON
        var sessions = SessionPrescription.decode(json, validSlotIDs: Set(plan.slotIDs))
        XCTAssertFalse(SessionPrescription.freezeOrRestore(plan: &plan, sessionPlans: &sessions))
        return (plan, sessions)
    }
}
