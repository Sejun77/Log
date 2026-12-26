import Foundation
import SwiftData

// ======================================================
// MARK: - Session prescription (P2)
// ======================================================
//
// Every exercise in an active workout has two layers of plan:
//
//   * the **base**: the complete prescription the session started the slot
//     with (at workout start, or at its last exercise switch): every field of
//     `AlternativePrescriptionPayload`, including warm-ups, techniques, effort
//     mode and progression, custom per-set targets and cardio segments, plus
//     the slot's set templates. In memory it lives in the `PlanExercise`
//     snapshots, which only the start freeze and a switch ever write.
//   * the **quick edits**: `SessionPlan`'s own fields, which the Edit Plan
//     sheet changes.
//
// The slot's **effective** prescription is `SlotPlanBundle.overlaying` of the
// two: a quick-edit field the user changed wins, every other field comes from
// the base. That function is already the definition Save Routine Changes uses,
// so there is one rule, not two, and the two layers cannot disagree.
//
// Before P2 only the quick edits were persisted. On a cold resume an
// unswitched slot's base was re-read from the **live routine**, so a routine
// edited during a workout changed that workout's warm-ups, techniques, effort
// progression and set templates. Now the base is frozen into
// `SessionPlan.basePlan` and persisted with the rest of the session plan in
// `AppState.sessionPlansJSON`; resume restores it over whatever the routine
// now says. A session saved by an earlier build has no base, keeps the
// existing resume behavior, and is frozen from it on its first resume.

/// A `PlanSetTemplate`, persistable.
struct SessionSetTemplate: Codable, Equatable {
    var id: String
    var kindRaw: String
    var targetReps: Int
    var targetWeight: Int?
    var restSecondsAfter: Int?
    var durationSeconds: Int?

    init(_ template: PlanSetTemplate) {
        id = template.id
        kindRaw = template.kind.rawValue
        targetReps = template.targetReps
        targetWeight = template.targetWeight
        restSecondsAfter = template.restSecondsAfter
        durationSeconds = template.durationSeconds
    }

    var planTemplate: PlanSetTemplate {
        PlanSetTemplate(
            id: id, kind: SetKind(rawValue: kindRaw) ?? .working,
            targetReps: targetReps, targetWeight: targetWeight,
            restSecondsAfter: restSecondsAfter, durationSeconds: durationSeconds)
    }
}

/// The frozen base of one active slot. See the file comment.
struct SessionBasePlan: Codable, Equatable {
    /// `SlotPlanBundle.switchTimePlan` of the slot. Nil only when the stored
    /// value could not be read, and then nothing is restored.
    var prescription: AlternativePrescriptionPayload?
    /// False when the slot had no prescription snapshot (a slot without a
    /// `SlotPrescription`), so a restore doesn't invent an empty one.
    var hasPrescriptionSnapshot: Bool
    /// Nil when unreadable; the resumed plan's templates are then kept.
    var templates: [SessionSetTemplate]?

    init(
        prescription: AlternativePrescriptionPayload?,
        hasPrescriptionSnapshot: Bool, templates: [SessionSetTemplate]?
    ) {
        self.prescription = prescription
        self.hasPrescriptionSnapshot = hasPrescriptionSnapshot
        self.templates = templates
    }

    private enum CodingKeys: String, CodingKey {
        case prescription, hasPrescriptionSnapshot, templates
    }

    /// Never throws. `SessionPlan` decodes this with `decodeIfPresent`, and a
    /// throw there would cost the slot its whole session plan, quick edits
    /// included; an unreadable part reads as nil and is simply not restored.
    init(from decoder: Decoder) throws {
        let c = try? decoder.container(keyedBy: CodingKeys.self)
        prescription = (try? c?.decodeIfPresent(
            AlternativePrescriptionPayload.self, forKey: .prescription)) ?? nil
        hasPrescriptionSnapshot = (try? c?.decodeIfPresent(
            Bool.self, forKey: .hasPrescriptionSnapshot)) ?? true
        templates = (try? c?.decodeIfPresent(
            [SessionSetTemplate].self, forKey: .templates)) ?? nil
    }
}

enum SessionPrescription {

    // MARK: Base

