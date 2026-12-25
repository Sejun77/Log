import SwiftUI

// MARK: - Edit Session Plan Sheet

/// The quick editor for the common targets, applied as they change.
///
/// Everything else (warm-ups, techniques, effort progressions and per-set
/// targets, cardio segments) passes through it untouched and is edited in the
/// full editor it opens (`SessionPrescriptionEditor`), which has its own Cancel
/// and Save.
struct EditSessionPlanSheet: View {
    @Binding var plan: SessionPlan
    /// Slot-notes draft, owned by `ActiveWorkoutView`.
    ///
    /// Typing used to write straight through `plan` into that view's
    /// `sessionPlans` `@State`, so every character re-evaluated the whole
    /// active-workout body underneath this sheet. The draft is staged here and
    /// written into the plan only at a commit point. The controller lives in
    /// the parent so the sheet's `onDismiss` — which persists the session plans
    /// — can flush it even when the sheet is swiped away.
    var notes: TextDraftController
    /// Writes the pending draft into `plan.slotNotes`. Supplied by the parent;
    /// safe to call repeatedly (it no-ops when nothing is pending).
    var onCommitNotes: () -> Void
    /// Immutable session-snapshot effort fields for this slot (nil when the
    /// slot had no prescription). Drives whether the Intensity section offers
    /// an editable single override or a read-only progression/none summary —
    /// never read from the live routine template.
    var snapshotEffort: WorkoutEffortTargetResolver.Fields? = nil
    /// Cardio Slice 4 patch: hides the Intensity section. RIR is "reps in
    /// reserve" and the app's effort control is a single combined RIR/RPE
    /// field, so there is nothing in that section a cardio bout can answer —
    /// tempo is already hidden for duration slots. The underlying
    /// `plan.rir` / `plan.rpe` values are left untouched, so a slot switched
    /// back to a strength exercise still has its targets. Defaults to false,
    /// so every existing construction site is unaffected.
    var isCardio: Bool = false
    /// P4 — the set counts that keep every logged set and logged drop in the
    /// plan (`SessionPrescription.allowedSetCounts`).
    var allowedSetCounts: ClosedRange<Int> = 0...20
    /// Builds the full editor's draft from the slot's current plan; nil if it
    /// can't be opened.
    let makeFullDraft: () -> SessionPlanDraft?
    /// Commits the full editor's draft; throws when the plan is refused.
    let saveFullDraft: (SessionPlanDraft) throws -> Void
    @State private var fullDraft: SessionPlanDraft?
    @Environment(\.dismiss) private var dismiss

    /// Cardio Slice 8 patch: observable, so a Settings change re-renders this
    /// view. `AppSettings.distanceUnit` is a plain `UserDefaults` read and
    /// SwiftUI cannot see it — reading it in a `body` renders the right unit
    /// once and then never updates. See `AppSettings.distanceUnit`.
    @AppStorage(AppSettings.Keys.distanceIsMetric)
    private var distanceIsMetric: Bool = AppSettings.defaultDistanceIsMetric()

    @AppStorage(AppSettings.Keys.autoregMode)
    private var autoregModeRaw: String = AutoregMode.rir.rawValue

    private var autoregMode: AutoregMode {
        AutoregMode(rawValue: autoregModeRaw) ?? .rir
    }

    /// Effort mode of the session snapshot (`.none` when there's no snapshot).
    private var snapshotEffortMode: EffortMode {
        snapshotEffort.map { WorkoutEffortTargetResolver.effortMode(for: $0) }
            ?? .none
    }

