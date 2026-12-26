import SwiftData
import XCTest

@testable import Log

/// P7: the counts shown before finishing with work left, and the steps from
/// Finish to the finish itself. Session: Bench 3 · Superset [Row 3, Curl 2] ·
/// Squat 3 · Plank 3.
@MainActor
final class UnfinishedWorkoutTests: ActiveSessionTestCase {

    private typealias Unfinished = WorkoutFinalizer.Unfinished

    private func unfinished(_ s: Session) -> Unfinished {
        WorkoutFinalizer.unfinished(
            in: s.workout, plan: s.plan, sessionPlans: s.sessions, ctx: context)
    }

    private func logAll(_ s: Session, _ names: String...) throws {
        for name in names {
            for i in 0..<(name == "Curl" ? 2 : 3) { try log(s, name, index: i, at: Double(i)) }
        }
    }

    /// A warm-up (negative index) or drop row.
    private func logExtra(_ s: Session, _ name: String, index: Int, kind: SetKind, sub: Int? = nil) throws {
        let set = try log(s, name, index: index, at: 50)
        set.kind = kind
        set.subIndex = sub
        try context.save()
    }

    /// The shown counts, after checking that Finish records the same ones.
    private func countsMatchingHistory(
        _ s: Session, file: StaticString = #filePath, line: UInt = #line
    ) throws -> Unfinished {
        let shown = unfinished(s)
        try finish(s)
        let statuses = try recorded(s).flatMap(\.items).map(\.status)
        XCTAssertEqual(statuses.count, s.plan.slotIDs.count, file: file, line: line)
        XCTAssertEqual(
            shown,
            Unfinished(
                partial: statuses.count { $0 == .partial },
                skipped: statuses.count { $0 == .skipped }),
            "History disagrees", file: file, line: line)
        return shown
    }

    // MARK: - Counts

    func testACompletedWorkoutHasNothingUnfinished() throws {
        let s = try start()
        try logAll(s, "Bench", "Row", "Curl", "Squat", "Plank")
        XCTAssertTrue(try countsMatchingHistory(s).isEmpty)
    }

    func testNothingLoggedIsAllSkipped() throws {
        XCTAssertEqual(try countsMatchingHistory(try start()), Unfinished(skipped: 5))
    }

    func testCompletedPartialAndSkippedExercisesAreCountedSeparately() throws {
        let s = try start()
        try logAll(s, "Bench")
        try log(s, "Squat", index: 0, at: 1)
        try log(s, "Plank", index: 2, at: 2)
        XCTAssertEqual(try countsMatchingHistory(s), Unfinished(partial: 2, skipped: 2))
    }

    /// Only logged sets decide, as in History.
    func testAnExplicitSkipIsJudgedByItsLoggedSets() throws {
        var s = try start()
        try logAll(s, "Bench", "Row", "Curl")
        try log(s, "Squat", index: 0, at: 1)
        s.skipped = [s.id("Bench"), s.id("Squat"), s.id("Plank")]
        try s.layout.persist(in: context)
        XCTAssertEqual(try countsMatchingHistory(s), Unfinished(partial: 1, skipped: 1))
        XCTAssertEqual(s.workout.items.flatMap(\.setLogs).count, 9, "no logged set is lost")
    }

    func testWarmUpsAloneArePartial() throws {
        let s = try start()
        try logAll(s, "Row", "Curl", "Squat", "Plank")
        for i in 1...3 { try logExtra(s, "Bench", index: -i, kind: .warmup) }
        XCTAssertEqual(try countsMatchingHistory(s), Unfinished(partial: 1))
    }

    /// Drops never stand in for a working set, and missing ones don't matter.
    func testDropsDoNotCountAsWorkingSets() throws {
        let s = try start()
        try logAll(s, "Row", "Curl", "Squat", "Plank")
        try log(s, "Bench", index: 0, at: 1)
        try log(s, "Bench", index: 1, at: 2)
        for drop in 1...2 { try logExtra(s, "Bench", index: 1, kind: .dropset, sub: drop) }
        XCTAssertEqual(unfinished(s), Unfinished(partial: 1))
        try log(s, "Bench", index: 2, at: 3)
        XCTAssertTrue(try countsMatchingHistory(s).isEmpty)
    }

    func testSupersetMembersCountOneByOne() throws {
        let s = try start()
        try logAll(s, "Bench", "Curl", "Squat", "Plank")
        XCTAssertEqual(unfinished(s), Unfinished(skipped: 1))
        try log(s, "Row", index: 0, at: 9)
        XCTAssertEqual(try countsMatchingHistory(s), Unfinished(partial: 1))
    }

