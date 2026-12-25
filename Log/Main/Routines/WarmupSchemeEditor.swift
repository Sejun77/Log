import SwiftData
import SwiftUI

// MARK: - Warmup Editor

// WarmupSchemeEditor: add/remove/edit warmup steps for a SlotPrescription
struct WarmupSchemeEditor: View {
    @Environment(\.modelContext) private var ctx
    @Bindable var prescription: SlotPrescription
    /// True when the parent exercise is bodyweight: the kind picker drops
    /// "% of Working" and the per-step weight field is hidden (steps save a
    /// nil weight). Defaults false so non-bodyweight behavior is unchanged.
    var isBodyweight: Bool = false
    /// True when the parent exercise is tracked as cardio, which hides the same
    /// weight-based options for the same reason — there is no working weight to
    /// base them on. Defaults false, so strength and timed-hold slots are
    /// unaffected.
    var isCardio: Bool = false
    /// Called after **every** mutation this editor makes to the prescription's
    /// warm-up graph — add, edit, delete, reorder.
    ///
    /// Nil for a routine slot, whose prescription is already the user's own
    /// stored model: there is nothing to write back. Non-nil only for the
    /// prepared-alternative editor, which owns a scratch prescription whose
    /// edits reach the `SlotAlternative` payload solely through a commit — and
    /// which is off-screen while this editor is pushed, so it cannot notice the
    /// change for itself. See `AlternativeDraftCommit`.
    var onGraphChange: (() -> Void)? = nil
    @Environment(\.planEditLimits) private var limits
    @State private var showAddStep = false
    /// Non-nil drives the edit sheet (`.sheet(item:)`). Set by a row tap; the
    /// same `WarmupStepEditSheet` is reused in edit mode and writes changes
    /// back to this exact step via `updateStep` — order is never touched.
    @State private var editingStep: WarmupStep? = nil
    /// Non-nil drives the "Delete Warmup Step?" confirmation alert. Set
    /// by the per-row swipe Delete button (a roleless `.swipeActions`
    /// `Button`, tinted red) without mutating; the actual
    /// `deleteSteps(at:)` call lives inside the alert's destructive
    /// button (wrapped in `withAnimation`). See the glitch rationale on
    /// `BodyPartPicker.pendingSharedRemoval`: a `.onDelete` handler or a
    /// `role: .destructive` swipe button assumes mutation and animates a
    /// row-collapse on tap before springing back, so edit-mode delete is
    /// intentionally dropped — `EditButton` still drives reordering via
    /// `.onMove`.
    @State private var pendingDeleteOffsets: IndexSet? = nil
    /// Bumped after **every** warm-up graph mutation this editor makes.
    ///
    /// The list is rendered from `prescription.warmupScheme?.steps` — a
    /// property of the `WarmupScheme`, which is a **grandchild** of the model
    /// this view actually binds. `@Bindable var prescription` invalidates this
    /// body when a property of the *prescription* changes, which happens on
    /// exactly one warm-up mutation: `prescription.warmupScheme = s`, the
    /// lazy scheme creation on the very first add. Every other mutation —
    /// each subsequent add, an edit, a delete, a move, and notably the first
    /// add *after* a delete emptied a scheme that is still attached — writes
    /// only to the scheme and its steps, so nothing invalidates this body and
    /// the list keeps rendering the array it read last. Re-pushing the editor
    /// rebuilds it and the missing row appears, which is the reported symptom.
    ///
    /// This is the same nested-`@Model` observation gap
    /// `RoutineEditor.blockSummaryRefresh` and `SupersetSetCountLabel` already
    /// work around, and it is a defect in both simulator and device — the
    /// simulator only masks it, because its cheaper layout/animation passes
    /// re-evaluate this body for incidental reasons (the add sheet's dismissal
    /// among them) often enough to hide the stale read.
    ///
    /// **Writing** this `@State` is what invalidates the view — SwiftUI does
    /// that unconditionally, whether or not the body reads it — so the body
    /// re-evaluates, re-reads the relationship, and renders the change in the
    /// frame it was made. It is view state only: nothing is persisted, and no
    /// schema field exists to force observation.
    @State private var graphRevision = 0

