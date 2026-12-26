import Foundation
import SwiftData

/// Phase 7.7 / 8-B — pure SwiftData + AppState lifecycle mutations for the
/// active workout's three terminal paths: **Save & Exit** (resumable),
/// **Finish** (terminal — mark complete), and **Discard** (terminal — delete).
///
/// Extracted from `ActiveWorkoutView` so these mutations are unit-testable
/// without instantiating a SwiftUI view, a `RestTimer`, an `ActiveWorkoutGuard`
/// singleton, or any UserDefaults / UNUserNotificationCenter / ActivityKit
/// surface.
///
/// The service deliberately does **NOT**:
///   • call `dismiss()` or touch SwiftUI view state
///   • stop or persist `RestTimer` state
///   • end ActivityKit Live Activities
///   • clear in-memory `ActiveWorkoutGuard` locks / caches
///   • clear `DropWeightDraftStore` / `ParentDraftStore` UserDefaults
///
/// Those side effects stay in `ActiveWorkoutView.unlockAndDismiss()` where
/// they belong — they're view-instance-owned (`@StateObject` / `@Environment`)
/// or in-memory singleton state that is meaningless outside the view session.
@MainActor
enum WorkoutLifecycleService {

    // MARK: - Save & Exit (resumable)

    /// Persists any in-flight writes (e.g. workout-notes edits typed in the
    /// End dialog area). Leaves `AppState.workoutState == .active` and every
    /// `active*` field set so the workout remains resumable via both the
    /// in-memory `ActiveWorkoutGuard` banner and the cold-restart
    /// `RootTabView.checkForActiveSession` → `WorkoutResumeService` flow.
    ///
    /// Throws when the save fails. Nothing is rolled back: the pending changes
    /// are the user's own input, kept in memory for a retry (or autosave).
    static func saveAndExit(
        in ctx: ModelContext,
        save: ModelContextSave.Save = ModelContextSave.live
    ) throws {
        try save(ctx)
    }

    // MARK: - Finish (terminal — mark complete)

    /// Marks `workout` as completed (`completedAt = now`) and clears every
    /// `AppState.active*` field plus `workoutState = .idle`, in one save.
    /// Returns the timestamp written, or nil when `workout` is nil.
    ///
    /// When `workout` is nil, the AppState is still cleared so a dangling
    /// resume gate cannot survive a partially-broken finish path.
    ///
    /// Throws when the save fails, after rolling back this call's mutations
    /// (see `ModelContextSave.atomically`): the workout is still incomplete and
    /// still active, in memory and on disk, so the caller can stay in it.
    /// `history` moves forward only after the save succeeded.
    ///
    /// P3: `finalize` writes the History record (`WorkoutFinalizer.finalize`:
    /// final prescriptions, every exercise's item and status, exercise order,
    /// set sequence). It runs inside the same save, so a failed Finish rolls
    /// it back with the completion and nothing of it is left half-written.
    ///
    /// P8: `routineUpdate` writes the routine changes chosen at Finish in that
    /// same save. Either the workout is finished, recorded and the routine
    /// updated, or none of it happened and a retry starts from the same state.
    @discardableResult
    static func finish(
        workout: Workout?,
        appState: AppState?,
        in ctx: ModelContext,
        now: Date = Date(),
        save: ModelContextSave.Save = ModelContextSave.live,
        history: HistoryRevision = .shared,
        routineUpdate: RoutineTemplateUpdate.Prepared? = nil,
        finalize: (() -> Void)? = nil
    ) throws -> Date? {
        // Finalizing reads (and may replace) the items' sets and snapshots.
        // Rollback traps on cascaded objects the context never loaded, so
        // load them first, as `discard` does.
        if finalize != nil, let workout {
            loadCascade(of: workout)
        }
        var refreshed: [any PersistentModel.Type] = finalize == nil
            ? [Workout.self, AppState.self]
            : [Workout.self, WorkoutItem.self, SetLog.self,
               PlannedPrescriptionSnapshot.self, AppState.self, Exercise.self]
        if routineUpdate != nil {
            refreshed += RoutineTemplateUpdate.Prepared.refreshedTypes
        }
        try ModelContextSave.atomically(in: ctx, save: save, refreshing: refreshed) {
            finalize?()
            routineUpdate?.write(in: ctx)
            workout?.completedAt = now
            clearActiveAppState(appState)
        }
        history.didPersistChange()
        return workout == nil ? nil : now
    }

    // MARK: - Discard (terminal — delete)

    /// Deletes `workout` (if non-nil) and clears every `AppState.active*`
    /// field plus `workoutState = .idle`, in one save.
    ///
    /// Safe with a nil workout — still clears AppState so a stale resume
    /// gate cannot survive.
    ///
    /// Throws when the save fails, after rolling back the delete and the
    /// AppState clear: the workout still exists and is still active.
    /// `history` moves forward only after the save succeeded.
    static func discard(
        workout: Workout?,
        appState: AppState?,
        in ctx: ModelContext,
        save: ModelContextSave.Save = ModelContextSave.live,
        history: HistoryRevision = .shared
    ) throws {
        // The delete cascades to items, their set logs and prescription
        // snapshots. `rollback()` traps in SwiftData on cascaded objects this
        // context never loaded ("Unexpected backing data for snapshot
        // creation"), which is the normal state after a relaunch, so load
        // exactly this workout's cascade first. They are refreshed after a
        // rollback too.
        if let workout {
            loadCascade(of: workout)
        }
        try ModelContextSave.atomically(
            in: ctx, save: save,
            refreshing: [
                Workout.self, WorkoutItem.self, SetLog.self,
                PlannedPrescriptionSnapshot.self, AppState.self,
                // The cascade nullifies `Exercise.workoutItems` entries.
                Exercise.self,
            ]
        ) {
            if let workout {
                ctx.delete(workout)
            }
            clearActiveAppState(appState)
        }
        history.didPersistChange()
    }

