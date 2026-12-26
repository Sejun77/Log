import Foundation
import SQLite3
import SwiftData
import XCTest

@testable import Log

/// Logging a set whose save really fails: SQLite itself rejects the write, in a
/// store on disk. What stays, what a retry stores, and what the user is told.
/// `WorkoutIntegrationTests` does the same on screen.
@MainActor
final class SetSaveFailureTests: ActiveSessionTestCase {

    private var folder: URL!

    override func setUp() {
        super.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let schema = container.schema
        container = try! ModelContainer(
            for: schema, configurations: ModelConfiguration(url: storeURL))
        context.autosaveEnabled = false
    }

    override func tearDown() {
        super.tearDown()
        try? FileManager.default.removeItem(at: folder)
    }

    private var storeURL: URL { folder.appendingPathComponent("test.store") }

    private func sql(_ statement: String) throws {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        guard sqlite3_open(storeURL.path, &db) == SQLITE_OK,
            sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK
        else { throw NSError(domain: String(cString: sqlite3_errmsg(db)), code: 1) }
    }

    /// Not `RAISE`: Core Data traps on a trigger's constraint error.
    private func reject(_ event: String) throws {
        try sql("CREATE TRIGGER REJECT BEFORE \(event) ON ZSETLOG BEGIN INSERT INTO NOWHERE VALUES (1); END")
    }
    private func allow() throws { try sql("DROP TRIGGER REJECT") }

    /// What the view keeps: the slots' items and the sets still waiting.
    private var items: [UUID: WorkoutItem] = [:]
    private var pending = PendingSets()

    /// `ActiveWorkoutView.record`: the change with everything that is waiting,
    /// in one save. Returns whether it was stored.
    @discardableResult
    private func record(
        _ s: Session, _ change: SetChange?, _ ref: SetRef? = nil,
        save: ModelContextSave.Save = ModelContextSave.live
    ) throws -> Bool {
        var sets = pending
        if let change, let ref { sets.add(change, to: ref) }
        do {
            let result = try SetLogWriter.write(
                sets, to: s.workout, item: { items[$0] },
                newItem: { slotID in
                    guard
                        let planEx = s.plan.blocks.flatMap(\.exercises)
                            .first(where: { $0.routineSlotID == slotID }),
                        let exercise = try? self.context.fetch(FetchDescriptor<Exercise>())
                            .first(where: { $0.id == planEx.currentExerciseID })
                    else { return nil }
                    return {
                        let item = WorkoutItem(exercise: exercise, setLogs: [])
                        WorkoutItemSnapshotWriter.populate(
                            item, from: planEx, liveSwappedExercise: nil, in: self.context)
                        return item
                    }
                },
                in: context, save: save)
            items.merge(result.newItems) { $1 }
            pending = PendingSets()
            return true
        } catch {
            pending = sets
            return false
        }
    }

    private func ref(_ s: Session, _ name: String, _ index: Int, drop: Int? = nil) -> SetRef {
        SetRef(slotID: s.id(name), setIndex: index, dropIndex: drop)
    }

    @discardableResult
    private func log(
        _ s: Session, _ name: String, _ index: Int, reps: Int = 8, drop: Int? = nil
    ) throws -> Bool {
        try record(
            s, .log(SetValues(kind: drop == nil ? .working : .dropset, reps: reps, weight: 60)),
            ref(s, name, index, drop: drop))
    }

    private func stored(_ s: Session) throws -> [String] {
        let id = s.workout.id
        return try persisted(Workout.self).first { $0.id == id }?.items.flatMap(describe).sorted() ?? []
    }
    private func inMemory(_ s: Session) -> [String] { s.workout.items.flatMap(describe).sorted() }
    private func describe(_ item: WorkoutItem) -> [String] {
        item.setLogs.map {
            "\(item.exerciseNameSnapshot ?? "?") \($0.indexInExercise) \($0.subIndex ?? 0) \($0.reps)"
        }
    }

    /// Every row, those attached to nothing included.
    private func rowCounts() throws -> [Int] {
        [try persisted(WorkoutItem.self).count, try persisted(SetLog.self).count,
         try persisted(PlannedPrescriptionSnapshot.self).count]
    }

    // MARK: - Writing

