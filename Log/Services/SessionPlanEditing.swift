import SwiftUI

// ======================================================
// MARK: - Full plan edits in an active workout (P4)
// ======================================================
//
// Three layers, one rule (`SessionPrescription.effective`):
//
//   1. **base**: the plan the session started the slot with (snapshots,
//      frozen in `SessionPlan.basePlan`). Never written by an edit, so what
//      changed since the start stays recoverable for Save Routine Changes.
//   2. **edited plan**: the complete prescription the full editor last
//      committed (`SessionPlan.editedPlan`). When present it replaces the base
//      as the plan the quick edits lie over.
//   3. **quick edits**: `SessionPlan`'s own fields. A commit from the full
//      editor sets them to the committed values, so afterwards a quick field
//      wins only if the user changed it *after* that commit.
//
// The full editor is seeded with the effective plan and commits a whole plan,
// so neither editor can drop what the other changed.

/// The full editor's last committed plan, persisted with the session plan.
struct SessionEditedPlan: Codable, Equatable {
    /// Nil only when the stored value could not be read; the slot then keeps
    /// its quick edits over the base.
    var prescription: AlternativePrescriptionPayload?

    init(_ prescription: AlternativePrescriptionPayload) {
        self.prescription = prescription
    }

    private enum CodingKeys: String, CodingKey { case prescription }

    /// Never throws, for the reason `SessionBasePlan` gives: a throw would cost
    /// the slot its whole session plan.
    init(from decoder: Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        prescription = (try? c?.decodeIfPresent(
            AlternativePrescriptionPayload.self, forKey: .prescription)) ?? nil
    }
}

// MARK: - Reading the effective plan

/// What the live screen reads. Each accessor returns that part of
/// `SessionPrescription.effective` without building the whole prescription,
/// because set rows call them on every render. `SessionPlanEditingTests` pins
/// that they agree with it.
extension SessionPrescription {

    static func warmupSteps(
        session: SessionPlan?, exercise: PlanExercise
    ) -> [WarmupStepSnapshot] {
        session?.editedPlan?.prescription?.warmupSteps ?? exercise.warmupStepsSnapshot
    }

    static func techniques(
        session: SessionPlan?, exercise: PlanExercise
    ) -> [TechniquePlanSnapshot] {
        session?.editedPlan?.prescription?.techniques ?? exercise.techniquePlansSnapshot
    }

    /// The effort fields the quick RIR/RPE value lies over; pass them to
    /// `WorkoutEffortTargetResolver.effectiveFields`.
    static func effortBase(
        session: SessionPlan?, exercise: PlanExercise
    ) -> WorkoutEffortTargetResolver.Fields? {
        if let edited = session?.editedPlan?.prescription { return effortFields(of: edited) }
        return exercise.prescriptionSnapshot.map(WorkoutEffortTargetResolver.Fields.init(payload:))
    }

    static func cardioSegments(
        session: SessionPlan?, exercise: PlanExercise
    ) -> CardioSegmentPlan? {
        // An edited plan answers even with "none", so removed segments don't
        // come back from the base.
        if let edited = session?.editedPlan?.prescription { return edited.cardioSegments }
        return SessionPlanResolver.plannedCardioSegments(
            sessionPlan: session, snapshot: exercise.prescriptionSnapshot)
    }

    /// The snapshot `SessionPlanResolver` may fall back to. Every session plan
    /// starts as a copy of the base, so a nil field on one means "cleared";
    /// falling back to the base would bring the cleared value back.
    static func fallbackSnapshot(
        session: SessionPlan?, exercise: PlanExercise
    ) -> PrescriptionSnapshotPayload? {
        session == nil ? exercise.prescriptionSnapshot : nil
    }

    /// Rest between sets. 0 when the session cleared a rest the base had, which
    /// also stops the set templates, built from the base, from supplying it.
    static func restBetweenSets(session: SessionPlan?, exercise: PlanExercise) -> Int? {
        let planned = SessionPlanResolver.plannedRestBetweenSets(
            sessionPlan: session,
            snapshot: fallbackSnapshot(session: session, exercise: exercise))
        if planned == nil, session != nil,
            (exercise.prescriptionSnapshot?.restSecondsBetweenSets ?? 0) > 0
        {
            return 0
        }
        return planned
    }

    static func workingSetCount(session: SessionPlan?, exercise: PlanExercise) -> Int {
        SessionPlanResolver.effectiveSetCount(
            sessionPlan: session,
            snapshot: fallbackSnapshot(session: session, exercise: exercise),
            resolvedTemplates: exercise.templates)
    }

