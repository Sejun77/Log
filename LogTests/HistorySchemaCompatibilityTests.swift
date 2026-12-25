import Foundation
import SwiftData
import XCTest

@testable import Log

/// P1 — the four additive fields (`AppState.sessionLayoutJSON`,
/// `WorkoutItem.sessionOrder`, `WorkoutItem.statusRaw`, `SetLog.sequence`) and
/// their legacy fallbacks.
@MainActor
final class HistorySchemaCompatibilityTests: SwiftDataTestHarness {

    // MARK: - On-disk store (reopened across containers)

    private var storeDirectory: URL?

    override func tearDown() {
        if let storeDirectory {
            try? FileManager.default.removeItem(at: storeDirectory)
        }
        storeDirectory = nil
        super.tearDown()
    }

    private func diskStoreURL() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("P1Schema-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        storeDirectory = dir
        return dir.appendingPathComponent("test.store")
    }

    private func openDisk(_ url: URL) throws -> ModelContainer {
        try ModelContainer(
            for: MigrationRehearsalTests.productionSchema,
            configurations: ModelConfiguration(url: url))
    }

    // MARK: - Fixtures

    private func item(
        _ name: String, blockOrder: Int?, orderInBlock: Int? = nil,
        superset blockID: UUID? = nil, sessionOrder: Int? = nil
    ) -> WorkoutItem {
        let exercise = Exercise(name: name)
        context.insert(exercise)
        let item = WorkoutItem(exercise: exercise, setLogs: [])
        item.sourceBlockOrder = blockOrder
        item.sourceExerciseOrderInBlock = orderInBlock
        item.sourceBlockSlotID = blockID
        item.sourceBlockIsSuperset = blockID != nil
        item.sessionOrder = sessionOrder
        return item
    }

    private func names(_ groups: [WorkoutItemGroup]) -> [[String]] {
        groups.map { $0.items.map { $0.exerciseNameSnapshot ?? "?" } }
    }

    private func set(_ index: Int, at seconds: TimeInterval, sequence: Int? = nil) -> SetLog {
        let log = SetLog(indexInExercise: index, kind: .working, reps: 5, weight: 50)
        log.timestamp = Date(timeIntervalSince1970: seconds)
        log.sequence = sequence
        return log
    }

    // MARK: - 1) Legacy records: new fields nil

    func testRecordsCreatedTheExistingWayHaveEveryNewFieldNil() throws {
        let log = SetLog(indexInExercise: 0, kind: .working, reps: 8, weight: 60)
        let exercise = Exercise(name: "Bench Press")
        context.insert(exercise)
        let item = WorkoutItem(exercise: exercise, setLogs: [log])
        context.insert(Workout(items: [item]))
        _ = BootstrapRoot.fetchOrCreateAppState(in: context)
        try context.save()

        let fresh = ModelContext(container)
        let items = try fresh.fetch(FetchDescriptor<WorkoutItem>())
        XCTAssertEqual(items.count, 1)
        XCTAssertNil(items.first?.sessionOrder)
        XCTAssertNil(items.first?.statusRaw)
        XCTAssertNil(items.first?.status)
        XCTAssertNil(try fresh.fetch(FetchDescriptor<SetLog>()).first?.sequence)
        XCTAssertNil(try fresh.fetch(FetchDescriptor<AppState>()).first?.sessionLayoutJSON)
    }

    // MARK: - 3) Persistence and reload

    func testNewFieldsPersistAndReloadFromADiskStore() throws {
        let url = try diskStoreURL()
        var workoutID = UUID()
        do {
            let disk = try openDisk(url)
            let ctx = ModelContext(disk)
            let exercise = Exercise(name: "Squat")
            ctx.insert(exercise)
            let log = SetLog(indexInExercise: 0, kind: .working, reps: 5, weight: 100)
            log.sequence = 7
            let done = WorkoutItem(exercise: exercise, setLogs: [log])
            done.sessionOrder = 2
            done.statusRaw = WorkoutItemStatus.partial.rawValue
            let unknown = WorkoutItem(exercise: exercise, setLogs: [])
            unknown.statusRaw = "from-a-newer-build"
            let workout = Workout(items: [done, unknown])
            workoutID = workout.id
            ctx.insert(workout)
            let state = AppState()
            state.sessionLayoutJSON = "{\"blocks\":[]}"
            ctx.insert(state)
            try ctx.save()
        }

        let reopened = ModelContext(try openDisk(url))
        let workout = try XCTUnwrap(
            reopened.fetch(FetchDescriptor<Workout>()).first { $0.id == workoutID })
        let done = try XCTUnwrap(workout.items.first { $0.sessionOrder == 2 })
        XCTAssertEqual(done.status, .partial)
        XCTAssertEqual(done.setLogs.first?.sequence, 7)
        let unknown = try XCTUnwrap(workout.items.first { $0.sessionOrder == nil })
        XCTAssertEqual(unknown.statusRaw, "from-a-newer-build", "kept as stored")
        XCTAssertNil(unknown.status, "an unknown value reads as no status")
        XCTAssertEqual(
            try reopened.fetch(FetchDescriptor<AppState>()).first?.sessionLayoutJSON,
            "{\"blocks\":[]}")
    }

    // MARK: - 6) Relationships after reopening