    var body: some View {
        NavigationStack {
            Form {
                // Duration/rest use `DurationFieldRow` (preset strip + h/m/s
                // wheels) to match the routine prescription editor; the 6h /
                // 60m bounds are far past what a fixed-step stepper can reach.
                if plan.usesDuration {
                    Section("Duration") {
                        durationRow("Min", keyPath: \.durationMinSeconds)
                        durationRow("Max", keyPath: \.durationMaxSeconds)
                        // Cardio only. Duration and distance are independent
                        // targets — either, both, or neither is a valid cardio
                        // prescription — so the row sits with the duration it
                        // belongs beside rather than in a section of its own.
                        // A timed hold never sees it: "how far did you plank"
                        // has no answer.
                        if isCardio {
                            SessionTargetDistanceRow(
                                plan: $plan,
                                displayUnit: AppSettings.distanceUnit(
                                    isMetric: distanceIsMetric))
                        }
                    }
                } else {
                    Section("Reps") {
                        intStepperRow("Min", keyPath: \.repMin, range: 0...50)
                        intStepperRow("Max", keyPath: \.repMax, range: 0...50)
                    }
                }

                Section("Sets & Rest") {
                    intStepperRow("Sets", keyPath: \.sets, range: allowedSetCounts)
                    if allowedSetCounts.lowerBound > 0 {
                        LoggedSetsCaption()
                    }
                    if allowedSetCounts.upperBound < 20 {
                        Text("To add sets after a logged drop set, use Edit Full Plan.")
                            .font(.dsCaption)
                            .foregroundStyle(.secondary)
                    }
                    restRow("Rest between sets", keyPath: \.restSecondsBetweenSets)
                    restRow("Rest after exercise", keyPath: \.restSecondsAfterExercise)
                }

                // Cardio has neither an effort control nor a tempo, so the
                // whole section is omitted rather than left as an empty header.
                if !isCardio {
                    Section("Intensity") {
                        effortContent
                        // Tempo describes rep phases, so it is neither shown
                        // nor editable for a duration-based slot. Effort
                        // (RIR/RPE) stays for strength and timed holds — it
                        // applies to both of those tracking types.
                        if !plan.usesDuration {
                            TempoEditorView(tempo: $plan.tempo)
                        }
                    }
                }

                Section("Notes") {
                    // Starts three lines tall and grows from there, like Session
                    // Notes: the Form does all the scrolling, with no second
                    // scroll view inside it.
                    DraftNotesField(
                        "Plan notes",
                        controller: notes,
                        lineLimit: 3...,
                        onCommit: onCommitNotes
                    )
                }

                Section {
                    Button {
                        // The draft starts from the plan, so the plan must hold
                        // a note still being typed.
                        onCommitNotes()
                        fullDraft = makeFullDraft()
                    } label: {
                        Label("Edit Full Plan", systemImage: "slider.horizontal.3")
                    }
                    .accessibilityIdentifier("editFullPlan")
                } footer: {
                    if isCardio {
                        Text("Cardio segments and every other target, for this workout only.")
                    } else {
                        Text("Warm-ups, techniques, effort targets and more, for this workout only.")
                    }
                }
            }
            // The Notes field is multiline — Return inserts a newline, so a
            // dismiss control is needed beside the top-bar Close, which dismisses
            // the whole sheet, not the keyboard.
            .keyboardDismissStrip()
            // Saving closes this sheet too: its dismissal is where the edited
            // plan reaches the set rows and is persisted.
            .sheet(item: $fullDraft) { draft in
                SessionPrescriptionEditor(
                    draft: draft, onSave: saveFullDraft, onSaved: { dismiss() })
            }
            .navigationTitle("Edit Plan")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") {
                        onCommitNotes()
                        dismiss()
                    }
                }
            }
        }
    }

    // MARK: - Effort (mode-aware)

    /// Intensity controls gated on the app autoreg metric AND the snapshot's
    /// effort mode:
    ///  - autoreg `.none` → nothing.
    ///  - Single → editable single RIR/RPE override (v1 in-session behavior).
    ///  - Progression → read-only resolved summary (`"RPE 8 → 10"`) + note;
    ///    no fake single stepper. The full editor changes it.
    ///  - None → read-only "None" (no stale single stepper).
    @ViewBuilder
    private var effortContent: some View {
        switch autoregMode {
        case .none:
            EmptyView()
        case .rir, .rpe:
            switch snapshotEffortMode {
            // `.none` joins `.single` here as of the Slice 6 patch. It used to
            // render a read-only "None", on the reasoning that a stepper would
            // imply a target the slot never had — but that left a real hole:
            // after switching cardio → strength the adapted snapshot carries no
            // effort at all, so the mode derives `.none` and the user had no
            // way to set an intensity for the exercise they just switched to.
            // An unset stepper reads "—", which states the absence honestly
            // while still being editable.
            case .single, .none:
                if autoregMode == .rir {
                    doubleStepperRow("RIR", active: $plan.rir, paired: $plan.rpe,
                                     range: 0...5, step: 0.5) { 10 - $0 }
                } else {
                    doubleStepperRow("RPE", active: $plan.rpe, paired: $plan.rir,
                                     range: 5...10, step: 0.5) { 10 - $0 }
                }
            case .progression:
                effortReadOnlyRow(snapshotSummary ?? "—")
                Text("Change progression targets in Edit Full Plan.")
                    .font(.dsCaption)
                    .foregroundStyle(.secondary)
            // Read-only for the same reason `.progression` is: the sheet edits
            // one value, and a per-set list has nowhere to land on a
            // `SessionPlan`. Offering a single stepper here would silently
            // flatten the targets the user authored per set, so the frozen list
            // is shown instead and the rows keep displaying it.
            case .custom:
                effortReadOnlyRow(snapshotSummary ?? "—")
                Text("Change per-set targets in Edit Full Plan.")
                .font(.dsCaption)
                .foregroundStyle(.secondary)
            }
        }
    }

    /// Snapshot effort summary in the current autoreg metric (paired fallback),
    /// fitted to the session's set count so a frozen custom list reads exactly
    /// as the rows behind the sheet render it.
    private var snapshotSummary: String? {
        snapshotEffort.flatMap {
            WorkoutEffortTargetResolver.summary(
                fields: $0, autoregMode: autoregMode,
                workingSetCount: plan.sets)
        }
    }

    private func effortReadOnlyRow(_ value: String) -> some View {
        HStack {
            Text("Effort")
            Spacer()
            Text(value).foregroundStyle(.secondary)
        }
    }

    // MARK: - Field Rows

    /// Exercise-duration field (6h bound), normalized by the row.
    private func durationRow(
        _ label: String, keyPath: WritableKeyPath<SessionPlan, Int?>
    ) -> some View {
        DurationFieldRow(
            title: label,
            seconds: secondsBinding(keyPath),
            maxSeconds: DurationLimits.maxExerciseSeconds,
            presets: DurationPresets.exerciseDuration
        )
    }

    /// Rest field (60m bound). `zeroLabel` keeps the stepper's "no rest"
    /// wording for an unset value.
    private func restRow(
        _ label: String, keyPath: WritableKeyPath<SessionPlan, Int?>
    ) -> some View {
        DurationFieldRow(
            title: label,
            seconds: secondsBinding(keyPath),
            maxSeconds: DurationLimits.maxRestSeconds,
            zeroLabel: "None",
            presets: DurationPresets.rest
        )
    }

    private func secondsBinding(_ keyPath: WritableKeyPath<SessionPlan, Int?>)
        -> Binding<Int?>
    {
        Binding(
            get: { plan[keyPath: keyPath] },
            set: { plan[keyPath: keyPath] = $0 }
        )
    }

    /// Stepper for a bounded optional-Int field on SessionPlan.
    /// 0 maps to nil (unset); stepping up from 0 begins at `range.lowerBound` + `step`.
    private func intStepperRow(
        _ label: String,
        keyPath: WritableKeyPath<SessionPlan, Int?>,
        range: ClosedRange<Int>,
        step: Int = 1,
        unit: String? = nil,
        zeroLabel: String = "—"
    ) -> some View {
        let current = plan[keyPath: keyPath] ?? 0
        let valStr = current == 0 ? zeroLabel : (unit.map { "\(current)\($0)" } ?? "\(current)")
        let title = NSLocalizedString(label, comment: "")
        return Stepper(
            "\(title): \(valStr)",
            value: Binding(
                get: { current },
                set: {
                    let value = min(max($0, range.lowerBound), range.upperBound)
                    plan[keyPath: keyPath] = value == 0 ? nil : value
                }
            ),
            // Widened to hold the current value: an unset or older count may
            // lie outside `range`, and steps back into it.
            in: min(current, range.lowerBound)...max(current, range.upperBound),
            step: step
        )
    }

    /// Stepper for an optional-Double intensity field that keeps its paired counterpart in sync.
    /// On write: stores the active value and updates `paired` via `convert` (or nil if clearing).
    /// On display: shows `active` if stored; otherwise derives from `paired` via `convert`.
    private func doubleStepperRow(
        _ label: String,
        active: Binding<Double?>,
        paired: Binding<Double?>,
        range: ClosedRange<Double>,
        step: Double,
        convert: @escaping (Double) -> Double
    ) -> some View {
        let sentinel = range.lowerBound - step
        let displayValue = active.wrappedValue ?? paired.wrappedValue.map(convert)
        let formatted: (Double) -> String = { v in
            v.truncatingRemainder(dividingBy: 1) == 0
                ? String(Int(v)) : String(format: "%.1f", v)
        }
        return Stepper(
            "\(label): \(displayValue.map(formatted) ?? "—")",
            value: Binding(
                get: {
                    if let v = active.wrappedValue { return v }
                    if let pv = paired.wrappedValue { return convert(pv) }
                    return sentinel
                },
                set: { newVal in
                    let stored: Double? = newVal < range.lowerBound ? nil : newVal
                    active.wrappedValue = stored
                    paired.wrappedValue = stored.map(convert)
                }
            ),
            in: sentinel...range.upperBound,
            step: step
        )
    }
}

