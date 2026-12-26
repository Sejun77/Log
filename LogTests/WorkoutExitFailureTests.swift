import SwiftData
import XCTest

@testable import Log

/// The alert decisions behind Active Workout exits: lifecycle failures keep
/// the user in the workout; a routine-changes failure is reported separately,
/// after a finish that did save, and leaves on acknowledge.
@MainActor
final class WorkoutExitFailureTests: SwiftDataTestHarness {

    /// A pending change needs a real slot identity.
    private var change: RoutineTemplateUpdate.PendingChange {
        let exercise = Exercise(name: "Bench Press")
        context.insert(exercise)
        let slot = RoutineExercise(
            exercise: exercise, order: 0, setTemplates: [])
        context.insert(slot)
        try? context.save()
        return RoutineTemplateUpdate.PendingChange(
            kind: .replacement, routineExerciseID: slot.persistentModelID)
    }

    func testNoAlertAfterAFinishThatSavedEverythingRequested() {
        XCTAssertNil(WorkoutExitFailure.afterFinish(
            .finishOnly, skipped: [], savedAny: false))
        let change = change
        XCTAssertNil(WorkoutExitFailure.afterFinish(
            .saveSelected(.init(changes: [change])), skipped: [], savedAny: true))
    }

    func testRoutineChangesFailureAfterASavedFinishIsReportedSeparately() {
        let change = change
        let request = FinishRequest.saveSelected(.init(changes: [change]))
        let failure = WorkoutExitFailure.afterFinish(
            request, skipped: ["A"], savedAny: false)

        XCTAssertEqual(failure, .routineChangesNotSaved(request))
        XCTAssertNotEqual(failure, .finish)
        XCTAssertEqual(failure?.finishOnAcknowledge, request,
                       "the workout is finished: acknowledging leaves")
    }

    func testAPartlySavedRoutineNamesWhatWasSkipped() {
        let request = FinishRequest.saveSelected(.init(changes: [change], exerciseOrder: true))
        let failure = WorkoutExitFailure.afterFinish(
            request, skipped: ["Exercise Order"], savedAny: true)
        XCTAssertEqual(failure, .routineChangesSkipped(request, ["Exercise Order"]))
        XCTAssertEqual(failure?.finishOnAcknowledge, request)
    }

    func testLifecycleFailuresStayInTheWorkout() {
        for failure in [WorkoutExitFailure.finish, .saveAndExit, .discard] {
            XCTAssertNil(failure.finishOnAcknowledge, "\(failure)")
        }
    }
}
