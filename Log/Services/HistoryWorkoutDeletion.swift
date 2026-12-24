import Foundation
import SwiftData

/// The History and All Workouts delete action, shared so both screens behave
/// identically. The work is `WorkoutLifecycleService.deleteFromHistory`; this
/// maps its result to what the screen shows.
@MainActor
enum HistoryWorkoutDeletion {
    enum Outcome: Equatable {
        /// Saved. The workout and its sets are gone.
        case deleted
        /// The workout is the active session; nothing changed.
        case blockedActive
        /// The save failed and was rolled back; the workout is unchanged.
        case failed
    }

    static func delete(
        _ workout: Workout,
        activeWorkoutID: UUID?,
        in ctx: ModelContext,
        save: ModelContextSave.Save = ModelContextSave.live,
        history: HistoryRevision = .shared
    ) -> Outcome {
        do {
            try WorkoutLifecycleService.deleteFromHistory(
                workout, activeWorkoutID: activeWorkoutID, in: ctx,
                save: save, history: history)
            return .deleted
        } catch WorkoutLifecycleService.DeleteError.workoutIsActive {
            return .blockedActive
        } catch {
            print("[History] delete workout failed:", error)
            return .failed
        }
    }
}