    /// The slot's current base, as the start freeze or a switch left it.
    ///
    /// Tempo and the slot note are stored exactly as the snapshots hold them,
    /// not as `switchTimePlan` normalizes them (trimmed tempo, whitespace-only
    /// note as nil), so a restore reproduces the snapshots exactly and the
    /// quick-edit comparison (`sessionPlanHasEdits`) sees no phantom edit.
    static func capture(_ exercise: PlanExercise) -> SessionBasePlan {
        var prescription = SlotPlanBundle.switchTimePlan(of: exercise)
        prescription.tempo = exercise.prescriptionSnapshot?.tempo
        prescription.slotNotes = exercise.templateNotesSnapshot
        return SessionBasePlan(
            prescription: prescription,
            hasPrescriptionSnapshot: exercise.prescriptionSnapshot != nil,
            templates: exercise.templates.map(SessionSetTemplate.init))
    }

    /// Writes `base` back into the slot's snapshots and templates.
    ///
    /// Equipment and setup notes are definition-level (they come from the
    /// `Exercise`, not the plan), so the resumed values are kept.
    static func restore(_ base: SessionBasePlan, into exercise: inout PlanExercise) {
        guard let p = base.prescription else { return }
        if base.hasPrescriptionSnapshot {
            let current = exercise.prescriptionSnapshot
            exercise.prescriptionSnapshot = PrescriptionSnapshotPayload(
                sets: p.sets, repMin: p.repMin, repMax: p.repMax,
                restSecondsBetweenSets: p.restSecondsBetweenSets,
                restSecondsAfterExercise: p.restSecondsAfterExercise,
                rir: p.rir, rpe: p.rpe, tempo: p.tempo,
                effortModeRaw: p.effortModeRaw,
                rirStart: p.rirStart, rirEnd: p.rirEnd,
                rpeStart: p.rpeStart, rpeEnd: p.rpeEnd,
                customRIRTargetsRaw: EffortTargetList.encode(p.customRIRTargets ?? []),
                customRPETargetsRaw: EffortTargetList.encode(p.customRPETargets ?? []),
                durationMinSeconds: p.durationMinSeconds,
                durationMaxSeconds: p.durationMaxSeconds,
                usesDuration: p.usesDuration,
                targetDistanceMeters: p.targetDistanceMeters,
                targetDistanceUnitRaw: p.targetDistanceUnitRaw,
                cardioSegmentsData: p.cardioSegments.flatMap {
                    try? JSONEncoder().encode($0)
                },
                equipment: current?.equipment,
                setupNotes: current?.setupNotes)
        } else {
            exercise.prescriptionSnapshot = nil
        }
        exercise.warmupStepsSnapshot = p.warmupSteps
        exercise.techniquePlansSnapshot = p.techniques
        exercise.templateNotesSnapshot = p.slotNotes
        if let templates = base.templates {
            exercise.templates = templates.map(\.planTemplate)
        }
    }

    /// For each slot: restore its frozen base, or freeze one when it has none
    /// (a new workout, or a session saved by an earlier build). Returns true
    /// when something was frozen, which then needs persisting once.
    ///
    /// Every slot must already have a `SessionPlan` (`initializeSessionPlans`).
    static func freezeOrRestore(
        plan: inout WorkoutPlan, sessionPlans: inout [UUID: SessionPlan]
    ) -> Bool {
        var froze = false
        for bi in plan.blocks.indices {
            for ei in plan.blocks[bi].exercises.indices {
                let slotID = plan.blocks[bi].exercises[ei].routineSlotID
                guard var session = sessionPlans[slotID] else { continue }
                if let base = session.basePlan, base.prescription != nil {
                    restore(base, into: &plan.blocks[bi].exercises[ei])
                } else {
                    session.basePlan = capture(plan.blocks[bi].exercises[ei])
                    sessionPlans[slotID] = session
                    froze = true
                }
            }
        }
        return froze
    }

    // MARK: Effective prescription

    /// The slot's complete effective prescription: the quick edits laid over
    /// the full editor's plan, or over the base when there is none (P4; see
    /// `SessionPlanEditing.swift`), by the same rule Save Routine Changes uses.
    static func effective(
        session: SessionPlan?, exercise: PlanExercise
    ) -> AlternativePrescriptionPayload {
        effective(
            session: session, start: SlotPlanBundle.switchTimePlan(of: exercise),
            startFields: SlotPlanBundle.sessionBaseline(of: exercise))
    }

