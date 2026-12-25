import Foundation

/// Phase 11.1 — moved out of `ActiveWorkoutView.swift` for behavior-preserving
/// file decomposition. Codable conformance, field shape, and computed
/// summaries are unchanged.
///
/// Session-scoped editable copy of a routine slot's prescription (in-memory
/// only). The active workout maintains one `SessionPlan` per
/// `routineSlotID` so the user can override the slot's planned values
/// for this session without mutating the underlying `RoutineExercise` /
/// `SlotPrescription` (the silent-mutation invariant from Phase 2).
///
/// Persisted via `AppState` to survive force-quit + cold-resume; the
/// Codable conformance is intentionally synthesized so field renames /
/// reorderings would be visible diffs.
struct SessionPlan: Codable, Equatable {
    var sets: Int?
    var repMin: Int?
    var repMax: Int?
    var restSecondsBetweenSets: Int?
    var restSecondsAfterExercise: Int?
    var tempo: String?
    var rir: Double?
    var rpe: Double?
    var durationMinSeconds: Int?
    var durationMaxSeconds: Int?
    var usesDuration: Bool = false
    // Cardio Slice 5 — the session's editable copy of the slot's target
    // distance. Optional, and `Codable` synthesis decodes an `Optional` with
    // `decodeIfPresent`, so a `SessionPlan` persisted by an earlier build
    // restores with nil rather than failing to decode.
    var targetDistanceMeters: Double? = nil
    var targetDistanceUnitRaw: String? = nil
    // Structured Cardio Slice 12D — the session's copy of the slot's segment
    // plan, held as the encoded payload for the same reasons
    // `PrescriptionSnapshotPayload.cardioSegmentsData` is (a plan this build
    // would normalize rides through untouched; the decode is tolerant and
    // happens at the read site).
    //
    // `Data` is `Codable` as base64, so this persists with the rest of the plan
    // through `AppState.sessionPlansJSON` and survives Save & Exit and a cold
    // resume. A `SessionPlan` persisted by an earlier build decodes with nil
    // here, because synthesized `Codable` reads an `Optional` with
    // `decodeIfPresent` — the same compatibility the Slice 5 target-distance
    // fields rely on.
    //
    // **Plan only.** Nothing here affects the aggregate duration / distance /
    // target-distance logic, the set count, or what a `SetLog` records; the
    // bout is still logged as one aggregate set (`STRUCTURED_CARDIO_DESIGN.md`
    // §2.6).
    var cardioSegmentsData: Data? = nil
    var slotNotes: String?

    /// Alternative Exercises Phase E — the slot's prepared alternatives, frozen
    /// at workout start (`ALTERNATIVE_EXERCISES_DESIGN.md` §4.2).
    ///
    /// **This is the session's copy, and the session must read no other.** The
    /// routine's `SlotPrescription.alternativesData` is the authoring truth; a
    /// routine edited while a workout is in flight must not rewrite what that
    /// workout has to offer, which is the same freeze rule the prescription
    /// snapshot already follows and the converse of non-negotiable rule 4.
    ///
    /// **Optional on purpose, and read through `alternatives` below.** A
    /// non-optional `[SlotAlternative] = []` would look equivalent but is not:
    /// synthesized `Decodable` calls `decode` — not `decodeIfPresent` — for a
    /// non-optional property *even when it has a default value*, so a
    /// `SessionPlan` persisted by any earlier build (none of which wrote this
    /// key) would fail to decode and take the user's whole in-session plan with
    /// it on resume. `Optional` decodes with `decodeIfPresent`, which is the
    /// same compatibility the Slice 5 target-distance fields and the Slice 12D
    /// `cardioSegmentsData` rely on.
    ///
    /// Persisted with the rest of the plan through `AppState.sessionPlansJSON`,
    /// so alternatives survive Save & Exit and a cold resume.
    var alternativesSnapshot: [SlotAlternative]? = nil

    /// **Provenance**, not exercise identity: the `SlotAlternative.id` of the
    /// prepared alternative whose plan this slot is running, or nil.
    ///
    /// Set only by the prepared-alternative action, and overwritten on every
    /// switch — so a later generic switch (Keep / Reset through "Choose
    /// another exercise…") clears it, and an exercise picked generically is
    /// never treated as prepared just because it also appears in
    /// `alternatives`. Update Routine reads it to decide whether the promoted
    /// exercise takes its prepared plan or the plan its switch produced.
    ///
    /// Optional, so synthesized `Codable` reads it with `decodeIfPresent`: a
    /// plan persisted by an earlier build restores with nil (a generic
    /// switch, which demotes the original losslessly either way). Persisted
    /// with the rest of the plan through `AppState.sessionPlansJSON`, so it
    /// survives Save & Exit and a cold resume.
    var appliedAlternativeID: UUID? = nil