    /// The list source. The `_ = graphRevision` read does not create the
    /// dependency (the write above already did); it marks this as the value the
    /// token exists to refresh, so deleting the token breaks the build rather
    /// than silently restoring the stale-list bug. Same shape as
    /// `RoutineEditor.blocksSection`.
    private var sortedSteps: [WarmupStep] {
        _ = graphRevision
        return WarmupSummary.steps(of: prescription)
    }

    var body: some View {
        List {
            stepsSection
        }
        .navigationTitle("Warmup")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                EditButton()
                Button { showAddStep = true } label: {
                    Image(systemName: "plus")
                }
            }
        }
        .sheet(isPresented: $showAddStep) {
            WarmupStepEditSheet(isBodyweight: isBodyweight, isCardio: isCardio, onSave: { kind, reps, pct, rest, note, weight in
                addStep(kind: kind, reps: reps, pct: pct, rest: rest, note: note, weight: weight)
            })
        }
        .sheet(item: $editingStep) { step in
            WarmupStepEditSheet(existing: step, isBodyweight: isBodyweight, isCardio: isCardio, onSave: { kind, reps, pct, rest, note, weight in
                updateStep(step, kind: kind, reps: reps, pct: pct, rest: rest, note: note, weight: weight)
            })
        }
        .alert(
            "Delete Warmup Step?",
            isPresented: Binding(
                get: { pendingDeleteOffsets != nil },
                set: { if !$0 { pendingDeleteOffsets = nil } }
            )
        ) {
            Button("Cancel", role: .cancel) {
                pendingDeleteOffsets = nil
            }
            Button("Delete", role: .destructive) {
                if let offsets = pendingDeleteOffsets {
                    withAnimation {
                        deleteSteps(at: offsets)
                    }
                }
                pendingDeleteOffsets = nil
            }
        } message: {
            Text("This warmup step will be removed from this exercise.")
        }
    }

    /// The screen's only section.
    ///
    /// It used to be preceded by a second `Section` ("Warmup Steps") whose body
    /// was *empty whenever any step existed* — it held only the no-steps
    /// message. That is what produced the large blank band under the navigation
    /// title: a grouped section header plus an empty grouped container, both
    /// rendered before the first row, for every non-empty warm-up. Removing the
    /// text alone would have left the container; the fix is that the section is
    /// gone and its empty state moved here, beside the rows it describes.
    ///
    /// The header was redundant besides — the navigation title already reads
    /// "Warmup", exactly the duplication removed from the Techniques screen.
    ///
    /// Everything the screen does is unchanged: `EditButton` and `+` live in
    /// the toolbar, `.onMove`, `.swipeActions` and the row's edit-on-tap are on
    /// the rows below, and the empty state is now a row in this section (the
    /// shape the Techniques screen uses).
    private var stepsSection: some View {
        Section {
            if sortedSteps.isEmpty {
                Text("No warmup steps. Tap + to add one.")
                    .foregroundStyle(.secondary)
            }
            ForEach(sortedSteps) { step in
                Button {
                    editingStep = step
                } label: {
                    // The tap target is the whole row, not the text.
                    //
                    // `.buttonStyle(.plain)` opts out of the promotion a `List`
                    // gives a default-styled button (whole cell tappable, accent
                    // tint), which is what keeps the row looking like a row — so
                    // the button's hit area is exactly its label. The label is
                    // short and hugs its content, leaving the row's leading and
                    // trailing insets and the padding up to the list's 44pt
                    // minimum height dead: the user had to hit the text itself.
                    //
                    // Both modifiers therefore belong **inside** the button, on
                    // the label. `contentShape` outside it (where it used to be)
                    // shapes the cell for the list's own hit-testing and never
                    // reaches the gesture, which is installed on the label.
                    // `minHeight: 44` matches the height the list row already
                    // has, so the label fills the cell it sits in without
                    // changing how anything looks.
                    WarmupStepRow(
                        step: step,
                        isBodyweight: isBodyweight,
                        isCardio: isCardio,
                        isLogged: isLogged(step))
                        .frame(
                            maxWidth: .infinity, minHeight: 44,
                            alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(isLogged(step))
                .accessibilityIdentifier("warmupStepRow_\(step.order)")
                .moveDisabled(isPositionLocked(step))
                .swipeActions(allowsFullSwipe: false) {
                    if !isPositionLocked(step) {
                        Button {
                            if let idx = sortedSteps.firstIndex(where: {
                                $0.id == step.id
                            }) {
                                pendingDeleteOffsets = IndexSet(integer: idx)
                            }
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        .tint(.red)
                    }
                }
            }
            .onMove(perform: moveSteps)
        } footer: {
            if limits?.logged.warmupOrders.isEmpty == false {
                Text(verbatim: PlanEditLimits.warmupReason)
            }
        }
    }

    private func isLogged(_ step: WarmupStep) -> Bool {
        limits?.logged.warmupOrders.contains(step.order) ?? false
    }

    private func isPositionLocked(_ step: WarmupStep) -> Bool {
        limits?.isWarmupPositionLocked(step.order) ?? false
    }

    // Every mutation below delegates to `WarmupSchemeAuthoring`, which resolves
    // the store to write into from **the prescription being edited** rather
    // than from `@Environment(\.modelContext)` — the difference that keeps a
    // prepared alternative's scratch rows out of the user's database, and out
    // of the cross-container `fatalError` documented there. `ctx` is passed as
    // the fallback for a prescription not yet registered anywhere.

    /// The one funnel every mutation below returns through.
    ///
    /// Bumps the local revision so this editor re-renders immediately (see
    /// `graphRevision`), then reports the change outward so whoever owns the
    /// prescription can refresh its own preview and — for a prepared
    /// alternative — commit the scratch draft.
    private func didChangeGraph() {
        graphRevision &+= 1
        onGraphChange?()
    }

    private func addStep(kind: WarmupStepKind, reps: Int?, pct: Double?, rest: Int?, note: String?, weight: Double?) {
        WarmupSchemeAuthoring.addStep(
            to: prescription,
            kind: kind,
            reps: reps,
            percentOfWorking: pct,
            restSecondsAfter: rest,
            note: note,
            weight: weight,
            fallbackContext: ctx)
        didChangeGraph()
    }

    /// Writes edited values back to an existing step (edit mode). Only the
    /// passed step is mutated — `order` is intentionally left untouched so
    /// reordering stays the sole owner of position. The kind-conditional
    /// nil-ing happens in the sheet, so stale fields clear when kind changes.
    private func updateStep(_ step: WarmupStep, kind: WarmupStepKind, reps: Int?, pct: Double?, rest: Int?, note: String?, weight: Double?) {
        WarmupSchemeAuthoring.updateStep(
            step,
            in: prescription,
            kind: kind,
            reps: reps,
            percentOfWorking: pct,
            restSecondsAfter: rest,
            note: note,
            weight: weight,
            fallbackContext: ctx)
        didChangeGraph()
    }

    private func deleteSteps(at offsets: IndexSet) {
        WarmupSchemeAuthoring.deleteSteps(
            at: offsets, in: prescription, fallbackContext: ctx)
        didChangeGraph()
    }

    private func moveSteps(from source: IndexSet, to destination: Int) {
        WarmupSchemeAuthoring.moveSteps(
            fromOffsets: source,
            toOffset: max(destination, limits?.firstFreeWarmupPosition ?? 0),
            in: prescription, fallbackContext: ctx)
        didChangeGraph()
    }
}

// Row displaying a single warmup step in the WarmupSchemeEditor list.
private struct WarmupStepRow: View {
    @Bindable var step: WarmupStep
    /// Same two flags the edit sheet takes, so the row's kind caption is
    /// resolved by `warmupKindLabel` and cannot contradict the picker the row
    /// opens — a cardio step must never be captioned "Fixed Weight".
    var isBodyweight: Bool = false
    var isCardio: Bool = false
    /// Logged in the running workout, so not editable (`PlanEditLimits`).
    var isLogged: Bool = false
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                if isLogged {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .accessibilityLabel(Text("Logged"))
                }
                // `.noteOnly` keeps its shorter row caption ("Note"); only the
                // weight-dependent `.fixedReps` / `.percentage` wording is
                // taken from the shared label rule.
                Text(step.kind == .noteOnly
                    ? NSLocalizedString("Note", comment: "")
                    : warmupKindLabel(
                        step.kind,
                        isBodyweight: isBodyweight,
                        isCardio: isCardio))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if let r = step.restSecondsAfter, r > 0 {
                    Text(verbatim: DurationDisplay.rest(r))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            // Both previews compose their reps segment through
            // `TechniqueSummaryCopy.reps`, so the word matches the rest of the
            // app instead of being an English literal pasted into a `String`
            // that `Text` then rendered verbatim. `%` and `×` stay notation,
            // and the weight unit keeps the app's universal `kg`/`lb`.
            if step.kind == .percentage {
                if let pct = step.percentOfWorking {
                    let repsStr = step.reps.map {
                        " × " + TechniqueSummaryCopy.reps($0)
                    } ?? ""
                    Text(verbatim: "\(Int(pct * 100))%\(repsStr)")
                        .font(.dsBody)
                }
            } else if step.kind == .fixedReps {
                let unit = Units.weightIsKg ? "kg" : "lb"
                let weightStr: String? = step.weight.map {
                    "\(Units.formatWeight($0)) \(unit)"
                }
                let repsStr: String? = step.reps.map {
                    TechniqueSummaryCopy.reps($0)
                }
                let parts = [weightStr, repsStr].compactMap { $0 }
                if !parts.isEmpty {
                    Text(verbatim: parts.joined(separator: " × "))
                        .font(.dsBody)
                }
            }
            if let note = step.note, !note.isEmpty {
                Text(note)
                    .font(.dsBodySecondary)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }
}

// Dual-mode sheet for creating or editing a warmup step. `existing == nil`
// is Add mode ("Add Warmup Step" / "Add"); a non-nil `existing` is Edit mode
// ("Edit Warmup Step" / "Save"), seeding fields from that step. Either way the
// `onSave` callback delivers the resolved values — the caller decides whether
// to create a new step or write back to the existing one.
private struct WarmupStepEditSheet: View {
    var existing: WarmupStep? = nil
    var isBodyweight: Bool = false
    var isCardio: Bool = false
    var onSave: (WarmupStepKind, Int?, Double?, Int?, String?, Double?) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var kind: WarmupStepKind
    @State private var reps: Int
    @State private var pct: Int            // displayed as whole %, stored as fraction on save
    @State private var rest: Int           // seconds; 0 = no rest
    @State private var weightText: String  // optional; free-form for decimal precision
    @State private var note: String

    private var isEditing: Bool { existing != nil }

    /// Kinds offered in the picker, narrowed for bodyweight but always
    /// including the existing step's kind so an edit never orphans the selection.
    private var availableKinds: [WarmupStepKind] {
        warmupKinds(
            isBodyweight: isBodyweight,
            isCardio: isCardio,
            currentKind: existing?.kind)
    }

    /// Picker label: `.fixedReps` reads "Reps" when the weight field is hidden
    /// (bodyweight or cardio), "Fixed Weight" otherwise.
    private func kindLabel(_ k: WarmupStepKind) -> String {
        warmupKindLabel(k, isBodyweight: isBodyweight, isCardio: isCardio)
    }

    /// Weight is only entered for weight-bearing `.fixedReps` steps.
    private var showsWeightField: Bool {
        kind == .fixedReps
            && !warmupHidesWeight(isBodyweight: isBodyweight, isCardio: isCardio)
    }

    init(
        existing: WarmupStep? = nil,
        isBodyweight: Bool = false,
        isCardio: Bool = false,
        onSave: @escaping (WarmupStepKind, Int?, Double?, Int?, String?, Double?) -> Void
    ) {
        self.existing = existing
        self.isBodyweight = isBodyweight
        self.isCardio = isCardio
        self.onSave = onSave
        _kind = State(initialValue: existing?.kind ?? .fixedReps)
        _reps = State(initialValue: existing?.reps ?? 5)
        _pct = State(initialValue: existing?.percentOfWorking.map { Int(($0 * 100).rounded()) } ?? 50)
        _rest = State(initialValue: existing?.restSecondsAfter ?? 0)
        _weightText = State(initialValue: Self.weightSeed(existing?.weight))
        _note = State(initialValue: existing?.note ?? "")
    }

    /// Parse-safe seed string for the weight field: integral values drop the
    /// decimal ("60"), fractional keep it ("60.5"). `String(Double)` never
    /// emits grouping separators, so `Double(weightText)` round-trips it.
    private static func weightSeed(_ weight: Double?) -> String {
        guard let weight else { return "" }
        return weight == weight.rounded() ? String(Int(weight)) : String(weight)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Type") {
                    Picker("Kind", selection: $kind) {
                        ForEach(availableKinds, id: \.self) { k in
                            Text(kindLabel(k)).tag(k)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if showsWeightField {
                    Section {
                        // The "e.g. 60.5" placeholder already signals decimal
                        // entry (the .decimalPad's "." key is easy to miss),
                        // consistent with the active-workout weight fields, so no
                        // separate footer caption is needed.
                        TextField("e.g. 60.5", text: $weightText)
                            .keyboardType(.decimalPad)
                    } header: {
                        Text("Weight (\(Units.weightIsKg ? "kg" : "lb"), optional)")
                    }
                }

                if kind == .percentage {
                    Section {
                        Stepper("\(pct)% of working weight", value: $pct, in: 10...100, step: 5)
                    } header: {
                        Text("Percent of Working Weight")
                    }
                }

                if kind != .noteOnly {
                    Section {
                        Stepper(
                            reps == 1
                                ? String(localized: "1 rep")
                                : TechniqueSummaryCopy.reps(reps),
                            value: $reps, in: 1...30)
                    } header: {
                        Text("Reps")
                    }
                }

                Section {
                    // Same 60m bound and picker as every other rest field, so
                    // a warm-up rest is not capped lower than the working-set
                    // rest it precedes.
                    DurationFieldRowInt(
                        title: "Rest",
                        seconds: $rest,
                        maxSeconds: DurationLimits.maxRestSeconds,
                        zeroLabel: "No rest",
                        presets: DurationPresets.rest
                    )
                } header: {
                    Text("Rest After (optional)")
                }

                Section("Note (optional)") {
                    GrowingTextEditor("Optional cue", text: $note)
                }
            }
            // Weight (.decimalPad) has no Return key and the optional Note
            // inserts a newline on Return, so both need a
            // keyboard dismiss control. The top-bar Cancel/Save below stay: they
            // commit / discard the modal, a separate concern.
            .keyboardDismissStrip()
            .navigationTitle(isEditing ? "Edit Warmup Step" : "Add Warmup Step")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isEditing ? "Save" : "Add") {
                        let repsVal: Int?    = kind != .noteOnly ? reps : nil
                        let pctVal: Double?  = kind == .percentage ? Double(pct) / 100.0 : nil
                        let restVal: Int?    = rest > 0 ? rest : nil
                        let weightVal: Double? = warmupSavedWeight(
                            kind: kind, isBodyweight: isBodyweight,
                            isCardio: isCardio, weightText: weightText)
                        onSave(kind, repsVal, pctVal, restVal, normalizedOptionalNote(note), weightVal)
                        dismiss()
                    }
                }
            }
        }
    }
}

