import Foundation
import SwiftData

// ======================================================
// MARK: - Writing logged sets
// ======================================================
//
// A set is logged or undone with one save, as it always was. What is different
// is a save that fails. Left pending in the context, a rejected insert is copied
// by SwiftData on every further attempt, and the save that finally works writes
// all the copies. So a failed set doesn't stay in the context: the change is
// taken back, and its **values** wait in `PendingSets` until a later attempt.
// Writing them again finds or adds the same set, so it is stored once however
// often it is tried.

/// Which logged row: a set, a drop, or a warm-up step.
struct SetRef: Hashable {
    var slotID: UUID
    /// `SetLog.indexInExercise`.
    var setIndex: Int
    /// `SetLog.subIndex`.
    var dropIndex: Int?
}

/// What a logged row holds.
struct SetValues: Equatable {
    var kind: SetKind
    var reps: Int = 0
    var weight: Double?
    var durationSeconds: Int?
    /// Nil for a set by reps, which has none to write or clear.
    var cardio: CardioMetrics?
    /// When it was logged, not when it was finally stored.
    var timestamp = Date()
}

enum SetChange: Equatable {
    case log(SetValues)
    /// For a parent set, its drops too.
    case remove
}

/// Changes not stored yet, oldest first, at most one per row.
struct PendingSets: Equatable {
    struct Entry: Equatable {
        var ref: SetRef
        var change: SetChange
    }
    private(set) var entries: [Entry] = []

    var isEmpty: Bool { entries.isEmpty }
    var refs: Set<SetRef> { Set(entries.map(\.ref)) }

    /// The latest change to a row replaces the one before.
    mutating func add(_ change: SetChange, to ref: SetRef) {
        entries.removeAll { entry in
            entry.ref == ref
                || (change == .remove && ref.dropIndex == nil
                    && entry.ref.slotID == ref.slotID && entry.ref.setIndex == ref.setIndex)
        }
        entries.append(Entry(ref: ref, change: change))
    }

    /// Forgets a slot, or one of its sets with its drops: the exercise was
    /// switched, so what was logged there is gone by the user's choice.
    mutating func forget(slotID: UUID, setIndex: Int? = nil) {
        entries.removeAll {
            $0.ref.slotID == slotID && (setIndex == nil || $0.ref.setIndex == setIndex)
        }
    }

    func values(of ref: SetRef) -> SetValues? {
        guard case .log(let values)? = entries.last(where: { $0.ref == ref })?.change else { return nil }
        return values
    }
}

@MainActor
enum SetLogWriter {

    struct Result {
        /// Items made for slots that had none.
        var newItems: [UUID: WorkoutItem] = [:]
        /// Rows with nothing to belong to: their exercise no longer exists.
        var unrecordable: Set<SetRef> = []
    }

    /// Stores `changes` in one save, all or nothing.
    ///
    /// Throws when the save fails, with the workout as it was, in memory and on
    /// disk, and nothing of the changes left in the context.
    ///
    /// - Parameters:
    ///   - item: the slot's item, if it has one.
    ///   - newItem: for a slot that has none, how to make it, or nil when the
    ///     slot's exercise is gone. It finds what it needs before returning:
    ///     a fetch among the changes makes SwiftData process them half made, and
    ///     then they can't be taken back cleanly.
    static func write(
        _ changes: PendingSets, to workout: Workout,
        item: (UUID) -> WorkoutItem?, newItem: (UUID) -> (() -> WorkoutItem)?,
        in ctx: ModelContext, save: ModelContextSave.Save = ModelContextSave.live
    ) throws -> Result {
        // Undoing a set that never reached the store leaves nothing to do.
        let entries = changes.entries.filter { entry in
            entry.change != .remove
                || item(entry.ref.slotID)?.setLogs.contains { matches($0, entry.ref) } == true
        }
        guard !entries.isEmpty else { return Result() }

        var result = Result()
        var makers: [UUID: () -> WorkoutItem] = [:]
        for slotID in Set(entries.map(\.ref.slotID)) where item(slotID) == nil {
            makers[slotID] = newItem(slotID)
        }
        var takeBack: [() -> Void] = []
        // `AppState` is one row. Without some fetch after the rollback SwiftData
        // keeps the rejected rows, and the next save writes them, attached to
        // nothing. The workout needs no refreshing: it is taken back by hand.
        try ModelContextSave.atomically(
            in: ctx, save: save, refreshing: [AppState.self],
            takingBack: { takeBack.reversed().forEach { $0() } }
        ) {
            for entry in entries {
                let slotID = entry.ref.slotID
                let owner: WorkoutItem
                if let known = item(slotID) ?? result.newItems[slotID] {
                    owner = known
                } else if let new = makers[slotID]?() {
                    workout.items.append(new)
                    result.newItems[slotID] = new
                    owner = new
                    takeBack.append {
                        workout.items.removeAll { $0 === new }
                        new.exercise = nil
                    }
                } else {
                    result.unrecordable.insert(entry.ref)
                    continue
                }
                switch entry.change {
                case .log(let values):
                    takeBack.append(write(values, to: entry.ref, of: owner))
                case .remove:
                    let removed = delete(from: owner, in: ctx) { matches($0, entry.ref) }
                    takeBack.append { owner.setLogs.append(contentsOf: removed) }
                }
            }
        }
        return result
    }

