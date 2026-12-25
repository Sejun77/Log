import Foundation
import SwiftData

// ======================================================
// MARK: - Session layout (P5)
// ======================================================
//
// The active session's own exercise layout: the order of its exercises, the
// one on screen, and the ones explicitly skipped. It belongs to the session;
// nothing here reads or writes the routine.
//
// In memory, `WorkoutPlan.blocks` **is** the session order: a reorder permutes
// the blocks, and everything that walks the plan (navigation, rest, Finish)
// follows. `SessionLayout` is what survives a relaunch, stored in
// `AppState.sessionLayoutJSON`. The cold-resume rebuild reads the plan from the
// routine as it is now, and `apply` puts it back in the session's order.
//
// An exercise is always identified by its `routineSlotID`, never by position or
// by `Exercise.id` (which repeats when an exercise is used twice).

struct SessionLayout: Codable, Equatable {

    /// One movable unit: a single exercise, or a superset with its members in
    /// order.
    struct Block: Codable, Equatable {
        var slotIDs: [UUID]
        /// Everything else that makes the block what it was when the session
        /// started, so it can be rebuilt after the routine lost it. Nil in a
        /// layout stored before this was recorded.
        var details: Details?

        struct Details: Codable, Equatable {
            var isSuperset: Bool
            var restAfterSeconds: Int?
            var supersetRoundRestSeconds: Int?
            var sourceBlockSlotID: UUID?
            var sourceBlockIsSuperset: Bool?
            var sourceBlockOrder: Int?
            /// Each slot's own exercise (before any switch), like `slotIDs`.
            var exerciseIDs: [UUID]
            /// True for an exercise added during the session (P6), always a
            /// block of its own. Nil in older layouts, which had none.
            var isAdded: Bool?
        }

        init(slotIDs: [UUID], details: Details? = nil) {
            self.slotIDs = slotIDs
            self.details = details
        }

        init(_ block: PlanBlock) {
            let source = block.exercises.first
            self.init(
                slotIDs: block.exercises.map(\.routineSlotID),
                details: Details(
                    isSuperset: block.isSuperset,
                    restAfterSeconds: block.restAfterSeconds,
                    supersetRoundRestSeconds: block.supersetRoundRestSeconds,
                    sourceBlockSlotID: source?.sourceBlockSlotID,
                    sourceBlockIsSuperset: source?.sourceBlockIsSuperset,
                    sourceBlockOrder: source?.sourceBlockOrder,
                    exerciseIDs: block.exercises.map(\.originalExerciseID),
                    isAdded: source?.isAdded == true ? true : nil))
        }