    /// The same, from the slot's starting plan (`switchTimePlan`) and its
    /// quick fields (`sessionBaseline`).
    static func effective(
        session: SessionPlan?, start: AlternativePrescriptionPayload, startFields: SessionPlan
    ) -> AlternativePrescriptionPayload {
        guard let session else { return start }
        let edited = session.editedPlan?.prescription
        let base = edited ?? start
        let baseline = edited.map(quickFields(of:)) ?? startFields
        var result = SlotPlanBundle.overlaying(session, over: baseline, onto: base)

        // A quick RIR/RPE change over a slot whose stored mode says "none" is a
        // single target, as the live rows show it; without this History would
        // record the value under a mode that hides it.
        if session.rir != baseline.rir || session.rpe != baseline.rpe {
            let fields = WorkoutEffortTargetResolver.effectiveFields(
                snapshot: effortFields(of: base), sessionRIR: session.rir, sessionRPE: session.rpe)
            switch WorkoutEffortTargetResolver.effortMode(for: fields) {
            case .progression, .custom: break
            case .single, .none:
                result.effortModeRaw = fields.effortModeRaw
                result.rirStart = nil
                result.rirEnd = nil
                result.rpeStart = nil
                result.rpeEnd = nil
                result.customRIRTargets = nil
                result.customRPETargets = nil
            }
        }
        return result
    }

    /// `exercise` with its snapshots rewritten to the effective prescription.
    /// Templates, equipment and setup notes are kept.
    static func effectiveExercise(
        _ exercise: PlanExercise, session: SessionPlan?
    ) -> PlanExercise {
        let base = SlotPlanBundle.switchTimePlan(of: exercise)
        let effective = effective(session: session, exercise: exercise)
        // A slot without a prescription gets one only if the session gave it
        // prescription values; a notes-only edit doesn't invent an empty one.
        var withoutNotes = effective
        withoutNotes.slotNotes = base.slotNotes
        let needsSnapshot = exercise.prescriptionSnapshot != nil || withoutNotes != base
        var final = exercise
        restore(
            SessionBasePlan(
                prescription: effective, hasPrescriptionSnapshot: needsSnapshot,
                templates: nil),
            into: &final)
        return final
    }

    // MARK: Persistence

    /// Why a persist failed. The two need different handling: an encoding
    /// failure wrote nothing and recurs until the plans change; a save failure
    /// left the new JSON pending in the context and may succeed on a retry.
    enum PersistError: Error {
        case encoding(Error)
        case save(Error)
    }

    static func encode(_ plans: [UUID: SessionPlan]) throws -> String {
        let keyed = Dictionary(uniqueKeysWithValues: plans.map { ($0.key.uuidString, $0.value) })
        do {
            let data = try JSONEncoder().encode(keyed)
            return String(decoding: data, as: UTF8.self)
        } catch {
            throw PersistError.encoding(error)
        }
    }

    /// Decodes each slot independently, so one unreadable entry costs only that
    /// slot (which then falls back to the routine-built plan) rather than every
    /// slot's session edits. Unknown and invalid slot IDs are ignored.
    static func decode(_ json: String?, validSlotIDs: Set<UUID>) -> [UUID: SessionPlan] {
        guard let data = json?.data(using: .utf8),
            let entries = try? JSONDecoder().decode([String: FailableSessionPlan].self, from: data)
        else { return [:] }
        var result: [UUID: SessionPlan] = [:]
        for (key, entry) in entries {
            guard let id = UUID(uuidString: key), validSlotIDs.contains(id),
                let plan = entry.plan
            else { continue }
            result[id] = plan
        }
        return result
    }

    /// Writes the session plans to `AppState` and saves.
    ///
    /// An encoding failure throws **before** anything is written, so the
    /// previously persisted plans stay as they were instead of being replaced
    /// with nothing. A failed save is not rolled back: the change stays pending
    /// in the context for the next save, and the in-memory plans, which are
    /// what every later persist re-encodes in full, are untouched.
    @MainActor
    static func persist(
        _ plans: [UUID: SessionPlan], in ctx: ModelContext,
        save: ModelContextSave.Save = ModelContextSave.live
    ) throws {
        let json = try encode(plans)
        let appState = BootstrapRoot.fetchOrCreateAppState(in: ctx)
        appState.sessionPlansJSON = json
        do {
            try save(ctx)
        } catch {
            throw PersistError.save(error)
        }
    }