    // MARK: - End to start another routine

    /// What the caller tidies up once the session has ended: the rest
    /// notification is identified by the workout and the rest slot.
    struct EndedSession: Equatable {
        var workoutID: UUID?
        var restSlotID: UUID?
    }

    /// Ends the active session so another routine can start (Routine Editor →
    /// Start New). It is a Finish: the workout is marked complete and every
    /// `AppState.active*` field is cleared, in one save.
    ///
    /// Throws when the workout can't be fetched or the save fails. The save
    /// is rolled back, so the session is still active and unchanged, in
    /// memory and on disk, and the caller must not start the new workout.
    /// A workout that no longer exists only clears the stale AppState.
    ///
    /// P3: the History record is written as for a Finish from the Active
    /// Workout screen (`WorkoutFinalizer`), from the live in-memory plan when
    /// there is one (`livePlan`), else the cold-resume rebuild, and from the
    /// session plans the screen couldn't store (`unsavedSessionPlans`, P2.1)
    /// or else the stored ones.
    static func endActiveSession(
        workoutID: UUID?,
        in ctx: ModelContext,
        now: Date = Date(),
        save: ModelContextSave.Save = ModelContextSave.live,
        history: HistoryRevision = .shared,
        livePlan: WorkoutPlan? = nil,
        unsavedSessionPlans: [UUID: SessionPlan]? = nil
    ) throws -> EndedSession {
        let appState = BootstrapRoot.fetchOrCreateAppState(in: ctx)
        let restSlotID = appState.activeRestSlotID
        var workout: Workout?
        if let workoutID {
            // `Workout.id` is a stored attribute, so this predicate is safe
            // (unlike one on the computed `persistentModelID`).
            workout = try ctx.fetch(FetchDescriptor<Workout>(
                predicate: #Predicate { $0.id == workoutID })).first
        }
        var finalize: (() -> Void)?
        if let workout {
            let session = WorkoutFinalizer.storedSession(
                for: workout, livePlan: livePlan,
                unsavedSessionPlans: unsavedSessionPlans, appState: appState, in: ctx)
            finalize = {
                WorkoutFinalizer.finalize(
                    workout, plan: session.plan, sessionPlans: session.sessionPlans, in: ctx)
            }
        }
        try finish(
            workout: workout, appState: appState, in: ctx, now: now,
            save: save, history: history, finalize: finalize)
        return EndedSession(workoutID: workoutID, restSlotID: restSlotID)
    }

    // MARK: - Delete from History

    enum DeleteError: Error, Equatable {
        /// The workout is the active session: it must be ended first.
        case workoutIsActive
    }

    /// Deletes a workout from History, with its items, set logs and
    /// prescription snapshots (the cascade), in one save.
    ///
    /// Refuses the active workout (`activeWorkoutID`), which only the
    /// lifecycle exits may end. Throws when the save fails, after rolling the
    /// delete back: the workout and everything under it still exist, in
    /// memory and on disk. `history` moves forward only after success.
    static func deleteFromHistory(
        _ workout: Workout,
        activeWorkoutID: UUID?,
        in ctx: ModelContext,
        save: ModelContextSave.Save = ModelContextSave.live,
        history: HistoryRevision = .shared
    ) throws {
        guard workout.id != activeWorkoutID else {
            throw DeleteError.workoutIsActive
        }
        // Same reason as `discard`: rollback traps on cascaded objects the
        // context never loaded.
        loadCascade(of: workout)
        try ModelContextSave.atomically(
            in: ctx, save: save,
            refreshing: [
                Workout.self, WorkoutItem.self, SetLog.self,
                PlannedPrescriptionSnapshot.self,
                // The cascade nullifies `Exercise.workoutItems` entries.
                Exercise.self,
            ]
        ) {
            ctx.delete(workout)
        }
        history.didPersistChange()
    }

    /// Touches every object `Workout`'s cascade delete reaches, so each is a
    /// loaded model before the delete. Kept in step with the `.cascade`
    /// relationships on `Workout` and `WorkoutItem`; pinned by
    /// `testDiscardSaveFailureInAContextThatNeverLoadedTheSets`.
    private static func loadCascade(of workout: Workout) {
        // Reading a stored property loads the object; reading only its
        // identifier does not (the snapshot still trapped that way).
        for item in workout.items {
            for log in item.setLogs {
                _ = log.reps
            }
            _ = item.plannedPrescriptionSnapshot?.sets
        }
    }

    // MARK: - Shared AppState clear

    /// Clears every `active*` field on the `AppState` singleton and sets
    /// `workoutState = .idle`. No-op when `appState` is nil. Does **not**
    /// call `ctx.save()` — callers batch with their own mutations.
    /// Idempotent: repeated calls produce the same nil-everywhere state.
    static func clearActiveAppState(_ appState: AppState?) {
        guard let appState else { return }
        appState.workoutState = .idle
        appState.activeWorkoutID = nil
        appState.activeWorkoutStartedAt = nil
        appState.activeRestEndsAt = nil
        appState.activeRestSlotID = nil
        appState.sessionPlansJSON = nil
        appState.sessionLayoutJSON = nil
        appState.activeBlockIndex = nil
        appState.activeExerciseIndex = nil
    }
}