    // MARK: Deleting
    //
    // Taking a record out of its parent's list only detaches it: the cascade
    // rules act when the parent is deleted. The record itself has to be deleted
    // too, or it stays in the store, attached to nothing.

    /// Deletes the item's sets that match. Mutates only. Returns them.
    @discardableResult
    static func delete(
        from item: WorkoutItem, in ctx: ModelContext, where matches: (SetLog) -> Bool
    ) -> [SetLog] {
        let removed = item.setLogs.filter(matches)
        item.setLogs.removeAll(where: matches)
        removed.forEach { ctx.delete($0) }
        return removed
    }

    /// Deletes an exercise's entry with its sets and plan snapshot (the
    /// cascade): the exercise in its slot was switched. Mutates only.
    static func delete(_ item: WorkoutItem, from workout: Workout, in ctx: ModelContext) {
        // Loaded first, as before every cascade (see `ModelContextSave`).
        for log in item.setLogs { _ = log.reps }
        _ = item.plannedPrescriptionSnapshot?.sets
        workout.items.removeAll { $0 === item }
        ctx.delete(item)
    }

    /// The row itself, and for a parent set its drops.
    private static func matches(_ log: SetLog, _ ref: SetRef) -> Bool {
        log.indexInExercise == ref.setIndex
            && (ref.dropIndex == nil || log.subIndex == ref.dropIndex)
    }

    /// Updates the row, or adds it when there is none. Returns how to take it
    /// back.
    private static func write(
        _ values: SetValues, to ref: SetRef, of item: WorkoutItem
    ) -> () -> Void {
        if let log = item.setLogs.first(where: {
            $0.indexInExercise == ref.setIndex && $0.subIndex == ref.dropIndex
        }) {
            let before = (
                log.kindRaw, log.reps, log.weight, log.durationSeconds, log.timestamp,
                log.cardioMetrics)
            log.kindRaw = values.kind.rawValue
            log.reps = values.reps
            log.weight = values.weight
            log.timestamp = values.timestamp
            if let cardio = values.cardio {
                log.durationSeconds = values.durationSeconds
                log.applyCardioMetrics(cardio)
            }
            return {
                (log.kindRaw, log.reps, log.weight, log.durationSeconds, log.timestamp) = (
                    before.0, before.1, before.2, before.3, before.4)
                log.applyCardioMetrics(before.5)
            }
        }
        let log = SetLog(
            indexInExercise: ref.setIndex, kind: values.kind, reps: values.reps,
            weight: values.weight, restSeconds: nil, timestamp: values.timestamp,
            durationSeconds: values.durationSeconds, subIndex: ref.dropIndex)
        if let cardio = values.cardio { log.applyCardioMetrics(cardio) }
        item.setLogs.append(log)
        return { item.setLogs.removeAll { $0 === log } }
    }
}