    static func effortFields(
        of p: AlternativePrescriptionPayload
    ) -> WorkoutEffortTargetResolver.Fields {
        .init(
            effortModeRaw: p.effortModeRaw, rir: p.rir, rpe: p.rpe,
            rirStart: p.rirStart, rirEnd: p.rirEnd,
            rpeStart: p.rpeStart, rpeEnd: p.rpeEnd,
            customRIRTargetsRaw: EffortTargetList.encode(p.customRIRTargets ?? []),
            customRPETargetsRaw: EffortTargetList.encode(p.customRPETargets ?? []))
    }

    /// `prescription`'s values for the fields the quick editor owns.
    static func quickFields(of prescription: AlternativePrescriptionPayload) -> SessionPlan {
        var plan = SessionPlan()
        setQuickFields(of: prescription, on: &plan)
        return plan
    }

    private static func setQuickFields(
        of p: AlternativePrescriptionPayload, on plan: inout SessionPlan
    ) {
        plan.sets = p.sets
        plan.repMin = p.repMin
        plan.repMax = p.repMax
        plan.restSecondsBetweenSets = p.restSecondsBetweenSets
        plan.restSecondsAfterExercise = p.restSecondsAfterExercise
        plan.tempo = p.usesDuration ? nil : p.tempo
        plan.rir = p.rir
        plan.rpe = p.rpe
        plan.durationMinSeconds = p.durationMinSeconds
        plan.durationMaxSeconds = p.durationMaxSeconds
        plan.usesDuration = p.usesDuration
        plan.targetDistanceMeters = p.targetDistanceMeters
        plan.targetDistanceUnitRaw = p.targetDistanceUnitRaw
        plan.slotNotes = p.slotNotes
    }
}

// MARK: - What is already logged

/// A slot's logged work, as far as a plan edit must respect it.
struct LoggedSlotSets: Equatable {
    /// `SetLog.indexInExercise` of every logged parent row: working sets from
    /// 0, warm-up steps as `-(order + 1)`.
    var rows: Set<Int> = []
    /// Working-set index → logged drop numbers (1-based).
    var drops: [Int: Set<Int>] = [:]

    /// The fewest working sets that still show every logged one: the highest
    /// logged index, not the count, because set 4 can be logged alone.
    var minimumWorkingSets: Int {
        let highest = (rows.filter { $0 >= 0 } + setsWithDrops).max()
        return highest.map { $0 + 1 } ?? 0
    }

    var warmupOrders: Set<Int> {
        Set(rows.filter { $0 < 0 }.map { -$0 - 1 })
    }

    var setsWithDrops: [Int] {
        drops.filter { !$0.value.isEmpty }.keys.sorted()
    }
}

/// Why a full edit was refused.
enum PlanEditViolation: Equatable {
    case belowLoggedSets(minimum: Int)
    /// These logged warm-up steps (by `order`) were removed, moved or changed.
    case loggedWarmupsChanged(orders: [Int])
    /// These working sets have logged drops the new plan has no place for.
    case loggedDropsLost(sets: [Int])
}

struct PlanEditRejection: Error, Equatable {
    var violations: [PlanEditViolation]

    /// What the user reads when Save is refused.
    var message: String {
        let reasons = violations.map { violation -> String in
            switch violation {
            case .belowLoggedSets(let minimum):
                return String(localized: "Set \(minimum) is logged, so it has to stay in the plan.")
            case .loggedWarmupsChanged:
                return PlanEditLimits.warmupReason
            case .loggedDropsLost:
                return PlanEditLimits.dropsReason
            }
        }
        return reasons.joined(separator: "\n")
    }
}

// MARK: - Limits inside the editors

/// What the shared prescription editors must not let the user do while the
/// plan belongs to a running workout. Set only by `SessionPrescriptionEditor`;
/// nil (the routine and alternative editors) means no limits.
///
/// `commitEdit` is what enforces the rules. This only keeps the user from
/// building a plan it would refuse.
struct PlanEditLimits {
    var logged: LoggedSlotSets
    var templates: [PlanSetTemplate]

    static var warmupReason: String {
        String(localized: "Logged warm-up steps can’t be changed, moved or deleted. Undo them first.")
    }
    static var dropsReason: String {
        String(localized: "Logged drops use this drop set. Undo them to remove it or its sets.")
    }

    func setCount(_ sets: Int?) -> Int {
        if let sets, sets > 0 { return sets }
        return max(1, templates.count)
    }