// MARK: - Cardio target distance (active session)

/// The cardio distance-target row inside the active-workout Edit Plan sheet.
///
/// The session-side counterpart of the routine editor's target-distance row,
/// and deliberately the same shape: entry text is local `@State`, sanitized per
/// keystroke, and committed through `CardioTargetDistance` — the stored value
/// is canonical meters, but a user mid-typing has "6." in the field and
/// normalizing every keystroke would delete the dot.
///
/// Empty, non-numeric, zero, negative and out-of-range input all commit **nil**
/// on both columns, so the field and the plan can never disagree about whether
/// a target exists.
///
/// Editing here changes the **session** plan only. The routine's own target is
/// untouched unless the user explicitly chooses "Update exercise plan" at
/// finish, which is the same gate every other session-plan edit passes through.
///
/// Like the routine row it has **no unit control**: the unit is
/// `AppSettings.distanceUnit`, shown as a static suffix, and Settings is the
/// only place it changes.
struct SessionTargetDistanceRow: View {
    @Binding var plan: SessionPlan
    /// The unit this row displays and edits in — the Settings preference.
    let displayUnit: DistanceUnit

    @State private var text: String = ""
    /// The unit the field's text is currently expressed in, so a preference
    /// change can be told apart from a re-render. Never user-settable.
    @State private var seededUnit: DistanceUnit?