// MARK: - Weightless warm-up rules (pure helpers)

/// Whether the exercise has no working weight for a warm-up step to be based
/// on, so the two weight-based options are meaningless for it.
///
/// Two unrelated reasons land on the same rule:
/// - **bodyweight** — there is no external load to take a percentage of, and no
///   number to enter (Slice 1);
/// - **cardio** — "50% of working weight" and "60 kg × 5" describe nothing a
///   treadmill or a rower can do (Slice 4 polish).
///
/// Basic duration exercises (timed holds such as Plank) are deliberately *not*
/// included: their warm-up options are unchanged by this rule and still include
/// the weight-based kinds, exactly as before.
func warmupHidesWeight(isBodyweight: Bool, isCardio: Bool) -> Bool {
    isBodyweight || isCardio
}

/// Warm-up step kinds offered in the kind picker.
///
/// - Weight-bearing (the default): all kinds (`.fixedReps` = "Fixed Weight",
///   `.percentage` = "% of Working", `.noteOnly`).
/// - Weightless (bodyweight or cardio, see `warmupHidesWeight`): `.percentage`
///   is dropped entirely and `.fixedReps` loses its weight field and reads
///   "Reps", so neither "Fixed Weight" nor "% of Working" is offered.
/// - Edit safety: when editing a legacy step whose `currentKind` would
///   otherwise be hidden (e.g. a cardio exercise carrying an old `.percentage`
///   step), that kind is appended so the `Picker` selection never orphans.
///
/// Order is stable and there are never duplicates.
func warmupKinds(
    isBodyweight: Bool,
    isCardio: Bool = false,
    currentKind: WarmupStepKind? = nil
) -> [WarmupStepKind] {
    guard warmupHidesWeight(isBodyweight: isBodyweight, isCardio: isCardio) else {
        return [.fixedReps, .percentage, .noteOnly]
    }
    var kinds: [WarmupStepKind] = [.fixedReps, .noteOnly]
    if let currentKind, !kinds.contains(currentKind) {
        kinds.append(currentKind)
    }
    return kinds
}

