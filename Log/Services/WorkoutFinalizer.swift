import Foundation
import SwiftData

// ======================================================
// MARK: - Workout finalizer (P3)
// ======================================================
//
// What a finished workout keeps in History, written at Finish inside the same
// all-or-nothing save that marks it complete (`WorkoutLifecycleService.finish`
// runs `finalize` in its `atomically` block). A failed save rolls all of it
// back with the completion, so a retry starts from the same state.
//
// For every exercise left in the session, in the session's order:
//
//   * **one `WorkoutItem`**, created now when no set was ever logged for it
//     (before P3, such an exercise was missing from History);
//   * **the final prescription**: `SessionPrescription.effective`, i.e. the
//     slot's frozen P2 base with the session's quick edits laid over it by the
//     rule Save Routine Changes uses, written to the item's snapshot, warm-up,
//     technique and note fields. Before P3 those held the plan as it was when
//     the item was first created (first logged set or switch);
//   * **`statusRaw`**: skipped / partial / completed (`status(of:prescribed:)`);
//   * **`sessionOrder`**: its position in the final order.
//
// And for every set of the workout, **`SetLog.sequence`**: the chronological
// order (`chronologicalOrder`). Performed values and timestamps are never
// written, and nothing outside this workout is touched (the routine included).

@MainActor
enum WorkoutFinalizer {

    // MARK: Status

    /// The final status of an exercise.
    ///
    /// - No logged set of any kind → **skipped**.
    /// - Otherwise **completed** when the distinct working sets logged reach
    ///   the prescribed working-set count, else **partial**.
    ///
    /// A working set is a parent row: `indexInExercise >= 0` and no
    /// `subIndex`. Warm-up rows (negative `indexInExercise`) and technique
    /// sub-rows (drop sets, `subIndex != nil`) never count toward it. This is
    /// the same count the Active Workout header shows ("Logged 2/3 sets").
    static func status(of logs: [SetLog], prescribedWorkingSets: Int) -> WorkoutItemStatus {
        guard !logs.isEmpty else { return .skipped }
        var workingIndices = Set<Int>()
        for log in logs where log.indexInExercise >= 0 && log.subIndex == nil {
            workingIndices.insert(log.indexInExercise)
        }
        return workingIndices.count >= max(1, prescribedWorkingSets) ? .completed : .partial
    }

    // MARK: Final prescription

    /// The slot as History should record it: its snapshots rewritten with the
    /// effective prescription (base plus quick edits). Equipment and setup
    /// notes are kept (definition-level; the snapshot writer resolves them for
    /// a switched exercise).
    static func finalPlanExercise(
        _ exercise: PlanExercise, session: SessionPlan?
    ) -> PlanExercise {
        let base = SlotPlanBundle.switchTimePlan(of: exercise)
        let effective = SessionPrescription.effective(session: session, exercise: exercise)
        // A slot without a prescription gets one only if the session gave it
        // prescription values; a notes-only edit doesn't invent an empty one.
        var withoutNotes = effective
        withoutNotes.slotNotes = base.slotNotes
        let needsSnapshot = exercise.prescriptionSnapshot != nil || withoutNotes != base
        var final = exercise
        SessionPrescription.restore(
            SessionBasePlan(
                prescription: effective, hasPrescriptionSnapshot: needsSnapshot,
                templates: nil),
            into: &final)
        return final
    }

    // MARK: Finalize