    /// The set count edited during the session is the one that counts.
    func testAnEditedSetCountIsUsed() throws {
        var s = try start()
        try logAll(s, "Bench", "Row", "Curl", "Squat", "Plank")
        s.sessions[s.id("Bench")]?.sets = 4
        XCTAssertEqual(try countsMatchingHistory(s), Unfinished(partial: 1))
    }

    func testUndoingTheOnlySetMakesItSkippedAgain() throws {
        let s = try start()
        try logAll(s, "Row", "Curl", "Squat", "Plank")
        try log(s, "Bench", index: 0, at: 1)
        s.workout.items.first { $0.routineSlotID == s.id("Bench") }?.setLogs.removeAll()
        XCTAssertEqual(try countsMatchingHistory(s), Unfinished(skipped: 1))
    }

    /// History can't record it, so it isn't announced as skipped.
    func testAnUnloggedExerciseDeletedFromTheLibraryIsLeftOut() throws {
        let s = try start()
        let plank = try XCTUnwrap(
            try context.fetch(FetchDescriptor<Exercise>()).first { $0.name == "Plank" })
        context.delete(plank)
        try context.save()
        XCTAssertEqual(unfinished(s), Unfinished(skipped: 4))
        try finish(s)
        XCTAssertEqual(try recorded(s).flatMap(\.items).count, 4)
    }

    // MARK: - Return to Workout, failure and retry

    /// Asking changes nothing, in memory or in the store.
    func testCountingWritesNothing() throws {
        var s = try start()
        try log(s, "Squat", index: 0, at: 1)
        s.current = s.id("Curl")
        s.skipped = [s.id("Bench")]
        try s.layout.persist(in: context)
        let layout = s.appState.sessionLayoutJSON
        let plans = s.appState.sessionPlansJSON

        for _ in 0..<2 { XCTAssertEqual(unfinished(s), Unfinished(partial: 1, skipped: 4)) }

        XCTAssertFalse(context.hasChanges)
        XCTAssertEqual(s.workout.items.count, 1, "no item is created early")
        XCTAssertNil(s.workout.items.first?.statusRaw)
        XCTAssertNil(s.workout.completedAt)
        XCTAssertEqual(s.appState.workoutState, .active)
        XCTAssertEqual(s.appState.sessionLayoutJSON, layout)
        XCTAssertEqual(s.appState.sessionPlansJSON, plans)
    }

    func testAFailedFinishKeepsTheCountsAndCanBeRetried() throws {
        let s = try start()
        try log(s, "Squat", index: 0, at: 1)
        XCTAssertThrowsError(try finish(s, save: failingSave))
        XCTAssertEqual(s.appState.workoutState, .active)
        XCTAssertNil(s.workout.completedAt)
        XCTAssertEqual(try countsMatchingHistory(s), Unfinished(partial: 1, skipped: 4))
        XCTAssertNotNil(s.workout.completedAt)
    }

    // MARK: - Steps

    func testWithoutUnfinishedWorkTheStepsAreAsBefore() {
        XCTAssertEqual(
            nextFinishStep(hasUnfinished: false, hasRoutineChanges: false, finishAnyway: false), .confirm)
        XCTAssertEqual(
            nextFinishStep(hasUnfinished: false, hasRoutineChanges: true, finishAnyway: false),
            .chooseRoutineChanges)
    }

    func testUnfinishedWorkIsConfirmedFirst() {
        for changes in [false, true] {
            XCTAssertEqual(
                nextFinishStep(hasUnfinished: true, hasRoutineChanges: changes, finishAnyway: false),
                .confirmUnfinished)
        }
    }

    /// The routine is still only written by a choice in the sheet.
    func testFinishAnywayLeadsToTheRoutineChangesSheetElseFinishes() {
        XCTAssertEqual(
            nextFinishStep(hasUnfinished: true, hasRoutineChanges: true, finishAnyway: true),
            .chooseRoutineChanges)
        XCTAssertEqual(
            nextFinishStep(hasUnfinished: true, hasRoutineChanges: false, finishAnyway: true), .finish)
    }

    // MARK: - Strings

    func testTheAlertIsTranslated() throws {
        let path = try XCTUnwrap(Bundle(for: Exercise.self).path(forResource: "ko", ofType: "lproj"))
        let ko = try XCTUnwrap(Bundle(path: path))
        for key in ["Some exercises are unfinished", "Return to Workout", "Finish Anyway"] {
            XCTAssertNotEqual(ko.localizedString(forKey: key, value: key, table: nil), key)
        }
        let format = ko.localizedString(
            forKey: "Partially completed: %lld\nSkipped: %lld", value: nil, table: nil)
        XCTAssertEqual(String(format: format, 2, 1), "일부 완료: 2\n건너뜀: 1")
    }
}