    func testASavedSetIsOneSaveAndLeavesNothingToReport() throws {
        let s = try start()
        let save = ScriptedSave(failOn: [])
        XCTAssertTrue(try record(
            s, .log(SetValues(kind: .working, reps: 8)), ref(s, "Bench", 0), save: save.save))
        XCTAssertTrue(try record(
            s, .log(SetValues(kind: .working, reps: 7)), ref(s, "Bench", 1), save: save.save))
        XCTAssertEqual(save.calls, 2)
        XCTAssertTrue(pending.isEmpty)
        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(try stored(s), ["Bench 0 0 8", "Bench 1 0 7"])
        XCTAssertEqual(try rowCounts(), [1, 2, 1])
    }

    /// A failure leaves the workout exactly as it was, and the values waiting.
    func testAFailedSetWaitsAndTheWorkoutIsUntouched() throws {
        let s = try start()
        try log(s, "Bench", 0)
        try reject("INSERT")
        XCTAssertFalse(try log(s, "Bench", 1, reps: 7))
        XCTAssertFalse(try log(s, "Bench", 1, reps: 5, drop: 1))
        XCTAssertFalse(try log(s, "Row", 0, reps: 6))

        XCTAssertEqual(pending.refs, [
            ref(s, "Bench", 1), ref(s, "Bench", 1, drop: 1), ref(s, "Row", 0),
        ])
        XCTAssertEqual(pending.values(of: ref(s, "Bench", 1))?.reps, 7)
        let exercises = s.routine.blocks.flatMap(\.exercises).compactMap(\.exercise)
        XCTAssertFalse(context.hasChanges, "nothing is left for another save to copy")
        XCTAssertEqual(inMemory(s), ["Bench 0 0 8"])
        XCTAssertEqual(try stored(s), ["Bench 0 0 8"])
        // Reading what lists the discarded objects must not trap.
        XCTAssertEqual(
            exercises.map(\.workoutItems.count).reduce(0, +), 1)
    }

    /// However often it is tried, and with other saves in between, each set is
    /// stored once and no stray rows are left.
    func testRetriesStoreEverySetOnce() throws {
        let s = try start()
        try reject("INSERT")
        try log(s, "Bench", 0)
        try log(s, "Bench", 1, reps: 7)
        try log(s, "Row", 0, reps: 6)
        for _ in 0..<3 {
            XCTAssertFalse(try record(s, nil))
            try s.layout.persist(in: context)
        }
        try allow()
        XCTAssertTrue(try record(s, nil))
        XCTAssertTrue(pending.isEmpty)
        XCTAssertEqual(try stored(s), ["Bench 0 0 8", "Bench 1 0 7", "Row 0 0 6"])
        XCTAssertEqual(inMemory(s), try stored(s))
        XCTAssertEqual(try rowCounts(), [2, 3, 2])
        XCTAssertTrue(try record(s, nil), "nothing left to do")
        XCTAssertEqual(try rowCounts(), [2, 3, 2])
    }

    /// With nothing at all between the failures and the save that works: this
    /// is where stray rows showed up. Nor may deleting an exercise later, whether
    /// or not its set was stored, bring any back or trap.
    func testNoStrayRowsWhateverIsSavedNext() throws {
        for recovers in [true, false] {
            tearDown()
            setUp()
            items = [:]
            pending = PendingSets()
            let s = try start()
            try log(s, "Bench", 0)
            try reject("INSERT")
            try log(s, "Row", 0)
            try log(s, "Row", 1)
            try log(s, "Bench", 1)
            try allow()
            if recovers {
                XCTAssertTrue(try record(s, nil))
                XCTAssertEqual(try rowCounts(), [2, 4, 2])
            }
            let row = try XCTUnwrap(
                s.routine.blocks.flatMap(\.exercises).compactMap(\.exercise).first { $0.name == "Row" })
            row.notes = "edited"
            try context.save()
            context.delete(row)
            try context.save()
            XCTAssertEqual(try rowCounts(), recovers ? [2, 4, 2] : [1, 1, 1], "recovers: \(recovers)")
            XCTAssertEqual(inMemory(s).count, recovers ? 4 : 1)
        }
    }

    /// The next set that saves takes the waiting ones along. A correction wins,
    /// and the time is the one it was logged at.
    func testTheNextSetRecoversEarlierOnesInTheirOrder() throws {
        let s = try start()
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        try reject("INSERT")
        try record(s, .log(SetValues(kind: .working, reps: 8, timestamp: t)), ref(s, "Bench", 0))
        try record(
            s, .log(SetValues(kind: .working, reps: 12, timestamp: t.addingTimeInterval(5))),
            ref(s, "Bench", 0))
        try allow()
        XCTAssertTrue(try log(s, "Bench", 1))
        XCTAssertEqual(try stored(s), ["Bench 0 0 12", "Bench 1 0 8"])
        XCTAssertEqual(try rowCounts(), [1, 2, 1])
        let first = try persisted(SetLog.self).first { $0.indexInExercise == 0 }
        XCTAssertEqual(first?.timestamp, t.addingTimeInterval(5))
    }

