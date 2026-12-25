import SwiftUI

// P5 slice 2 — the active workout's exercise controls: jump, reorder, skip and
// finish, in one menu next to the exercise's title. The views only report what
// was chosen; `ActiveWorkoutView` applies it.

/// The menu beside the exercise title, reachable from every exercise.
///
/// Used with `.equatable()`: the screen redraws every second while a rest
/// runs, and rebuilding the menu while it is open can swallow a tap on it. The
/// actions depend only on the values compared here.
struct SessionExerciseMenu: View, Equatable {
    let slotID: UUID
    let isSkipped: Bool
    let canReorder: Bool
    let onJump: () -> Void
    let onReorder: () -> Void
    let onToggleSkip: () -> Void
    let onFinish: () -> Void

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.slotID == b.slotID && a.isSkipped == b.isSkipped && a.canReorder == b.canReorder
    }

    var body: some View {
        Menu {
            Button(action: onJump) {
                Label("Jump to Exercise", systemImage: "list.bullet")
            }
            Button(action: onReorder) {
                Label("Reorder Exercises", systemImage: "arrow.up.arrow.down")
            }
            .disabled(!canReorder)
            Button(action: onToggleSkip) {
                if isSkipped {
                    Label("Unskip Exercise", systemImage: "arrow.uturn.backward")
                } else {
                    Label("Skip Exercise", systemImage: "forward.end")
                }
            }
            Section {
                Button(action: onFinish) {
                    Label("Finish Workout", systemImage: "checkmark")
                }
            }
        } label: {
            Image(systemName: "ellipsis.circle")
                .font(.title2)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Exercise Options")
        .accessibilityIdentifier("sessionExerciseMenu")
    }
}

/// Jump to any exercise, in the session's order. Also where any exercise can be
/// skipped or unskipped without going to it.
struct JumpToExerciseSheet: View {
    struct Progress {
        var logged: Int
        var total: Int
    }

    let plan: WorkoutPlan
    let currentSlotID: UUID?
    let skippedSlotIDs: Set<UUID>
    let progress: (PlanExercise) -> Progress
    let onSelect: (UUID) -> Void
    /// A superset as a whole: its current round.
    let onSelectBlock: (PlanBlock) -> Void
    let onSetSkipped: (Bool, UUID) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(plan.blocks) { block in
                    if block.isSuperset {
                        Section("Superset") {
                            rows(block)
                            Button {
                                onSelectBlock(block)
                                dismiss()
                            } label: {
                                Label("Go to Current Round", systemImage: "arrow.right.circle")
                                    .font(.dsBodySecondary)
                            }
                        }
                    } else {
                        Section { rows(block) }
                    }
                }
            }
            .listSectionSpacing(.compact)
            .navigationTitle("Jump to Exercise")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }

    private func rows(_ block: PlanBlock) -> some View {
        ForEach(block.exercises, id: \.routineSlotID) { exercise in
            row(exercise)
        }
    }

    private func row(_ exercise: PlanExercise) -> some View {
        let slotID = exercise.routineSlotID
        let isCurrent = slotID == currentSlotID
        let isSkipped = skippedSlotIDs.contains(slotID)
        let progress = progress(exercise)
        return Button {
            onSelect(slotID)
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: exercise.name)
                        .font(isCurrent ? .dsBody.weight(.semibold) : .dsBody)
                        .foregroundStyle(isSkipped ? .secondary : .primary)
                    HStack(spacing: 4) {
                        Text("Logged \(progress.logged)/\(progress.total) sets")
                        if isSkipped {
                            Text(verbatim: "·")
                            Text("Skipped")
                        }
                    }
                    .font(.dsCaption)
                    .foregroundStyle(.secondary)
                }
                Spacer()
                if isCurrent {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .swipeActions(allowsFullSwipe: false) {
            Button(isSkipped ? "Unskip" : "Skip") { onSetSkipped(!isSkipped, slotID) }
                .tint(isSkipped ? .blue : .orange)
        }
    }
}

/// Drag to reorder this session's exercises. Works on a copy of the plan, so
/// Cancel changes nothing. A superset is one row and moves as one.
struct ReorderExercisesSheet: View {
    let skippedSlotIDs: Set<UUID>
    let onSave: (WorkoutPlan) -> Void

    @State private var draft: WorkoutPlan
    @Environment(\.dismiss) private var dismiss

    init(
        plan: WorkoutPlan, skippedSlotIDs: Set<UUID>, onSave: @escaping (WorkoutPlan) -> Void
    ) {
        self.skippedSlotIDs = skippedSlotIDs
        self.onSave = onSave
        _draft = State(initialValue: plan)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(units, id: \.first?.routineSlotID) { exercises in
                        row(exercises)
                    }
                    .onMove(perform: move)
                } footer: {
                    Text("Changes only this workout. A superset moves as one.")
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Reorder Exercises")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onSave(draft)
                        dismiss()
                    }
                }
            }
        }
    }

    private var units: [[PlanExercise]] {
        draft.movableUnits.map { $0.flatMap { draft.blocks[$0].exercises } }
    }

    private func move(from offsets: IndexSet, to offset: Int) {
        draft.moveUnits(from: offsets, to: offset)
    }

    private func row(_ exercises: [PlanExercise]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(exercises, id: \.routineSlotID) { exercise in
                HStack(spacing: 4) {
                    Text(verbatim: exercise.name).font(.dsBody)
                    if skippedSlotIDs.contains(exercise.routineSlotID) {
                        Text("Skipped").font(.dsCaption).foregroundStyle(.secondary)
                    }
                }
            }
            if exercises.count > 1 {
                Text("Superset").font(.dsCaption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