    /// Steps up to the last logged one keep their positions, because a warm-up
    /// log knows only its step's position.
    func isWarmupPositionLocked(_ order: Int) -> Bool {
        logged.warmupOrders.max().map { order <= $0 } ?? false
    }

    /// The first position an unlogged step may move to.
    var firstFreeWarmupPosition: Int { (logged.warmupOrders.max() ?? -1) + 1 }

    func allowedSetCounts(
        techniques: [TechniquePlanSnapshot], sets: Int?
    ) -> ClosedRange<Int> {
        SessionPrescription.allowedSetCounts(
            techniques: techniques, current: setCount(sets), templates: templates, logged: logged)
    }

    /// The sets whose logged drops belong to `technique`.
    func setsDepending(
        on technique: TechniquePlanSnapshot, in techniques: [TechniquePlanSnapshot], sets: Int?
    ) -> Set<Int> {
        guard technique.type == .dropset else { return [] }
        return Set(logged.setsWithDrops.filter {
            TechniqueTargeting.dropset(
                in: techniques, for: $0, setCount: setCount(sets), templates: templates) == technique
        })
    }

    func minimumDrops(for sets: Set<Int>) -> Int {
        max(1, sets.compactMap { logged.drops[$0]?.max() }.max() ?? 1)
    }

    /// Names the set of a "last set" drop set whose drops are logged, so adding
    /// sets in the editor leaves it where it was performed.
    func pinningLoggedDropSets(
        in techniques: [TechniquePlanSnapshot], sets: Int?
    ) -> [TechniquePlanSnapshot] {
        techniques.map { technique in
            let dependent = setsDepending(on: technique, in: techniques, sets: sets)
            guard !dependent.isEmpty, technique.appliesToSetIndices.isEmpty,
                technique.appliesTo == .lastWorkingSet
            else { return technique }
            var pinned = technique
            pinned.appliesToSetIndicesRaw = dependent.sorted().map(String.init)
                .joined(separator: ",")
            return pinned
        }
    }
}

private struct PlanEditLimitsKey: EnvironmentKey {
    static let defaultValue: PlanEditLimits? = nil
}

extension EnvironmentValues {
    var planEditLimits: PlanEditLimits? {
        get { self[PlanEditLimitsKey.self] }
        set { self[PlanEditLimitsKey.self] = newValue }
    }
}

// MARK: - Technique targeting

/// Which working set a technique applies to. The live rows and the edit
/// validation share this, so a drop set the validator calls safe is one the
/// screen still shows.
enum TechniqueTargeting {
    static func applies(
        _ technique: TechniquePlanSnapshot, to setIndex: Int,
        setCount: Int, templates: [PlanSetTemplate]
    ) -> Bool {
        let indices = technique.appliesToSetIndices
        if !indices.isEmpty { return indices.contains(setIndex) }
        func isWorking(_ i: Int) -> Bool {
            (templates[safe: i]?.kind ?? .working) == .working
        }
        switch technique.appliesTo {
        case .lastWorkingSet:
            return setIndex == ((0..<max(0, setCount)).last(where: isWorking) ?? setCount - 1)
        case .allWorkingSets:
            return isWorking(setIndex)
        case .setNumber(let n):
            return setIndex == n - 1
        }
    }

    static func dropset(
        in techniques: [TechniquePlanSnapshot], for setIndex: Int,
        setCount: Int, templates: [PlanSetTemplate]
    ) -> TechniquePlanSnapshot? {
        techniques.first {
            $0.type == .dropset
                && applies($0, to: setIndex, setCount: setCount, templates: templates)
        }
    }
}

// MARK: - Committing a full edit

extension SessionPrescription {

    /// Stores the full editor's plan on `session`, or throws
    /// `PlanEditRejection` and changes nothing. The base is never written, and
    /// neither is anything logged.
    ///
    /// A plan equal to the base clears `editedPlan`: undoing every change
    /// leaves no edit behind.
    static func commitEdit(
        _ edited: AlternativePrescriptionPayload,
        to session: inout SessionPlan,
        exercise: PlanExercise, logged: LoggedSlotSets
    ) throws {
        let new = edited.normalized()
        let violations = violations(
            from: effective(session: session, exercise: exercise), to: new,
            templates: exercise.templates, logged: logged)
        guard violations.isEmpty else { throw PlanEditRejection(violations: violations) }

        let base = SlotPlanBundle.switchTimePlan(of: exercise)
        let baseline = SlotPlanBundle.sessionBaseline(of: exercise)
        setQuickFields(of: new, on: &session)
        // The base may hold untrimmed text the payload normalized. Keep its
        // spelling where the value is the same, or it would read as an edit.
        if new.tempo == SlotAlternatives.trimmedOrNil(baseline.tempo) {
            session.tempo = baseline.tempo
        }
        if new.slotNotes == base.slotNotes { session.slotNotes = baseline.slotNotes }

        if new == base {
            session.editedPlan = nil
            session.cardioSegmentsData = exercise.prescriptionSnapshot?.cardioSegmentsData
        } else {
            session.editedPlan = SessionEditedPlan(new)
            session.cardioSegmentsData = new.cardioSegments.flatMap {
                try? JSONEncoder().encode($0)
            }
        }
    }

