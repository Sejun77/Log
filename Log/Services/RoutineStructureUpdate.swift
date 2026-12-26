import Foundation
import SwiftData

// ======================================================
// MARK: - Exercise order and added exercises (P8)
// ======================================================
//
// The routine's structure is its blocks: a single exercise or a superset. Both
// changes here work on whole blocks, so no superset is ever split, regrouped or
// reordered inside, and nothing lands in one.
//
// Blocks are found by `slotID`, never by position. What the session doesn't
// know (a block added to the routine meanwhile) keeps its place, and what the
// routine no longer has is ignored.

/// The session's exercises as Save Routine Changes sees them. Plain values.
struct SessionStructure {

    /// An exercise added during the session, with its final plan.
    struct Added: Equatable {
        var slotID: UUID
        /// The exercise it ended with, if it was switched.
        var exerciseID: UUID
        var plan: AlternativePrescriptionPayload
    }

    struct Unit: Equatable {
        /// The routine's block it came from. Nil for an added exercise.
        var blockSlotID: UUID?
        var slotIDs: [UUID]
        /// The block's `order` when the session started.
        var startOrder: Int?
        var added: Added?
    }

    var routineID: UUID
    /// In the session's final order.
    var units: [Unit]

    init(plan: WorkoutPlan, sessionPlans: [UUID: SessionPlan]) {
        routineID = plan.routineID
        units = plan.blocks.compactMap { block in
            guard let first = block.exercises.first else { return nil }
            return Unit(
                blockSlotID: first.isAdded ? nil : first.sourceBlockSlotID,
                slotIDs: block.exercises.map(\.routineSlotID),
                startOrder: first.isAdded ? nil : first.sourceBlockOrder,
                added: first.isAdded
                    ? Added(
                        slotID: first.routineSlotID, exerciseID: first.currentExerciseID,
                        plan: SessionPrescription.effective(
                            session: sessionPlans[first.routineSlotID], exercise: first))
                    : nil)
        }
    }

    var added: [Added] { units.compactMap(\.added) }

    /// Whether the session's order differs from the one it started with, added
    /// exercises aside.
    var hasOrderChange: Bool {
        let orders = units.compactMap(\.startOrder)
        return zip(orders, orders.dropFirst()).contains { $0 > $1 }
    }
}

extension RoutineTemplateUpdate {

    @MainActor
    struct StructureWork {
        fileprivate let routine: Routine
        fileprivate let units: [SessionStructure.Unit]
        fileprivate let reorders: Bool
        /// By session slot.
        fileprivate let additions: [UUID: Exercise]
        /// Slot IDs of each block, live slots only.
        fileprivate let slotIDsByBlock: [PersistentIdentifier: Set<UUID>]
    }

    /// Nil when there is nothing to write.
    ///
    /// An added exercise keeps its session slot ID in the routine. One whose ID
    /// the routine already has was added before, so it is never added twice.
    @MainActor
    static func structureWork(
        _ structure: SessionStructure, selection: Selection,
        slots: [PersistentIdentifier: RoutineExercise], in ctx: ModelContext
    ) throws -> StructureWork? {
        let reorders = selection.exerciseOrder && structure.hasOrderChange
        let existing = Set(slots.values.map(\.slotID))
        let added = structure.added.filter {
            selection.addedSlotIDs.contains($0.slotID) && !existing.contains($0.slotID)
        }
        let routineID = structure.routineID
        guard reorders || !added.isEmpty,
            // `Routine.id` is a stored attribute, so this predicate is safe.
            let routine = try ctx.fetch(FetchDescriptor<Routine>(
                predicate: #Predicate { $0.id == routineID })).first
        else { return nil }

        var additions: [UUID: Exercise] = [:]
        for item in added {
            // Nil when it was deleted from the library: nothing to add.
            additions[item.slotID] = try exercise(item.exerciseID, in: ctx)
        }
        guard reorders || !additions.isEmpty else { return nil }

        // A slot deleted with its exercise can linger in `exercises`, and
        // reading one traps; its identifier is safe.
        let slotIDsByBlock = Dictionary(
            routine.blocks.map { block in
                (block.persistentModelID,
                 Set(block.exercises.compactMap { slots[$0.persistentModelID]?.slotID }))
            }, uniquingKeysWith: { first, _ in first })
        return StructureWork(
            routine: routine, units: structure.units, reorders: reorders,
            additions: additions, slotIDsByBlock: slotIDsByBlock)
    }
}

extension RoutineTemplateUpdate.StructureWork {

    /// Mutates only; see `Prepared.write`.
    func write(in ctx: ModelContext) {
        let before = routine.blocks
            .filter { !$0.isDeleted && $0.modelContext != nil }
            .sorted { $0.order < $1.order }
        var blocks = before
        /// The routine's block for each session unit, where there still is one.
        var blockOfUnit = units.map { unit in
            before.first { $0.slotID == unit.blockSlotID }
                ?? before.first {
                    !(slotIDsByBlock[$0.persistentModelID] ?? []).isDisjoint(with: unit.slotIDs)
                }
        }

        if reorders {
            // The blocks the session knows trade places among themselves.
            var ordered: [RoutineBlock] = []
            for case let block? in blockOfUnit where !ordered.contains(where: { $0 === block }) {
                ordered.append(block)
            }
            var next = ordered.makeIterator()
            blocks = blocks.map { block in
                ordered.contains { $0 === block } ? next.next() ?? block : block
            }
        }

        for (i, unit) in units.enumerated() {
            guard let added = unit.added, let exercise = additions[added.slotID] else { continue }
            let slot = RoutineExercise(exercise: exercise, order: 0, setTemplates: [])
            slot.slotID = added.slotID
            ctx.insert(slot)
            SlotPlanBundle.apply(added.plan, to: slot, in: ctx)
            let block = RoutineBlock(order: blocks.count, exercises: [slot])
            ctx.insert(block)
            routine.blocks.append(block)

            // After what it follows in the session; first in the session,
            // before what it precedes.
            func position(_ block: RoutineBlock?) -> Int? {
                block.flatMap { b in blocks.firstIndex { $0 === b } }
            }
            let previous = blockOfUnit[..<i].reversed().lazy.compactMap(position).first
            let following = blockOfUnit[(i + 1)...].lazy.compactMap(position).first
            blocks.insert(block, at: previous.map { $0 + 1 } ?? following ?? blocks.count)
            blockOfUnit[i] = block
        }

        guard blocks.map(\.slotID) != before.map(\.slotID) else { return }
        for (i, block) in blocks.enumerated() where block.order != i {
            block.order = i
        }
    }
}