    /// Writes the History record of `workout` from the session's final
    /// `plan` and `sessionPlans`. Mutates only; the caller saves (see the file
    /// comment). Idempotent: running it again rewrites the same values.
    static func finalize(
        _ workout: Workout,
        plan: WorkoutPlan?,
        sessionPlans: [UUID: SessionPlan],
        in ctx: ModelContext
    ) {
        var remaining = workout.items
        var ordered: [WorkoutItem] = []

        for slot in plan?.blocks.flatMap(\.exercises) ?? [] {
            let session = sessionPlans[slot.routineSlotID]
            let final = finalPlanExercise(slot, session: session)
            let swapped = slot.currentExerciseID != slot.originalExerciseID
            let liveExercise = fetchExercise(slot.currentExerciseID, in: ctx)

            let item: WorkoutItem
            if let i = remaining.firstIndex(where: { $0.routineSlotID == slot.routineSlotID }) {
                item = remaining.remove(at: i)
            } else {
                // Never logged: the exercise is still part of the session.
                // Without a resolvable exercise (deleted mid-workout) there is
                // nothing to attach the item to, so none is created.
                guard let liveExercise else { continue }
                item = WorkoutItem(exercise: liveExercise, setLogs: [])
                workout.items.append(item)
            }

            // Replace, not add: the earlier snapshot would otherwise be left
            // without an owner.
            if final.prescriptionSnapshot != nil, let old = item.plannedPrescriptionSnapshot {
                item.plannedPrescriptionSnapshot = nil
                ctx.delete(old)
            }
            WorkoutItemSnapshotWriter.populate(
                item, from: final,
                liveSwappedExercise: swapped ? liveExercise : nil, in: ctx)

            let prescribed = SessionPlanResolver.effectiveSetCount(
                sessionPlan: session, snapshot: slot.prescriptionSnapshot,
                resolvedTemplates: slot.templates)
            item.statusRaw = status(of: item.setLogs, prescribedWorkingSets: prescribed).rawValue
            ordered.append(item)
        }

        // Items no plan slot claims (e.g. a plan rebuilt from items without
        // their exercise): kept, after the plan's, in their existing History
        // order, so every item still gets an order and a status.
        for group in groupItemsBySourceBlock(remaining) {
            for item in group.items {
                let prescribed = item.plannedPrescriptionSnapshot?.sets ?? 0
                item.statusRaw = status(
                    of: item.setLogs,
                    prescribedWorkingSets: prescribed > 0 ? prescribed : item.setLogs.count
                ).rawValue
                ordered.append(item)
            }
        }

        for (position, item) in ordered.enumerated() {
            item.sessionOrder = position
        }
        for (position, log) in chronologicalOrder(ordered).enumerated() {
            log.sequence = position
        }
    }

    // MARK: Set sequence

    /// Every set of `items` in the order it was performed.
    ///
    /// By `timestamp` (set when the set was logged; re-logging a set updates
    /// it). Equal timestamps fall back to the exercise's final position, then
    /// warm-ups before working sets, then set number and drop number, so the
    /// order is deterministic.
    static func chronologicalOrder(_ items: [WorkoutItem]) -> [SetLog] {
        struct Entry { let log: SetLog; let item: Int }
        let entries = items.enumerated().flatMap { i, item in
            item.setLogs.map { Entry(log: $0, item: i) }
        }
        func rank(_ log: SetLog) -> (Int, Int, Int) {
            log.kind == .warmup && log.indexInExercise < 0
                ? (0, -log.indexInExercise, 0)
                : (1, log.indexInExercise, log.subIndex ?? -1)
        }
        return entries.sorted { a, b in
            if a.log.timestamp != b.log.timestamp { return a.log.timestamp < b.log.timestamp }
            if a.item != b.item { return a.item < b.item }
            return rank(a.log) < rank(b.log)
        }.map(\.log)
    }

    // MARK: Inputs from the store

    /// The final plan and session plans of `workout` when no Active Workout
    /// screen holds them (Routine Editor → Start New): the live in-memory
    /// plan when there is one for this workout, otherwise the cold-resume
    /// rebuild, with the frozen P2 bases restored. Session plans are the
    /// in-memory ones the screen couldn't store (P2.1), else the stored ones.
    static func storedSession(
        for workout: Workout,
        livePlan: WorkoutPlan?,
        unsavedSessionPlans: [UUID: SessionPlan]?,
        appState: AppState,
        in ctx: ModelContext
    ) -> (plan: WorkoutPlan?, sessionPlans: [UUID: SessionPlan]) {
        guard var plan = livePlan ?? WorkoutResumeService.rebuildPlan(for: workout, in: ctx)
        else { return (nil, unsavedSessionPlans ?? [:]) }
        let slotIDs = Set(plan.blocks.flatMap { $0.exercises.map(\.routineSlotID) })
        var sessionPlans = unsavedSessionPlans
            ?? SessionPrescription.decode(appState.sessionPlansJSON, validSlotIDs: slotIDs)
        _ = SessionPrescription.freezeOrRestore(plan: &plan, sessionPlans: &sessionPlans)
        return (plan, sessionPlans)
    }

    private static func fetchExercise(_ id: UUID, in ctx: ModelContext) -> Exercise? {
        // `Exercise.id` is a stored attribute, so this predicate is safe.
        try? ctx.fetch(FetchDescriptor<Exercise>(predicate: #Predicate { $0.id == id })).first
    }
}
