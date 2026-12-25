import SwiftUI

// The active workout's exercise controls: jump, reorder, skip and finish (P5),
// add and remove (P6), in one menu next to the exercise's title. The views only report what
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
    let removal: Removal
    let onJump: () -> Void
    let onReorder: () -> Void
    let onAdd: () -> Void
    let onToggleSkip: () -> Void
    let onRemove: () -> Void
    let onFinish: () -> Void

    enum Removal {
        /// The routine's own exercise: not offered.
        case none
        case allowed
        /// Added, but with logged sets.
        case hasLoggedSets
    }

    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.slotID == b.slotID && a.isSkipped == b.isSkipped && a.canReorder == b.canReorder
            && a.removal == b.removal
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
            Button(action: onAdd) {
                Label("Add Exercise", systemImage: "plus")
            }
            Button(action: onToggleSkip) {
                if isSkipped {
                    Label("Unskip Exercise", systemImage: "arrow.uturn.backward")
                } else {
                    Label("Skip Exercise", systemImage: "forward.end")
                }
            }
            if removal != .none {
                Button(role: .destructive, action: onRemove) {
                    Label("Remove Exercise", systemImage: "trash")
                    if removal == .hasLoggedSets {
                        Text("Undo its logged sets first.")
                    }
                }
                .disabled(removal == .hasLoggedSets)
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
    let canRemove: (PlanExercise) -> Bool
    /// False when it couldn't be saved; the exercise is then still there.
    let onRemove: (UUID) -> Bool

    @State private var showRemoveFailed = false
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
            .removeExerciseFailedAlert(isPresented: $showRemoveFailed)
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
            if canRemove(exercise) {
                Button("Remove") { showRemoveFailed = !onRemove(slotID) }
                    .tint(.red)
            }
        }
    }
}

extension View {
    func removeExerciseFailedAlert(isPresented: Binding<Bool>) -> some View {
        alert("Couldn’t Remove Exercise", isPresented: isPresented) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("The change couldn’t be saved, so the exercise is still in the workout. You can try again.")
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

/// Add an exercise to this workout: pick it, then choose where it goes.
/// Nothing changes until Add.
struct AddExerciseSheet: View {
    let plan: WorkoutPlan
    let currentSlotID: UUID?
    let exercises: [Exercise]
    let onAdd: (_ exercise: Exercise, _ position: Int, _ editPlan: Bool) -> Void

    @State private var picked: Exercise?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ExercisePickerList(exercises: exercises) { picked = $0 }
                .navigationTitle("Add Exercise")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                }
                .navigationDestination(item: $picked) { exercise in
                    AddExercisePositionView(
                        exercise: exercise, plan: plan, currentSlotID: currentSlotID
                    ) { position, editPlan in
                        onAdd(exercise, position, editPlan)
                        dismiss()
                    }
                }
        }
    }
}

private struct AddExercisePositionView: View {
    let exercise: Exercise
    let plan: WorkoutPlan
    let onAdd: (_ position: Int, _ editPlan: Bool) -> Void

    /// Where the current exercise (or its superset) ends.
    private let suggested: Int
    @State private var position: Int
    @State private var editPlan = false

    init(
        exercise: Exercise, plan: WorkoutPlan, currentSlotID: UUID?,
        onAdd: @escaping (_ position: Int, _ editPlan: Bool) -> Void
    ) {
        self.exercise = exercise
        self.plan = plan
        self.onAdd = onAdd
        suggested = plan.defaultInsertion(after: currentSlotID)
        _position = State(initialValue: suggested)
    }

    var body: some View {
        ScrollViewReader { proxy in
            List {
                Section {
                    Toggle("Edit Plan After Adding", isOn: $editPlan)
                } footer: {
                    Text("Adds to this workout only. Your routine isn’t changed.")
                }
                Section("Position") {
                    row(0) { Text("At the Beginning") }
                    ForEach(Array(units.enumerated()), id: \.offset) { index, unit in
                        row(index + 1) { after(unit, isCurrent: index + 1 == suggested) }
                    }
                }
            }
            .onAppear { proxy.scrollTo(position, anchor: .center) }
        }
        .navigationTitle(Text(verbatim: exercise.name))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Add") { onAdd(position, editPlan) }
            }
        }
    }

    private var units: [[PlanExercise]] {
        plan.movableUnits.map { $0.flatMap { plan.blocks[$0].exercises } }
    }

    private func after(_ unit: [PlanExercise], isCurrent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("After \(unit.map(\.name).joined(separator: " + "))")
            HStack(spacing: 4) {
                if unit.count > 1 { Text("Superset") }
                if unit.count > 1, isCurrent { Text(verbatim: "·") }
                if isCurrent { Text("Current exercise") }
            }
            .font(.dsCaption)
            .foregroundStyle(.secondary)
        }
    }

    private func row(_ index: Int, @ViewBuilder label: () -> some View) -> some View {
        Button {
            position = index
        } label: {
            HStack {
                label()
                Spacer()
                if position == index {
                    Image(systemName: "checkmark")
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(index)
        .accessibilityAddTraits(position == index ? .isSelected : [])
    }
}
