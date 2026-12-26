import SwiftUI

/// Why an Active Workout exit could not complete as asked, shown as an alert.
///
/// The three lifecycle failures mean the required save failed and was rolled
/// back (Save & Exit keeps its pending input instead): the user stays in the
/// workout and can try again. `routineChangesNotSaved` is different and kept
/// separate on purpose: the workout **was** finished and saved, but the routine
/// no longer had what the selected changes apply to (a failed save fails the
/// whole finish instead, P8). Acknowledging the alert completes the normal
/// finish exit.
enum WorkoutExitFailure: Equatable {
    case saveAndExit
    case discard
    case finish
    case routineChangesNotSaved(FinishRequest)
    /// P2.1 — Save & Exit with session plan changes that can't be encoded.
    /// The user chooses: stay, or leave with the last saved plans.
    case sessionPlansNotSaved

    /// What follows a successful finish: nil when everything requested was
    /// saved, otherwise the routine-changes alert.
    static func afterFinish(
        _ request: FinishRequest, routineChangesSaved: Bool
    ) -> WorkoutExitFailure? {
        guard !request.selectedChanges.isEmpty, !routineChangesSaved
        else { return nil }
        return .routineChangesNotSaved(request)
    }

    /// The finish exit to complete when the alert is acknowledged, or nil to
    /// stay in the workout.
    var finishOnAcknowledge: FinishRequest? {
        if case .routineChangesNotSaved(let request) = self { return request }
        return nil
    }

    var title: LocalizedStringKey {
        switch self {
        case .saveAndExit: return "Couldn’t Save Workout"
        case .discard: return "Couldn’t Discard Workout"
        case .finish: return "Couldn’t Finish Workout"
        case .routineChangesNotSaved: return "Routine Not Updated"
        case .sessionPlansNotSaved: return "Plan Changes Not Saved"
        }
    }

    var message: LocalizedStringKey {
        switch self {
        case .saveAndExit:
            return "Your latest changes couldn’t be saved. You’re still in the workout, so you can try again."
        case .discard:
            return "The workout wasn’t deleted. You’re still in the workout, so you can try again."
        case .finish:
            return "The workout wasn’t saved to History. You’re still in the workout with your logged sets, so you can try again."
        case .routineChangesNotSaved:
            return "Your workout was saved to History, but the routine changes couldn’t be saved. The routine is unchanged."
        case .sessionPlansNotSaved:
            return "Your changes to this workout’s plan couldn’t be saved. If you exit, the workout resumes with the plan as it was last saved. Your logged sets are not affected."
        }
    }

    /// For the console line, never shown.
    var operation: String {
        switch self {
        case .saveAndExit: return "saveAndExit"
        case .discard: return "discard"
        case .finish: return "finish"
        case .routineChangesNotSaved: return "routineChanges"
        case .sessionPlansNotSaved: return "sessionPlans"
        }
    }
}
