import Foundation
import SwiftData

/// One all-or-nothing write on the shared main `ModelContext`, for the
/// workout lifecycle exits, with the routine changes saved at Finish.
///
/// `ModelContext.rollback()` discards **every** pending change in the context,
/// not only the caller's. So `atomically` first saves whatever is already
/// pending (the app saves eagerly, so this is normally a no-op) and only then
/// mutates: from that point the only pending changes are the operation's own,
/// and a rollback after a failed save undoes exactly them.
///
/// - If the first save fails, nothing has been mutated yet. The error is
///   thrown and the pending edits stay in memory, so user input is kept and a
///   retry (or the context's autosave) can still write it.
/// - If the operation's save fails, its mutations are rolled back before the
///   error is thrown, so no later save — explicit or autosave — can persist
///   half of a failed operation, nor keep failing because of it.
///
/// Rollback alone leaves SwiftData's model instances showing the failed
/// values (the store and `hasChanges` are restored, the cached properties are
/// not). A fetch on the same context refreshes those same instances in place,
/// so after a rollback every type in `refreshing` is re-fetched: references
/// held by views stay valid and read the stored values again. Pinned by
/// `WorkoutLifecycleServiceTests` and `RoutineTemplateUpdateTests`.
///
/// Refetching reads whole tables. An operation that can take its own changes
/// back does so in `takingBack`, called just before the rollback: the instances
/// then already show the stored values, and a fetch of one row is enough
/// (`SetLogWriter`).
///
/// `rollback()` also traps inside SwiftData ("Unexpected backing data for
/// snapshot creation") when a pending delete cascaded to objects the context
/// never loaded, so `mutate` must only delete objects whose cascade the
/// caller has loaded first (see `WorkoutLifecycleService.discard`).
enum ModelContextSave {
    typealias Save = @MainActor (ModelContext) throws -> Void

    /// The real save. Tests inject a failing one.
    static let live: Save = { try $0.save() }

    @MainActor
    static func atomically(
        in ctx: ModelContext,
        save: Save = live,
        refreshing types: [any PersistentModel.Type],
        takingBack: (() -> Void)? = nil,
        _ mutate: () -> Void
    ) throws {
        if ctx.hasChanges {
            try save(ctx)
        }
        mutate()
        do {
            try save(ctx)
        } catch {
            takingBack?()
            ctx.rollback()
            for type in types {
                refetch(type, in: ctx)
            }
            throw error
        }
    }

    /// Predicate-free on purpose (see `RoutineTemplateUpdate
    /// .routineExercisesByID`). Best effort: this runs only after a failed
    /// save, whose error is what the caller reports.
    @MainActor
    private static func refetch<T: PersistentModel>(
        _ type: T.Type, in ctx: ModelContext
    ) {
        _ = try? ctx.fetch(FetchDescriptor<T>())
    }
}