    /// What changing `old` to `new` would break for the logged sets.
    ///
    /// Warm-up logs know only their step's position, so a logged step must stay
    /// exactly as it is; unlogged steps after it are free.
    static func violations(
        from old: AlternativePrescriptionPayload,
        to new: AlternativePrescriptionPayload,
        templates: [PlanSetTemplate], logged: LoggedSlotSets
    ) -> [PlanEditViolation] {
        func setCount(_ p: AlternativePrescriptionPayload) -> Int {
            if let sets = p.sets, sets > 0 { return sets }
            return max(1, templates.count)
        }
        var result: [PlanEditViolation] = []

        let oldCount = setCount(old)
        let newCount = setCount(new)
        if newCount < logged.minimumWorkingSets {
            result.append(.belowLoggedSets(minimum: logged.minimumWorkingSets))
        }

        let changedWarmups = logged.warmupOrders.filter { order in
            let before = old.warmupSteps.filter { $0.order == order }
            // Nothing to protect when the step is already gone.
            return !before.isEmpty && new.warmupSteps.filter { $0.order == order } != before
        }
        if !changedWarmups.isEmpty {
            result.append(.loggedWarmupsChanged(orders: changedWarmups.sorted()))
        }

        let lostDrops = logged.setsWithDrops.filter { set in
            guard TechniqueTargeting.dropset(
                in: old.techniques, for: set, setCount: oldCount, templates: templates) != nil
            else { return false }
            guard let drop = TechniqueTargeting.dropset(
                in: new.techniques, for: set, setCount: newCount, templates: templates)
            else { return true }
            return max(1, drop.dropCount ?? 1) < (logged.drops[set]?.max() ?? 0)
        }
        if !lostDrops.isEmpty { result.append(.loggedDropsLost(sets: lostDrops)) }
        return result
    }

    /// The set counts the quick editor may offer. The lower bound is the
    /// highest logged set; 0 (unset) only when none is logged. A drop set that
    /// follows the *last* set also stops the count from growing once its drops
    /// are logged, because it would move away from them.
    static func allowedSetCounts(
        session: SessionPlan?, exercise: PlanExercise, logged: LoggedSlotSets
    ) -> ClosedRange<Int> {
        allowedSetCounts(
            techniques: techniques(session: session, exercise: exercise),
            current: workingSetCount(session: session, exercise: exercise),
            templates: exercise.templates, logged: logged)
    }

    static func allowedSetCounts(
        techniques: [TechniquePlanSnapshot], current: Int,
        templates: [PlanSetTemplate], logged: LoggedSlotSets, limit: Int = 20
    ) -> ClosedRange<Int> {
        let lower = logged.minimumWorkingSets
        guard !logged.setsWithDrops.isEmpty else { return lower...max(lower, limit) }

        func dropsStay(_ count: Int) -> Bool {
            logged.setsWithDrops.allSatisfy { set in
                func drop(_ n: Int) -> TechniquePlanSnapshot? {
                    TechniqueTargeting.dropset(
                        in: techniques, for: set, setCount: n, templates: templates)
                }
                return drop(current) == nil || drop(count) == drop(current)
            }
        }
        var low = current
        while low > lower, dropsStay(low - 1) { low -= 1 }
        var high = current
        while high < limit, dropsStay(high + 1) { high += 1 }
        return max(low, lower)...max(high, lower)
    }
}

// MARK: - What Keep Current Plan would remove

/// A part of the plan the user can lose, in display order.
enum PlanPart: CaseIterable, Equatable {
    case reps, duration, distance, cardioPlan, effort, tempo, warmups, techniques, notes