    func testRelationshipsSurviveReopeningADiskStore() throws {
        let url = try diskStoreURL()
        do {
            let ctx = ModelContext(try openDisk(url))
            let bench = Exercise(name: "Bench Press")
            let row = Exercise(name: "Row")
            ctx.insert(bench)
            ctx.insert(row)
            let a = WorkoutItem(exercise: bench, setLogs: [
                SetLog(indexInExercise: 0, kind: .working, reps: 8, weight: 60),
                SetLog(indexInExercise: 1, kind: .working, reps: 6, weight: 70),
            ])
            a.plannedPrescriptionSnapshot = PlannedPrescriptionSnapshot(sets: 3)
            let b = WorkoutItem(exercise: row, setLogs: [
                SetLog(indexInExercise: 0, kind: .working, reps: 10, weight: 50),
            ])
            ctx.insert(Workout(items: [a, b]))
            try ctx.save()
        }

        let ctx = ModelContext(try openDisk(url))
        let workout = try XCTUnwrap(ctx.fetch(FetchDescriptor<Workout>()).first)
        XCTAssertEqual(workout.items.count, 2)
        let bench = try XCTUnwrap(workout.items.first { $0.exercise?.name == "Bench Press" })
        XCTAssertEqual(bench.setLogs.map(\.reps).sorted(), [6, 8])
        XCTAssertEqual(bench.plannedPrescriptionSnapshot?.sets, 3)
        XCTAssertEqual(bench.exercise?.workoutItems.count, 1, "inverse intact")
        XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<SetLog>()), 3)
        XCTAssertEqual(try ctx.fetchCount(FetchDescriptor<PlannedPrescriptionSnapshot>()), 1)
    }

    // MARK: - 2) / 5) History grouping

    func testLegacyItemsKeepTheSourceBlockOrder() {
        let ss = UUID()
        let items = [
            item("C", blockOrder: 2),
            item("B2", blockOrder: 1, orderInBlock: 1, superset: ss),
            item("A", blockOrder: 0),
            item("B1", blockOrder: 1, orderInBlock: 0, superset: ss),
            item("Legacy", blockOrder: nil),
        ]
        XCTAssertEqual(names(groupItemsBySourceBlock(items)),
                       [["A"], ["B1", "B2"], ["C"], ["Legacy"]])
    }

    func testSessionOrderOnEveryItemOrdersGroupsAndKeepsSupersetsWhole() {
        let ss = UUID()
        let items = [
            item("A", blockOrder: 0, sessionOrder: 3),
            item("B2", blockOrder: 1, orderInBlock: 1, superset: ss, sessionOrder: 1),
            item("B1", blockOrder: 1, orderInBlock: 0, superset: ss, sessionOrder: 0),
            item("C", blockOrder: 2, sessionOrder: 2),
        ]
        XCTAssertEqual(names(groupItemsBySourceBlock(items)), [["B1", "B2"], ["C"], ["A"]])
    }

    func testAMixOfLegacyAndSessionOrderedItemsUsesTheLegacyOrder() {
        let mixed = [
            item("C", blockOrder: 2, sessionOrder: 0),
            item("A", blockOrder: 0),
            item("B", blockOrder: 1, sessionOrder: 1),
        ]
        XCTAssertEqual(names(groupItemsBySourceBlock(mixed)), [["A"], ["B"], ["C"]])
    }

    // MARK: - 5) Chronological set order

    func testSetsWithoutSequenceFollowTheirTimestamps() {
        let logs = [set(0, at: 30), set(1, at: 10), set(2, at: 20), set(3, at: 10)]
        XCTAssertEqual(SetSequence.chronological(logs).map(\.indexInExercise), [1, 3, 2, 0])
    }

    func testSetsWithASequenceFollowItEvenAgainstTheirTimestamps() {
        let logs = [set(0, at: 10, sequence: 2), set(1, at: 20, sequence: 0),
                    set(2, at: 30, sequence: 1)]
        XCTAssertEqual(SetSequence.chronological(logs).map(\.indexInExercise), [1, 2, 0])
    }

    func testAMixOfSequencedAndLegacySetsFollowsTimestamps() {
        let logs = [set(0, at: 30, sequence: 0), set(1, at: 10), set(2, at: 20, sequence: 1)]
        XCTAssertEqual(SetSequence.chronological(logs).map(\.indexInExercise), [1, 2, 0])
    }

    // MARK: - 4) Session layout fallback

    /// Without a readable layout for this workout (nil, or anything else),
    /// resume builds the routine's own order. See `SessionLayoutTests`.
    func testResumeUsesTheRoutineLayoutWithoutAReadableSessionLayout() throws {
        func block(_ name: String, order: Int) -> RoutineBlock {
            let exercise = Exercise(name: name)
            context.insert(exercise)
            let re = RoutineExercise(exercise: exercise, order: 0, setTemplates: [])
            return RoutineBlock(isSuperset: false, order: order, exercises: [re])
        }
        let routine = Routine(
            name: "Push", blocks: [block("Second", order: 1), block("First", order: 0)])
        context.insert(routine)
        let workout = Workout(routineName: "Push", routineID: routine.id, items: [])
        context.insert(workout)
        let state = BootstrapRoot.fetchOrCreateAppState(in: context)
        try context.save()

        func order() -> [String] {
            WorkoutResumeService.rebuildPlan(for: workout, in: context)?
                .blocks.flatMap { $0.exercises.map(\.name) } ?? []
        }
        XCTAssertNil(state.sessionLayoutJSON)
        let routineLayout = order()
        XCTAssertEqual(routineLayout, ["First", "Second"])

        state.sessionLayoutJSON = "{\"order\":[\"Second\",\"First\"]}"
        try context.save()
        XCTAssertEqual(order(), routineLayout)
    }
}