    /// Changing a stored set: a failure keeps the old values everywhere.
    func testAFailedCorrectionKeepsTheStoredSet() throws {
        let s = try start()
        let cardio = CardioMetrics(distanceMeters: 1000, distanceUnit: .kilometers)
        try record(
            s, .log(SetValues(kind: .working, durationSeconds: 60, cardio: cardio)), ref(s, "Bench", 0))
        try reject("UPDATE")
        XCTAssertFalse(try record(
            s, .log(SetValues(kind: .working, durationSeconds: 90, cardio: CardioMetrics())),
            ref(s, "Bench", 0)))
        let log = try XCTUnwrap(items[s.id("Bench")]?.setLogs.first)
        XCTAssertEqual(log.durationSeconds, 60)
        XCTAssertEqual(log.cardioMetrics, cardio)
        try allow()
        XCTAssertTrue(try record(s, nil))
        XCTAssertEqual(try persisted(SetLog.self).map(\.durationSeconds), [90])
        XCTAssertEqual(try persisted(SetLog.self).first?.cardioMetrics, CardioMetrics())
    }

    // MARK: - Undo

    /// Every record and what it is attached to, by the store itself.
    private func disconnected() throws -> [String] {
        var db: OpaquePointer?
        defer { sqlite3_close(db) }
        sqlite3_open(storeURL.path, &db)
        var found: [String] = []
        for (name, query) in [
            ("item", "SELECT Z_PK FROM ZWORKOUTITEM WHERE Z14ITEMS IS NULL"),
            ("set", "SELECT Z_PK FROM ZSETLOG WHERE Z15SETLOGS IS NULL OR Z15SETLOGS NOT IN (SELECT Z_PK FROM ZWORKOUTITEM)"),
            ("plan", "SELECT Z_PK FROM ZPLANNEDPRESCRIPTIONSNAPSHOT WHERE Z_PK NOT IN (SELECT ZPLANNEDPRESCRIPTIONSNAPSHOT FROM ZWORKOUTITEM WHERE ZPLANNEDPRESCRIPTIONSNAPSHOT IS NOT NULL)"),
        ] {
            var statement: OpaquePointer?
            defer { sqlite3_finalize(statement) }
            guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK else {
                throw NSError(domain: String(cString: sqlite3_errmsg(db)), code: 1)
            }
            while sqlite3_step(statement) == SQLITE_ROW {
                found.append("\(name) \(sqlite3_column_int64(statement, 0))")
            }
        }
        return found
    }

    /// An older finished workout with the same exercises, which nothing here
    /// may touch.
    private func olderWorkout(_ s: Session) throws -> () throws -> [String] {
        let bench = try XCTUnwrap(s.routine.blocks.first?.exercises.first?.exercise)
        let item = WorkoutItem(exercise: bench, setLogs: (0..<3).map {
            SetLog(indexInExercise: $0, reps: 20 + $0, weight: 40)
        })
        item.exerciseNameSnapshot = "Bench"
        // The same slot, as when the routine was done before.
        item.routineSlotID = s.id("Bench")
        let older = Workout(routineName: "Older", items: [item])
        older.completedAt = Date(timeIntervalSince1970: 1_700_000_000)
        context.insert(older)
        try context.save()
        let id = older.id
        return { [self] in
            try persisted(Workout.self).first { $0.id == id }?.items.flatMap(describe).sorted() ?? []
        }
    }