    /// P2 — the slot's complete base prescription (warm-ups, techniques,
    /// effort mode and progression, custom targets, cardio segments, set
    /// templates), frozen at workout start and at each exercise switch so a
    /// cold resume restores it instead of re-reading the live routine. The
    /// fields above stay the quick-edit layer over it; see
    /// `SessionPrescription`.
    ///
    /// Optional, so synthesized `Codable` reads it with `decodeIfPresent`: a
    /// plan persisted by an earlier build restores with nil and keeps the
    /// existing resume behavior. `SessionBasePlan`'s decoder never throws, so
    /// an unreadable base can't cost the slot its quick edits.
    var basePlan: SessionBasePlan? = nil

    /// P4 — the complete plan the full editor last committed, or nil when it
    /// changed nothing. Kept apart from `basePlan`, which stays the plan the
    /// session started with; see `SessionPlanEditing.swift` for the layers.
    /// Optional and never-throwing for the same reasons as `basePlan`.
    var editedPlan: SessionEditedPlan? = nil

    /// The frozen alternatives, with one representation of "none".
    ///
    /// A nil column, a missing key (an older saved session) and an empty list
    /// all read as `[]` — the same rule `SlotPrescription.slotAlternatives`
    /// uses on the routine side, so no caller checks three states. Writing an
    /// empty list stores nil rather than an empty array, so a plan with no
    /// alternatives encodes exactly as it did before this field existed.
    var alternatives: [SlotAlternative] {
        get { alternativesSnapshot ?? [] }
        set { alternativesSnapshot = newValue.isEmpty ? nil : newValue }
    }

    /// The session's structured cardio plan, decoded, or nil when this slot has
    /// none.
    ///
    /// Same "one representation of no structure" rule as
    /// `SlotPrescription.structuredCardioPlan`: a nil payload, an empty plan,
    /// and an unreadable payload all read as nil, so no view checks three
    /// states and a corrupt payload costs the checklist rather than the
    /// session.
    var structuredCardioPlan: CardioSegmentPlan? {
        guard let cardioSegmentsData else { return nil }
        guard
            let plan = try? JSONDecoder().decode(
                CardioSegmentPlan.self, from: cardioSegmentsData),
            !plan.isEmpty
        else { return nil }
        return plan
    }

    /// The plan's target distance, validated, or nil when none is set.
    ///
    /// - Parameter displayUnit: the unit to render in — `AppSettings.distanceUnit`
    ///   at the call site. `targetDistanceUnitRaw` is stored for compatibility
    ///   but is not a display override.
    func targetDistance(displayUnit: DistanceUnit) -> CardioTargetDistance? {
        CardioTargetDistance(
            meters: targetDistanceMeters, displayUnit: displayUnit)
    }

    /// Line 1: sets + rep range (or duration range), plus the cardio distance
    /// target when one is set.
    ///
    /// The distance is appended rather than substituted: duration and distance
    /// are independent targets, so "1 sets · 1800s · 5 km" says both, and a
    /// cardio slot with only a distance target reads "1 sets · 5 km". Absent
    /// values contribute no segment — never a placeholder.
    ///
    /// - Parameter distanceUnit: the unit the target renders in. Required
    ///   rather than defaulted so this stays pure — the active-workout view
    ///   passes `AppSettings.distanceUnit`.
    func primarySummary(distanceUnit: DistanceUnit) -> String {
        // Every word here is localized (`String(localized:)` / the shared
        // copy namespaces) rather than an English literal joined into a
        // `String` — this summary is rendered verbatim, so a literal could
        // never translate. `secondarySummary` below always did this; the two
        // halves of the same plan line now agree.
        var parts: [String] = []
        // Always the plural key, including for one set: that is the exact
        // English this summary has always produced ("1 sets · 1800s · 5 km",
        // as the doc comment above records and `CardioTargetPropagationTests`
        // asserts), and Korean has no plural form to get wrong. Localizing it
        // was the fix; re-wording it was not in scope.
        if let s = sets { parts.append(String(localized: "\(s) sets")) }
        if usesDuration {
            if let lo = durationMinSeconds, let hi = durationMaxSeconds,
                lo != hi
            {
                parts.append(DurationDisplay.secondsRange(lo, hi))
            } else if let d = durationMaxSeconds ?? durationMinSeconds {
                parts.append(DurationDisplay.seconds(d))
            }
        } else {
            if let lo = repMin, let hi = repMax, lo != hi {
                parts.append(String(localized: "\(lo)–\(hi) reps"))
            } else if let r = repMax ?? repMin {
                parts.append(TechniqueSummaryCopy.reps(r))
            }
        }
        // Rendered in the caller's preferred unit, not the one stored beside
        // the target: the value is canonical meters, so the number is right
        // whichever unit renders it.
        if let distance = targetDistance(displayUnit: distanceUnit)?.displayText
        {
            parts.append(distance)
        }
        return parts.joined(separator: " · ")
    }