    private static let fieldWidth: CGFloat = 96

    var body: some View {
        HStack(spacing: DSSpacing.sm) {
            Text("Target distance")
            Spacer(minLength: DSSpacing.sm)
            TextField("0.0", text: distanceBinding)
                .font(.dsBody.monospacedDigit())
                .keyboardType(.decimalPad)
                .textFieldStyle(.roundedBorder)
                .frame(width: Self.fieldWidth)
                .multilineTextAlignment(.trailing)
            // Label, not a control: the unit is chosen in Settings.
            Text(displayUnit.symbol)
                .font(.dsBody)
                .foregroundStyle(.secondary)
        }
        .onAppear(perform: seedFromPlan)
        .onChange(of: displayUnit) { _, _ in reseedForUnitChange() }
    }

    private var distanceBinding: Binding<String> {
        Binding(
            get: { text },
            set: {
                text = CardioEntryDraft.sanitizeDecimal($0)
                commit()
            }
        )
    }

    /// Seed entry text from the plan, once — the `seededUnit` guard keeps a
    /// re-render from overwriting in-progress text with the committed value.
    private func seedFromPlan() {
        guard seededUnit == nil else { return }
        seededUnit = displayUnit
        text = plan.targetDistance(displayUnit: displayUnit)?.valueText ?? ""
    }

    /// Re-express the field when the Settings unit changes underneath it,
    /// re-reading the stored meters rather than converting half-typed text.
    ///
    /// Does not commit, for the same reason the routine row does not: the
    /// displayed value is rounded, so writing it back would round the plan's
    /// stored meters on a display-only change. See `TargetDistanceRow`.
    private func reseedForUnitChange() {
        guard seededUnit != displayUnit else { return }
        seededUnit = displayUnit
        text = plan.targetDistance(displayUnit: displayUnit)?.valueText ?? ""
    }

    /// Normalize and write both columns together, so an unusable value clears
    /// the target rather than leaving a stale one behind.
    private func commit() {
        let target = CardioTargetDistance(text: text, unit: displayUnit)
        plan.targetDistanceMeters = target?.meters
        plan.targetDistanceUnitRaw = target?.unit.rawValue
    }
}