        /// Unreadable details cost only the details.
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            slotIDs = try c.decode([UUID].self, forKey: .slotIDs)
            details = try? c.decode(Details.self, forKey: .details)
        }
    }

    /// The workout this layout belongs to. A layout left behind by another
    /// session is ignored.
    var workoutID: UUID
    var blocks: [Block]
    var currentSlotID: UUID?
    var skippedSlotIDs: Set<UUID>

    init(workoutID: UUID, plan: WorkoutPlan, currentSlotID: UUID?, skippedSlotIDs: Set<UUID>) {
        self.workoutID = workoutID
        blocks = plan.blocks.map(Block.init)
        self.currentSlotID = currentSlotID
        self.skippedSlotIDs = skippedSlotIDs.intersection(plan.slotIDs)
    }

    // MARK: Coding

    private enum CodingKeys: String, CodingKey {
        case workoutID, blocks, currentSlotID, skippedSlotIDs
    }

    /// Tolerant: an unreadable entry costs only itself. Without a readable
    /// workout there is no layout.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        workoutID = try c.decode(UUID.self, forKey: .workoutID)
        blocks = ((try? c.decode([Lossy<Block>].self, forKey: .blocks)) ?? []).compactMap(\.value)
        currentSlotID = try? c.decode(UUID.self, forKey: .currentSlotID)
        skippedSlotIDs = Set(
            ((try? c.decode([Lossy<UUID>].self, forKey: .skippedSlotIDs)) ?? [])
                .compactMap(\.value))
    }

    fileprivate struct Lossy<Value: Decodable>: Decodable {
        let value: Value?
        init(from decoder: Decoder) throws { value = try? Value(from: decoder) }
    }

    /// The stored layout of `workoutID`, or nil when there is none, it can't be
    /// read, or it belongs to another workout.
    static func decode(_ json: String?, workoutID: UUID) -> SessionLayout? {
        guard let data = json?.data(using: .utf8),
            let layout = try? JSONDecoder().decode(SessionLayout.self, from: data),
            layout.workoutID == workoutID
        else { return nil }
        return layout
    }

    // MARK: Persistence

    /// Writes the layout, and the position older builds resume from, to
    /// `appState`. Doesn't save.
    func write(to appState: AppState) throws {
        appState.sessionLayoutJSON = String(
            decoding: try JSONEncoder().encode(self), as: UTF8.self)
        let position = currentSlotID.flatMap { id -> (Int, Int)? in
            for (b, block) in blocks.enumerated() {
                if let e = block.slotIDs.firstIndex(of: id) { return (b, e) }
            }
            return nil
        }
        appState.activeBlockIndex = position?.0 ?? 0
        appState.activeExerciseIndex = position?.1 ?? 0
    }

    /// Writes and saves. A failed save throws and is not rolled back, like the
    /// session plans (`SessionPrescription.persist`): the caller keeps the
    /// layout in memory and persists it in full again.
    @MainActor
    func persist(
        in ctx: ModelContext, save: ModelContextSave.Save = ModelContextSave.live
    ) throws {
        try write(to: BootstrapRoot.fetchOrCreateAppState(in: ctx))
        try save(ctx)
    }

    /// `persist`, recording the outcome in `state`. Never throws: the unsaved
    /// banner shows `state`, and a retry persists the layout as it is then.
    @MainActor
    func persist(
        in ctx: ModelContext, state: inout SessionPlanSaveState,
        save: ModelContextSave.Save = ModelContextSave.live
    ) {
        do {
            try persist(in: ctx, save: save)
            state.isLayoutUnsaved = false
        } catch {
            state.isLayoutUnsaved = true
            print("[ActiveWorkout] saving the session layout failed: \(error)")
        }
    }

    // MARK: Applying to a rebuilt plan

    /// Puts back the exercises this layout lists and `plan` doesn't have: ones
    /// added during the session (P6), and ones the routine lost during it, or
    /// all of them when the routine itself was deleted. `exercise` builds one for a slot, or nil when it no longer can
    /// (the exercise itself was deleted).
    ///
    /// Only a block that lost something is rebuilt, as the session had it: its
    /// remaining members and the restored ones, in the session's order. Call
    /// `apply` afterwards for the order of the blocks.
    func restoreMissing(
        in plan: inout WorkoutPlan, exercise: (_ slotID: UUID, _ exerciseID: UUID) -> PlanExercise?
    ) {
        for block in blocks {
            guard let details = block.details, details.exerciseIDs.count == block.slotIDs.count
            else { continue }
            let present = Set(plan.slotIDs)
            guard !block.slotIDs.allSatisfy(present.contains) else { continue }

            var members: [PlanExercise] = []
            for (slotID, exerciseID) in zip(block.slotIDs, details.exerciseIDs) {
                let existing = plan.blocks.lazy.flatMap(\.exercises)
                    .first { $0.routineSlotID == slotID }
                guard var member = existing ?? exercise(slotID, exerciseID) else { continue }
                member.isAdded = details.isAdded ?? false
                member.sourceBlockSlotID = details.sourceBlockSlotID
                member.sourceBlockIsSuperset = details.sourceBlockIsSuperset
                member.sourceBlockOrder = details.sourceBlockOrder
                member.sourceExerciseOrderInBlock = members.count
                members.append(member)
            }
            guard !members.isEmpty else { continue }
            let taken = Set(members.map(\.routineSlotID))
            for i in plan.blocks.indices {
                plan.blocks[i].exercises.removeAll { taken.contains($0.routineSlotID) }
            }
            plan.blocks.removeAll { $0.exercises.isEmpty }
            plan.blocks.append(
                PlanBlock(
                    isSuperset: details.isSuperset, restAfterSeconds: details.restAfterSeconds,
                    supersetRoundRestSeconds: details.supersetRoundRestSeconds,
                    exercises: members))
        }
    }

    /// Puts `plan` in this layout's order.
    ///
    /// Only the order changes; every exercise of the plan stays, in its own
    /// block. Entries for exercises the plan no longer has are ignored, and
    /// exercises the layout doesn't know follow the known ones in the order the
    /// plan had them.
    func apply(to plan: inout WorkoutPlan) {
        var rank: [UUID: (block: Int, member: Int)] = [:]
        for (b, block) in blocks.enumerated() {
            for (m, id) in block.slotIDs.enumerated() where rank[id] == nil {
                rank[id] = (b, m)
            }
        }
        let unknown = (block: Int.max, member: Int.max)

        for i in plan.blocks.indices {
            let members = plan.blocks[i].exercises
            let sorted = members.stablySorted {
                (rank[$0.routineSlotID] ?? unknown) < (rank[$1.routineSlotID] ?? unknown)
            }
            guard sorted.map(\.routineSlotID) != members.map(\.routineSlotID) else { continue }
            // The routine's superset was rearranged during the session. History
            // orders members by this field, so it must follow the session.
            let positions = members.map(\.sourceExerciseOrderInBlock)
            plan.blocks[i].exercises = zip(sorted, positions).map { exercise, position in
                var exercise = exercise
                exercise.sourceExerciseOrderInBlock = position
                return exercise
            }
        }
        func key(_ block: PlanBlock) -> (block: Int, member: Int) {
            block.exercises.compactMap { rank[$0.routineSlotID] }.min(by: <) ?? unknown
        }
        plan.blocks = plan.blocks.stablySorted { key($0) < key($1) }
    }
}