    /// The tempo value this plan may actually display/edit.
    ///
    /// Tempo describes eccentric/concentric rep phases, so it is meaningless
    /// for a duration-based exercise. Reading through this property (rather
    /// than `tempo` directly) makes every render site duration-safe in one
    /// place and, critically, suppresses **stale** tempo that older data — or
    /// a prescription that was later flipped to duration — may still carry.
    var effectiveTempo: String? {
        guard !usesDuration, let t = tempo, !t.isEmpty else { return nil }
        return t
    }

    /// Line 2: rest + effort + tempo. The effort segment is **injected** by the
    /// caller (`effortSummary`) so it can be mode-aware (None / Single /
    /// Progression) and snapshot-derived — this value type no longer assumes a
    /// single rir/rpe. Pass `nil` (e.g. autoreg `.none`, or mode `.none`) to omit
    /// the effort segment. Centralized formatting lives in
    /// `WorkoutEffortTargetResolver` / `EffortTargetResolver`.
    ///
    /// Tempo reads through `effectiveTempo`, so a duration-based slot never
    /// shows a tempo segment even if one is stored.
    func secondarySummary(effortSummary: String?) -> String {
        var parts: [String] = []
        if let r = restSecondsBetweenSets, r > 0 {
            parts.append(DurationDisplay.rest(r))
        }
        if let effortSummary, !effortSummary.isEmpty { parts.append(effortSummary) }
        if let t = effectiveTempo { parts.append(String(localized: "Tempo \(t)")) }
        return parts.joined(separator: " · ")
    }

    init() { self.usesDuration = false }

    /// - Parameter alternatives: the slot's frozen alternatives, from
    ///   `PlanExercise.alternativesSnapshot`. Defaulted so every existing call
    ///   site — the switch adapter's heal in `WorkoutResumeService`, the
    ///   dirty-check's "original" plan, the test fixtures — keeps producing
    ///   exactly the plan it produced before, with no alternatives.
    init(
        from snapshot: PrescriptionSnapshotPayload,
        notes: String?,
        alternatives: [SlotAlternative] = []
    ) {
        self.sets = snapshot.sets
        self.repMin = snapshot.repMin
        self.repMax = snapshot.repMax
        self.restSecondsBetweenSets = snapshot.restSecondsBetweenSets
        self.restSecondsAfterExercise = snapshot.restSecondsAfterExercise
        // Drop tempo carried by a duration-based snapshot at the ingest point,
        // so stale saved tempo can never re-enter the live session plan (and so
        // `sessionPlanHasEdits` doesn't report a phantom edit against it).
        self.tempo = snapshot.usesDuration ? nil : snapshot.tempo
        self.rir = snapshot.rir
        self.rpe = snapshot.rpe
        self.durationMinSeconds = snapshot.durationMinSeconds
        self.durationMaxSeconds = snapshot.durationMaxSeconds
        self.usesDuration = snapshot.usesDuration
        self.targetDistanceMeters = snapshot.targetDistanceMeters
        self.targetDistanceUnitRaw = snapshot.targetDistanceUnitRaw
        // Carried verbatim. Unlike tempo (dropped here when the snapshot is
        // duration-based) there is no stale-state case to filter: a snapshot
        // that carries segments came from a slot that had them, and the
        // checklist's own visibility gate is the slot's live tracking mode, not
        // this field.
        self.cardioSegmentsData = snapshot.cardioSegmentsData
        self.slotNotes = notes
        // Through the computed setter, so an empty list stores nil and a plan
        // with no alternatives encodes exactly as it did before Phase E.
        self.alternatives = alternatives
    }
}