    func testUndoDeletesTheRecordOfASetADropOrAWarmUp() throws {
        let s = try start()
        let older = try olderWorkout(s)
        let before = try older()
        XCTAssertEqual(before.count, 3)
        try record(s, .log(SetValues(kind: .warmup, reps: 5)), ref(s, "Bench", -1))
        for i in 0..<3 { try log(s, "Bench", i) }
        for drop in 1...2 { try log(s, "Bench", 2, reps: 5, drop: drop) }
        try log(s, "Row", 0)
        let save = ScriptedSave(failOn: [])

        func undo(_ ref: SetRef, leaves expected: [String]) throws {
            XCTAssertTrue(try record(s, .remove, ref, save: save.save))
            XCTAssertEqual(try stored(s), expected)
            XCTAssertEqual(inMemory(s), expected)
            XCTAssertEqual(try persisted(SetLog.self).count, expected.count + before.count)
            XCTAssertEqual(try disconnected(), [])
        }
        try undo(ref(s, "Bench", -1), leaves: [
            "Bench 0 0 8", "Bench 1 0 8", "Bench 2 0 8", "Bench 2 1 5", "Bench 2 2 5", "Row 0 0 8"])
        try undo(ref(s, "Bench", 2, drop: 2), leaves: [
            "Bench 0 0 8", "Bench 1 0 8", "Bench 2 0 8", "Bench 2 1 5", "Row 0 0 8"])
        // A parent takes its drop along.
        try undo(ref(s, "Bench", 2), leaves: ["Bench 0 0 8", "Bench 1 0 8", "Row 0 0 8"])
        // Not the last one: the others keep their numbers.
        try undo(ref(s, "Bench", 0), leaves: ["Bench 1 0 8", "Row 0 0 8"])
        XCTAssertEqual(save.calls, 4, "one save each")
        XCTAssertEqual(try older(), before)
    }

    /// The set stays, in memory and in the store, until it can be deleted; then
    /// it goes once.
    func testAFailedUndoKeepsTheSetUntilARetryWorks() throws {
        let s = try start()
        let older = try olderWorkout(s)
        let before = try older()
        try log(s, "Bench", 0)
        try log(s, "Bench", 1, reps: 7)
        try log(s, "Bench", 1, reps: 5, drop: 1)
        let all = try stored(s)
        try reject("DELETE")
        XCTAssertFalse(try record(s, .remove, ref(s, "Bench", 1)))
        for _ in 0..<3 {
            XCTAssertFalse(try record(s, nil))
            XCTAssertFalse(context.hasChanges)
            XCTAssertEqual(inMemory(s), all, "readable and unchanged")
            XCTAssertEqual(try stored(s), all)
            try s.layout.persist(in: context)
        }
        XCTAssertEqual(pending.refs, [ref(s, "Bench", 1)])
        try allow()
        XCTAssertTrue(try record(s, nil))
        XCTAssertEqual(try stored(s), ["Bench 0 0 8"])
        XCTAssertEqual(try persisted(SetLog.self).count, 1 + before.count)
        XCTAssertEqual(try disconnected(), [])
        XCTAssertEqual(try older(), before)
    }

    /// A set undone and logged again while nothing can be saved is one set, with
    /// the new values.
    func testUndoAndLogAgainWhileSavingFails() throws {
        let s = try start()
        try log(s, "Bench", 0)
        try reject("DELETE")
        XCTAssertFalse(try record(s, .remove, ref(s, "Bench", 0)))
        // An update, which this store still accepts.
        XCTAssertTrue(try log(s, "Bench", 0, reps: 11))
        XCTAssertTrue(pending.isEmpty)
        XCTAssertEqual(try stored(s), ["Bench 0 0 11"])
        try allow()
        XCTAssertTrue(try record(s, .remove, ref(s, "Bench", 0)))
        XCTAssertTrue(try log(s, "Bench", 0, reps: 12))
        XCTAssertEqual(try stored(s), ["Bench 0 0 12"])
        XCTAssertEqual(try persisted(SetLog.self).count, 1)
        XCTAssertEqual(try disconnected(), [])
    }