    var title: String {
        switch self {
        case .reps: return String(localized: "Reps")
        case .duration: return String(localized: "Duration")
        case .distance: return String(localized: "Target distance")
        case .cardioPlan: return String(localized: "Cardio Plan")
        case .effort: return String(localized: "Effort")
        case .tempo: return String(localized: "Tempo")
        case .warmups: return String(localized: "Warmup")
        case .techniques: return String(localized: "Techniques")
        case .notes: return String(localized: "Plan notes")
        }
    }
}

extension SessionPrescription {

    /// The parts of the slot's effective plan that Keep Current Plan can't
    /// carry to the new exercise. Found by running the real switch on a copy
    /// and comparing, so it can't disagree with what the switch then does.
    static func partsLostByKeeping(
        exercise: PlanExercise, session: SessionPlan?,
        oldMode: TrackingMode, newMode: TrackingMode, newEquipment: String?
    ) -> [PlanPart] {
        let outcome = ExerciseSwitchPlanAdapter.outcome(
            choice: .keepCurrentPlan, current: session,
            oldMode: oldMode, newMode: newMode, resetSource: .init())
        var switched = exercise
        applySwitchSnapshots(
            to: &switched, outcome: outcome, previousSession: session,
            equipment: newEquipment, setupNotes: nil, usesDuration: newMode.usesDuration)
        let before = effective(session: session, exercise: exercise)
        let after = SlotPlanBundle.switchTimePlan(of: switched)

        // Values the old exercise's mode never showed aren't the user's to
        // lose, so each part is considered only where it was usable.
        let timed = oldMode.usesDuration
        let cardio = oldMode == .cardio
        return PlanPart.allCases.filter { part in
            switch part {
            case .reps:
                return !timed && (before.repMin != nil || before.repMax != nil)
                    && (before.repMin, before.repMax) != (after.repMin, after.repMax)
            case .duration:
                return timed
                    && (before.durationMinSeconds != nil || before.durationMaxSeconds != nil)
                    && (before.durationMinSeconds, before.durationMaxSeconds)
                        != (after.durationMinSeconds, after.durationMaxSeconds)
            case .distance:
                return cardio && before.targetDistanceMeters != nil
                    && after.targetDistanceMeters != before.targetDistanceMeters
            case .cardioPlan:
                return cardio && before.cardioSegments != nil
                    && after.cardioSegments != before.cardioSegments
            case .effort:
                let fields = effortFields(of: before)
                return !cardio && WorkoutEffortTargetResolver.effortMode(for: fields) != .none
                    && effortFields(of: after) != fields
            case .tempo:
                return !timed && before.tempo != nil && after.tempo != before.tempo
            case .warmups:
                return !cardio && !before.warmupSteps.isEmpty
                    && after.warmupSteps != before.warmupSteps
            case .techniques:
                return !cardio && before.techniques.contains { !after.techniques.contains($0) }
            case .notes:
                return before.slotNotes != nil && after.slotNotes != before.slotNotes
            }
        }
    }

    /// The line the Keep / Reset choice shows, or nil when Keep loses nothing
    /// and leaves nothing to check.
    /// - Parameter keepsWarmupWeights: fixed warm-up weights chosen for the old
    ///   exercise would carry over.
    static func keepMessage(
        for parts: [PlanPart], keepsWarmupWeights: Bool = false
    ) -> String? {
        var lines: [String] = []
        if !parts.isEmpty {
            let list = parts.map(\.title).joined(separator: ", ")
            lines.append(
                String(localized: "Keeping the current plan won’t carry over: \(list)."))
        }
        if keepsWarmupWeights {
            lines.append(String(localized: "Check the warm-up weights after switching."))
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    // MARK: Save Routine Changes

    /// The session plan Save Routine Changes may offer (until P8 it writes
    /// only the quick fields).
    ///
    /// Changing to, from or within a progression or per-set targets in the full
    /// editor also changes the single RIR/RPE. Writing only that half would
    /// leave the routine with a mixed effort target, so it is held back.
    static func routineOffer(_ session: SessionPlan?, for exercise: PlanExercise) -> SessionPlan? {
        guard var plan = session, let edited = plan.editedPlan?.prescription else { return session }
        let base = SlotPlanBundle.switchTimePlan(of: exercise)
        func perSet(_ p: AlternativePrescriptionPayload) -> Bool {
            let mode = WorkoutEffortTargetResolver.effortMode(for: effortFields(of: p))
            return mode == .progression || mode == .custom
        }
        if perSet(base) || perSet(edited) {
            let baseline = SlotPlanBundle.sessionBaseline(of: exercise)
            plan.rir = baseline.rir
            plan.rpe = baseline.rpe
        }
        return plan
    }
}