/// Localized picker / row label for a warm-up step kind.
///
/// `.fixedReps` is the one kind whose meaning depends on the exercise: with a
/// weight field it is "Fixed Weight", without one it is just "Reps". Shared by
/// the edit sheet's picker and the step row so the two can never disagree —
/// a cardio step must not be listed as "Reps" in one place and "Fixed Weight"
/// in the other.
func warmupKindLabel(
    _ kind: WarmupStepKind, isBodyweight: Bool, isCardio: Bool = false
) -> String {
    switch kind {
    case .fixedReps:
        return warmupHidesWeight(isBodyweight: isBodyweight, isCardio: isCardio)
            ? NSLocalizedString("Reps", comment: "")
            : NSLocalizedString("Fixed Weight", comment: "")
    case .percentage: return NSLocalizedString("% of Working", comment: "")
    case .noteOnly:   return NSLocalizedString("Note Only", comment: "")
    }
}

/// Resolved weight to persist for a warm-up step. Only weight-bearing
/// `.fixedReps` steps carry a weight; percentage, note-only, and **all**
/// bodyweight / cardio steps save nil (so editing a legacy weighted
/// `.fixedReps` step on such an exercise clears its weight on save).
func warmupSavedWeight(
    kind: WarmupStepKind,
    isBodyweight: Bool,
    isCardio: Bool = false,
    weightText: String
) -> Double? {
    guard kind == .fixedReps,
        !warmupHidesWeight(isBodyweight: isBodyweight, isCardio: isCardio)
    else { return nil }
    return Double(weightText)
}