    /// After a relaunch the context has loaded none of it, where a rollback of
    /// deletions traps most easily.
    func testUndoInAContextThatLoadedNothing() throws {
        let s = try start()
        for i in 0..<2 { try log(s, "Bench", i) }
        let fresh = ModelContext(container)
        fresh.autosaveEnabled = false
        let id = s.workout.id
        let workout = try XCTUnwrap(
            try fresh.fetch(FetchDescriptor<Workout>(predicate: #Predicate { $0.id == id })).first)
        let item = try XCTUnwrap(workout.items.first)
        var sets = PendingSets()
        sets.add(.remove, to: ref(s, "Bench", 1))
        func undo() throws {
            _ = try SetLogWriter.write(
                sets, to: workout, item: { _ in item }, newItem: { _ in nil }, in: fresh)
        }
        try reject("DELETE")
        for _ in 0..<2 {
            XCTAssertThrowsError(try undo())
            XCTAssertEqual(item.setLogs.map(\.reps), [8, 8])
        }
        try allow()
        try undo()
        XCTAssertEqual(item.setLogs.map(\.indexInExercise), [0])
        XCTAssertEqual(try stored(s), ["Bench 0 0 8"])
        XCTAssertEqual(try disconnected(), [])
    }

    func testUndoThenFinishOrDiscardLeavesAWholeStore() throws {
        for finishes in [true, false] {
            tearDown()
            setUp()
            items = [:]
            let s = try start()
            let older = try olderWorkout(s)
            let before = try older()
            for i in 0..<3 { try log(s, "Bench", i) }
            try log(s, "Row", 0)
            try record(s, .remove, ref(s, "Bench", 2))
            try record(s, .remove, ref(s, "Row", 0))
            try s.layout.persist(in: context)
            if finishes {
                try finish(s)
                let statuses = try recorded(s).flatMap(\.items).map(\.status)
                XCTAssertEqual(statuses.first, .partial)
                XCTAssertEqual(statuses.filter { $0 == .skipped }.count, 4)
                XCTAssertEqual(try stored(s), ["Bench 0 0 8", "Bench 1 0 8"])
            } else {
                try WorkoutLifecycleService.discard(
                    workout: s.workout, appState: s.appState, in: context, history: HistoryRevision())
                XCTAssertEqual(try rowCounts(), [1, 3, 0], "only the older workout")
            }
            XCTAssertEqual(try disconnected(), [])
            XCTAssertEqual(try older(), before)
        }
    }

    // MARK: - Switching

    /// What `swapExercise` does to the records: the old entry goes with its sets
    /// and plan, a superset partner's sets that no longer fit go, a new entry
    /// comes.
    private func switchBench(_ s: Session) throws {
        let old = try XCTUnwrap(items[s.id("Bench")])
        SetLogWriter.delete(old, from: s.workout, in: context)
        let partner = try XCTUnwrap(items[s.id("Row")])
        SetLogWriter.delete(from: partner, in: context) { $0.indexInExercise == 1 }
        let dip = try XCTUnwrap(try context.fetch(FetchDescriptor<Exercise>()).first { $0.name == "Plank" })
        let new = WorkoutItem(exercise: dip, setLogs: [])
        new.exerciseNameSnapshot = "Plank"
        new.routineSlotID = s.id("Bench")
        s.workout.items.append(new)
        items[s.id("Bench")] = new
    }

    func testSwitchingDeletesTheOldEntryWithItsSetsAndPlan() throws {
        let s = try start()
        let older = try olderWorkout(s)
        let before = try older()
        for i in 0..<2 { try log(s, "Bench", i) }
        try log(s, "Bench", 1, drop: 1)
        for i in 0..<2 { try log(s, "Row", i) }
        XCTAssertEqual(try rowCounts(), [3, 8, 2])
        try switchBench(s)
        try context.save()
        XCTAssertEqual(try stored(s), ["Row 0 0 8"])
        XCTAssertEqual(try rowCounts(), [3, 4, 1])
        XCTAssertEqual(try disconnected(), [])
        XCTAssertEqual(try older(), before)
        XCTAssertTrue(try log(s, "Bench", 0, reps: 3))
        XCTAssertEqual(try stored(s), ["Plank 0 0 3", "Row 0 0 8"])
    }

    /// A switch that can't be saved deletes nothing yet; a later save does.
    func testASwitchThatFailsToSave() throws {
        let s = try start()
        for i in 0..<2 { try log(s, "Bench", i); try log(s, "Row", i) }
        let all = try stored(s)
        try reject("DELETE")
        try switchBench(s)
        for _ in 0..<2 { XCTAssertThrowsError(try context.save()) }
        XCTAssertEqual(try stored(s), all)
        try allow()
        try context.save()
        XCTAssertEqual(try stored(s), ["Row 0 0 8"])
        XCTAssertEqual(try persisted(SetLog.self).count, 1)
        // Known: SwiftData also writes the new entry once per failed attempt,
        // empty and attached to nothing. No set or plan is left behind.
        XCTAssertTrue(try disconnected().allSatisfy { $0.hasPrefix("item") })
    }

    /// Undoing a set that never reached the store: nothing is left to save.
    func testUndoingAWaitingSetForgetsIt() throws {
        let s = try start()
        try reject("INSERT")
        try log(s, "Bench", 0)
        try log(s, "Bench", 0, reps: 5, drop: 1)
        XCTAssertTrue(try record(s, .remove, ref(s, "Bench", 0)), "needs no save")
        XCTAssertTrue(pending.isEmpty)
        try allow()
        XCTAssertTrue(try record(s, nil))
        XCTAssertEqual(try rowCounts(), [0, 0, 0])
    }

    func testSwitchingAnExerciseForgetsOnlyItsWaitingSets() throws {
        let s = try start()
        try reject("INSERT")
        for i in 0..<2 { try log(s, "Bench", i) }
        try log(s, "Bench", 1, drop: 1)
        try log(s, "Row", 0)
        pending.forget(slotID: s.id("Bench"), setIndex: 1)
        XCTAssertEqual(pending.refs, [ref(s, "Bench", 0), ref(s, "Row", 0)])
        pending.forget(slotID: s.id("Bench"))
        XCTAssertEqual(pending.refs, [ref(s, "Row", 0)])
    }

    /// With the exercise gone there is nothing to record, and that is said.
    func testASetWithoutAnExerciseIsReportedAsUnrecordable() throws {
        let s = try start()
        let nowhere = SetRef(slotID: UUID(), setIndex: 0)
        var sets = PendingSets()
        sets.add(.log(SetValues(kind: .working, reps: 8)), to: nowhere)
        let result = try SetLogWriter.write(
            sets, to: s.workout, item: { _ in nil }, newItem: { _ in nil }, in: context)
        XCTAssertEqual(result.unrecordable, [nowhere])
        XCTAssertEqual(try rowCounts(), [0, 0, 0])
    }

    /// Something else is unsaved too: that isn't thrown away with the set.
    func testAnotherPendingEditSurvivesAFailedSet() throws {
        let s = try start()
        try log(s, "Bench", 0)
        s.workout.notes = "typed"
        XCTAssertFalse(try record(
            s, .log(SetValues(kind: .working, reps: 8)), ref(s, "Bench", 1),
            save: ScriptedSave(failOn: [1]).save))
        XCTAssertEqual(s.workout.notes, "typed")
        XCTAssertFalse(try record(s, nil, save: ScriptedSave(failOn: [2]).save))
        XCTAssertTrue(try record(s, nil))
        XCTAssertEqual(try persisted(Workout.self).first?.notes, "typed")
        XCTAssertEqual(try stored(s), ["Bench 0 0 8", "Bench 1 0 8"])
    }

    // MARK: - Leaving

    /// The exits are refused while a set waits; once stored, the record has it.
    func testNoExitLeavesAWaitingSetBehind() throws {
        let s = try start()
        try log(s, "Squat", 0)
        try reject("INSERT")
        try log(s, "Bench", 0)
        var state = SessionPlanSaveState()
        state.pendingSets = pending
        XCTAssertEqual(state.saveAndExitBlocker, .saveAndExit)
        try allow()
        XCTAssertTrue(try record(s, nil))
        state.pendingSets = pending
        XCTAssertNil(state.saveAndExitBlocker)
        try finish(s)
        XCTAssertEqual(try stored(s), ["Bench 0 0 8", "Squat 0 0 8"])
        XCTAssertEqual(
            try recorded(s).flatMap(\.items).map(\.status),
            [.partial, .skipped, .skipped, .partial, .skipped])
    }

    // MARK: - Messages

    func testTheBannerNamesSetsAndWhatElseIsUnsaved() throws {
        let s = try start()
        var state = SessionPlanSaveState()
        state.pendingSets.add(.remove, to: ref(s, "Bench", 0))
        XCTAssertTrue(state.isUnsaved)
        XCTAssertEqual(state.bannerTitle, "Logged sets not saved")
        s.layout.persist(in: context, state: &state, save: failingSave)
        XCTAssertEqual(state.bannerTitle, "Logged sets and other changes not saved")
        state.pendingSets = PendingSets()
        XCTAssertEqual(state.bannerTitle, "Exercise list changes not saved")
        let path = try XCTUnwrap(Bundle.main.path(forResource: "ko", ofType: "lproj"))
        let ko = try XCTUnwrap(Bundle(path: path))
        for key in ["Logged sets not saved", "Logged sets and other changes not saved", "Not saved"] {
            XCTAssertNotEqual(ko.localizedString(forKey: key, value: key, table: nil), key)
        }
    }

    func testAnUnsavedSetDoesNotFeelLikeASuccess() {
        XCTAssertEqual(HapticPolicy.setLogCue(logged: true, didRecord: true), .setLogged)
        XCTAssertEqual(HapticPolicy.setLogCue(logged: true, didRecord: true, saved: false), .actionRejected)
        XCTAssertNil(HapticPolicy.setLogCue(logged: true, didRecord: false, saved: false))
    }
}
