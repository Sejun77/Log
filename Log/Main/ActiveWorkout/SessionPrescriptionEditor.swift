import SwiftUI

// ======================================================
// MARK: - Full plan editor for an active workout (P4)
// ======================================================
//
// The routine editor's own `SlotPrescriptionSection`, bound to a scratch slot
// (`AlternativeDraftStore`) seeded with the slot's effective plan. Nothing
// leaves the scratch store until Save, which goes through
// `SessionPrescription.commitEdit`; Cancel just drops it.

/// One editing session of the full editor.
@MainActor
final class SessionPlanDraft: Identifiable {
    let store: AlternativeDraftStore
    /// Held here so Save can take a note the user is still typing.
    let notes: TextDraftController
    let limits: PlanEditLimits
    private let exercise: PlanExercise
    private let seed: AlternativePrescriptionPayload

    init(
        exercise: PlanExercise, session: SessionPlan?, mode: TrackingMode,
        equipment: String?, logged: LoggedSlotSets
    ) throws {
        let limits = PlanEditLimits(logged: logged, templates: exercise.templates)
        var plan = SessionPrescription.effective(session: session, exercise: exercise)
        plan.techniques = limits.pinningLoggedDropSets(in: plan.techniques, sets: plan.sets)
        store = try AlternativeDraftStore(
            exerciseName: exercise.name, trackingMode: mode, equipmentType: equipment,
            includesBodyweightInLoad: false, payload: plan)
        notes = TextDraftController(plan.slotNotes ?? "")
        self.limits = limits
        self.exercise = exercise
        seed = store.payload()
    }

    func payload() -> AlternativePrescriptionPayload {
        SlotNotesDraftCommit.commit(notes, to: store.slot)
        return store.payload()
    }

    /// Commits the draft to `session`, or throws `PlanEditRejection` and leaves
    /// it as it was. An unchanged draft writes nothing.
    func commit(to session: inout SessionPlan) throws {
        let edited = payload()
        guard edited != seed else { return }
        try SessionPrescription.commitEdit(
            edited, to: &session, exercise: exercise, logged: limits.logged)
    }
}

struct SessionPrescriptionEditor: View {
    let draft: SessionPlanDraft
    /// Commits the draft; throws when the plan is refused.
    let onSave: (SessionPlanDraft) throws -> Void
    /// Runs after a successful save.
    let onSaved: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var refusal: String?

    var body: some View {
        NavigationStack {
            List {
                SlotPrescriptionSection(
                    re: draft.store.slot,
                    isTimeBased: draft.store.exercise.isTimeBased,
                    showsAlternatives: false,
                    notesDraft: draft.notes)
            }
            .scrollDismissesKeyboard(.interactively)
            .keyboardDismissStrip()
            .navigationTitle(Text(verbatim: draft.store.exercise.name))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save)
                }
            }
        }
        // On the stack, not the list, so the pushed editors get them too.
        .environment(\.modelContext, draft.store.context)
        .environment(\.planEditLimits, draft.limits)
        // Leaving is Cancel or Save: a swipe would drop the edits unasked.
        .interactiveDismissDisabled()
        .alert(
            "Can’t Save This Plan",
            isPresented: Binding(get: { refusal != nil }, set: { if !$0 { refusal = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(verbatim: refusal ?? "")
        }
    }

    private func save() {
        do {
            try onSave(draft)
            onSaved()
        } catch {
            AppHaptics.play(.actionRejected)
            refusal = (error as? PlanEditRejection)?.message ?? error.localizedDescription
        }
    }
}
