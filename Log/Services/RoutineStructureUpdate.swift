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

/// The routine's blocks as plain values, in order, and where the session's
/// exercises go among them. What the sheet previews is what is written.
struct RoutineOutline {

    struct Member: Equatable {
        var slotID: UUID
        var routineExerciseID: PersistentIdentifier
        var name: String
    }

    struct Block: Equatable {
        var slotID: UUID
        /// Live slots only.
        var members: [Member]
    }

    enum Entry: Equatable {
        /// An index into `blocks`.
        case existing(Int)
        /// A session slot.
        case added(UUID)
    }

    var blocks: [Block] = []
    var units: [SessionStructure.Unit] = []

    /// Each session unit's block, where there still is one.
    private var blockOfUnit: [Int?] {
        units.map { unit in
            guard unit.added == nil else { return nil }
            return blocks.firstIndex { $0.slotID == unit.blockSlotID }
                ?? blocks.firstIndex { block in
                    block.members.contains { unit.slotIDs.contains($0.slotID) }
                }
        }
    }

    /// The routine's order with the session's order, the additions, or both.
    func arranged(reorders: Bool, adding: Set<UUID>) -> [Entry] {
        var entries = blocks.indices.map(Entry.existing)
        let blockOfUnit = blockOfUnit
        if reorders {
            // The blocks the session knows trade places among themselves.
            var known: [Int] = []
            for case let block? in blockOfUnit where !known.contains(block) { known.append(block) }
            var next = known.makeIterator()
            entries = blocks.indices.map { .existing(known.contains($0) ? next.next() ?? $0 : $0) }
        }
        var entryOfUnit = blockOfUnit.map { $0.map(Entry.existing) }
        for (i, unit) in units.enumerated() {
            guard let added = unit.added, adding.contains(added.slotID) else { continue }
            // After the nearest exercise it follows in the session, else first.
            func position(_ entry: Entry?) -> Int? { entry.flatMap(entries.firstIndex(of:)) }
            let previous = entryOfUnit[..<i].reversed().lazy.compactMap(position).first
            entries.insert(.added(added.slotID), at: previous.map { $0 + 1 } ?? 0)
            entryOfUnit[i] = .added(added.slotID)
        }
        return entries
    }

    /// The session's order would change the routine as it is now.
    var changesOrder: Bool {
        arranged(reorders: true, adding: []) != arranged(reorders: false, adding: [])
    }

    /// The routine's blocks were themselves reordered since the workout started.
    var wasReorderedMeanwhile: Bool {
        let orders = zip(blockOfUnit, units)
            .compactMap { block, unit in block.flatMap { b in unit.startOrder.map { (b, $0) } } }
            .sorted { $0.0 < $1.0 }.map(\.1)
        return zip(orders, orders.dropFirst()).contains { $0 > $1 }
    }
}

extension RoutineTemplateUpdate {

    /// The session's structure held against the routine as it is now.
    @MainActor
    struct StructureReview {
        /// Empty when the routine is gone.
        var outline = RoutineOutline()
        /// The added exercises that can be saved, by session slot.
        fileprivate(set) var additions: [UUID: Exercise] = [:]
        /// The added exercises that can't: the exercise or the routine is gone.
        fileprivate(set) var unavailableSlotIDs: Set<UUID> = []
        fileprivate var hasOrderChange = false
        fileprivate var routine: Routine?
        fileprivate var blocks: [RoutineBlock] = []

        var hasRoutine: Bool { routine != nil }
        var offersOrder: Bool { hasOrderChange && (routine == nil || outline.changesOrder) }

        /// Nil when there is nothing to write.
        func work(for selection: Selection) -> StructureWork? {
            let adding = selection.addedSlotIDs.intersection(additions.keys)
            let reorders = selection.exerciseOrder && hasOrderChange && outline.changesOrder
            guard let routine, reorders || !adding.isEmpty else { return nil }
            return StructureWork(
                routine: routine, blocks: blocks,
                entries: outline.arranged(reorders: reorders, adding: adding),
                added: Dictionary(
                    outline.units.compactMap(\.added).map { ($0.slotID, $0) },
                    uniquingKeysWith: { first, _ in first }),
                exercises: additions)
        }
    }

    /// Reads only.
    ///
    /// An added exercise keeps its session slot ID in the routine. One whose ID
    /// the routine already has was added before, so it is not offered or added
    /// again.
    @MainActor
    static func reviewStructure(
        _ structure: SessionStructure, slots: [PersistentIdentifier: RoutineExercise],
        in ctx: ModelContext
    ) throws -> StructureReview {
        var review = StructureReview()
        review.hasOrderChange = structure.hasOrderChange
        let routineID = structure.routineID
        // `Routine.id` is a stored attribute, so this predicate is safe.
        review.routine = try ctx.fetch(
            FetchDescriptor<Routine>(predicate: #Predicate { $0.id == routineID })).first

        let existing = Set(slots.values.map(\.slotID))
        for item in structure.added where !existing.contains(item.slotID) {
            if review.hasRoutine, let exercise = try exercise(item.exerciseID, in: ctx) {
                review.additions[item.slotID] = exercise
            } else {
                review.unavailableSlotIDs.insert(item.slotID)
            }
        }
        guard let routine = review.routine else { return review }
        review.blocks = routine.blocks
            .filter { !$0.isDeleted && $0.modelContext != nil }
            .sorted { $0.order < $1.order }
        // A slot deleted with its exercise can linger in `exercises`, and
        // reading one traps; its identifier is safe.
        review.outline = RoutineOutline(
            blocks: review.blocks.map { block in
                .init(
                    slotID: block.slotID,
                    members: block.exercises.compactMap { slots[$0.persistentModelID] }
                        .sorted { $0.order < $1.order }
                        .map {
                            .init(
                                slotID: $0.slotID, routineExerciseID: $0.persistentModelID,
                                name: $0.exercise?.name ?? "")
                        })
            },
            units: structure.units)
        return review
    }

    @MainActor
    struct StructureWork {
        fileprivate let routine: Routine
        fileprivate let blocks: [RoutineBlock]
        fileprivate let entries: [RoutineOutline.Entry]
        fileprivate let added: [UUID: SessionStructure.Added]
        fileprivate let exercises: [UUID: Exercise]

        /// Mutates only; see `Prepared.write`.
        func write(in ctx: ModelContext) {
            for (position, entry) in entries.enumerated() {
                switch entry {
                case .existing(let index):
                    if blocks[index].order != position { blocks[index].order = position }
                case .added(let slotID):
                    guard let item = added[slotID], let exercise = exercises[slotID] else { continue }
                    let slot = RoutineExercise(exercise: exercise, order: 0, setTemplates: [])
                    slot.slotID = slotID
                    ctx.insert(slot)
                    SlotPlanBundle.apply(item.plan, to: slot, in: ctx)
                    let block = RoutineBlock(order: position, exercises: [slot])
                    ctx.insert(block)
                    routine.blocks.append(block)
                }
            }
        }
    }
}