    /// `persist`, recording the outcome in `state` (P2.1). Returns whether
    /// the plans are now stored. Never throws: the caller shows `state`.
    @MainActor
    @discardableResult
    static func persist(
        _ plans: [UUID: SessionPlan], in ctx: ModelContext,
        state: inout SessionPlanSaveState,
        save: ModelContextSave.Save = ModelContextSave.live
    ) -> Bool {
        do {
            try persist(plans, in: ctx, save: save)
            state.failure = nil
            return true
        } catch let error as PersistError {
            switch error {
            case .encoding(let e):
                state.failure = .encoding
                print("[ActiveWorkout] session plans could not be encoded: \(e)")
            case .save(let e):
                state.failure = .save
                print("[ActiveWorkout] saving session plans failed: \(e)")
            }
            return false
        } catch {
            state.failure = .save
            print("[ActiveWorkout] saving session plans failed: \(error)")
            return false
        }
    }

    private struct FailableSessionPlan: Decodable {
        let plan: SessionPlan?
        init(from decoder: Decoder) throws {
            plan = try? SessionPlan(from: decoder)
        }
    }
}

// ======================================================
// MARK: - Save state (P2.1)
// ======================================================

/// Whether the in-memory session plans are known to be stored.
///
/// The in-memory plans are always the user's latest; this only says whether
/// the store has caught up with them. While `isUnsaved`, the store still holds
/// the last successfully persisted plans (an encoding failure writes nothing;
/// a failed save is never committed), and the Active Workout screen shows a
/// banner with Retry until a persist succeeds. A retry always re-encodes the
/// in-memory plans in full, so it also recovers a pending write that another
/// operation's rollback discarded.
///
/// Conservative by design: an unrelated save elsewhere can commit a pending
/// JSON without this knowing, so it may still say unsaved when the store has
/// in fact caught up, never the reverse.
struct SessionPlanSaveState: Equatable {
    enum Failure: Equatable {
        /// The plans couldn't be encoded (e.g. a non-finite number). Nothing
        /// was written; a retry fails the same way until the plans change.
        case encoding
        /// The context save failed. The JSON stays pending in the context.
        case save
    }

    /// The plans' last persist failed.
    var failure: Failure?
    /// The exercise layout's last persist failed (P5): order, skips and
    /// position. Kept apart so the message and the retry match what is unsaved.
    var isLayoutUnsaved = false
    /// Sets logged or undone whose save failed, with their values. They are in
    /// neither the store nor the context: a retry writes them again
    /// (`SetLogWriter`), so none is ever stored twice.
    var pendingSets = PendingSets()

    var isUnsaved: Bool { failure != nil || isLayoutUnsaved || !pendingSets.isEmpty }

    /// What the unsaved banner says is not stored.
    var bannerTitle: String {
        if !pendingSets.isEmpty {
            return failure == nil && !isLayoutUnsaved
                ? String(localized: "Logged sets not saved")
                : String(localized: "Logged sets and other changes not saved")
        }
        switch (failure != nil, isLayoutUnsaved) {
        case (true, true):
            return String(localized: "Plan and exercise list changes not saved")
        case (false, true):
            return String(localized: "Exercise list changes not saved")
        default:
            return String(localized: "Plan changes not saved")
        }
    }

    /// For the console line when Save & Exit stops on unsaved plans.
    struct UnsavedError: Error {}

    /// What Save & Exit must do after retrying the persist: nil to proceed.
    /// A save failure means Save & Exit's own save fails too, so it is the
    /// existing Save & Exit failure. An encoding failure can't be fixed by
    /// retrying, so the user chooses between staying and leaving with the
    /// last saved plans.
    var saveAndExitBlocker: WorkoutExitFailure? {
        // Sets and the layout always encode, so only a save can have failed.
        if isLayoutUnsaved || !pendingSets.isEmpty { return .saveAndExit }
        switch failure {
        case nil: return nil
        case .save: return .saveAndExit
        case .encoding: return .sessionPlansNotSaved
        }
    }
}