extension Array {
    /// Equal elements keep their order (`sorted` doesn't promise that).
    fileprivate func stablySorted(by precedes: (Element, Element) -> Bool) -> [Element] {
        enumerated().sorted { a, b in
            if precedes(a.element, b.element) { return true }
            if precedes(b.element, a.element) { return false }
            return a.offset < b.offset
        }.map(\.element)
    }
}

// ======================================================
// MARK: - Order and navigation
// ======================================================

extension WorkoutPlan {

    /// Every exercise slot, in session order.
    var slotIDs: [UUID] { blocks.flatMap { $0.exercises.map(\.routineSlotID) } }

    /// The slot `offset` steps from `slotID` in session order, through each
    /// superset's members in turn. Nil past either end.
    func slotID(from slotID: UUID, offset: Int) -> UUID? {
        let ids = slotIDs
        guard let i = ids.firstIndex(of: slotID) else { return nil }
        return ids[safe: i + offset]
    }

    /// The movable units, as positions in `blocks`. Normally one per block. A
    /// session resumed after its routine was deleted has one block per
    /// exercise, so blocks from the same superset are gathered into one unit.
    var movableUnits: [[Int]] {
        var units: [[Int]] = []
        var unitBySuperset: [UUID: Int] = [:]
        for (i, block) in blocks.enumerated() {
            if let source = block.exercises.first, source.sourceBlockIsSuperset == true,
                let id = source.sourceBlockSlotID
            {
                if let unit = unitBySuperset[id] {
                    units[unit].append(i)
                    continue
                }
                unitBySuperset[id] = units.count
            }
            units.append([i])
        }
        return units
    }

    /// Moves the exercise, or the whole superset it belongs to, to position
    /// `destination` among the movable units (its final position, clamped).
    /// Members never separate or change order. Returns whether anything moved.
    @discardableResult
    mutating func moveUnit(containing slotID: UUID, to destination: Int) -> Bool {
        var units = movableUnits
        guard
            let from = units.firstIndex(where: { unit in
                unit.contains { blocks[$0].exercises.contains { $0.routineSlotID == slotID } }
            })
        else { return false }
        let moved = units.remove(at: from)
        units.insert(moved, at: Swift.max(0, Swift.min(destination, units.count)))
        let order = units.flatMap { $0 }
        guard order != Array(blocks.indices) else { return false }
        blocks = order.map { blocks[$0] }
        return true
    }

    /// `moveUnit` for a list's `onMove`: `offset` counts the rows before the
    /// moved one is taken out.
    mutating func moveUnits(from offsets: IndexSet, to offset: Int) {
        let units = movableUnits
        guard let from = offsets.first, let unit = units[safe: from],
            let slotID = blocks[unit[0]].exercises.first?.routineSlotID
        else { return }
        moveUnit(containing: slotID, to: offset > from ? offset - 1 : offset)
    }

    /// Whether `slotID` belongs to the block whose last set ends the workout,
    /// which is the only one not followed by a rest: no block after it has an
    /// exercise left to do, and no exercise in any other block has sets
    /// remaining. Skipped exercises don't count.
    func isLastRemainingBlock(
        of slotID: UUID, skipped: Set<UUID>, hasSetsLeft: (PlanExercise) -> Bool
    ) -> Bool {
        guard let index = blocks.firstIndex(where: { block in
            block.exercises.contains { $0.routineSlotID == slotID }
        }) else { return false }
        func active(_ block: PlanBlock) -> [PlanExercise] {
            block.exercises.filter { !skipped.contains($0.routineSlotID) }
        }
        return blocks[(index + 1)...].allSatisfy { active($0).isEmpty }
            && blocks[..<index].allSatisfy { !active($0).contains(where: hasSetsLeft) }
    }
}

extension PlanBlock {

    /// Each member's set count for superset rounds. A skipped member counts as
    /// having none, so it neither blocks the others nor is waited for. A skipped
    /// member that is logged anyway (`logging`) takes part in its round.
    func roundSetCounts(
        skipped: Set<UUID>, logging: UUID? = nil, setCount: (PlanExercise) -> Int
    ) -> [Int] {
        exercises.map {
            skipped.contains($0.routineSlotID) && $0.routineSlotID != logging ? 0 : setCount($0)
        }
    }

    /// Where a jump to this block as a whole lands: the exercise whose set is
    /// next in the superset's current round, or the first exercise not skipped
    /// when every set is done.
    func jumpTarget(
        skipped: Set<UUID>, setCount: (PlanExercise) -> Int,
        isComplete: (PlanExercise, Int) -> Bool
    ) -> UUID? {
        if isSuperset,
            let next = SupersetRoundMath.nextLoggableSlot(
                setCounts: roundSetCounts(skipped: skipped, setCount: setCount),
                isComplete: { isComplete(exercises[$0], $1) })
        {
            return exercises[next.exercise].routineSlotID
        }
        return (exercises.first { !skipped.contains($0.routineSlotID) } ?? exercises.first)?
            .routineSlotID
    }
}
