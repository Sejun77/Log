import SwiftData
import SwiftUI

// MARK: - Rows

/// The plan half of a row: what changed during the session, held against the
/// plan it would be written over.
struct RoutinePlanChange: Equatable {
    var changed: Set<RoutinePlanSection>
    /// Changed in the routine meanwhile too; saving replaces that.
    var conflicts: Set<RoutinePlanSection> = []
    var final: AlternativePrescriptionPayload
    var start: AlternativePrescriptionPayload
    var base: AlternativePrescriptionPayload

    /// `sections` plus what they can't be saved without.
    func completed(_ sections: Set<RoutinePlanSection>) -> Set<RoutinePlanSection> {
        SlotPlanBundle.validSelection(sections, final: final, start: start, base: base)
    }

    /// Checking a section brings what it needs; unchecking one takes away what
    /// needs it. Nothing else moves.
    func toggling(
        _ section: RoutinePlanSection, in chosen: Set<RoutinePlanSection>
    ) -> Set<RoutinePlanSection> {
        guard changed.contains(section) else { return chosen }
        guard chosen.contains(section) else { return completed(chosen.union([section])) }
        let rest = chosen.subtracting([section])
        let needing = rest.filter { completed([$0]).contains(section) }
        return rest.subtracting(needing)
    }

    /// The other sections `section` brings along.
    func companions(of section: RoutinePlanSection) -> [RoutinePlanSection] {
        let all = completed([section]).subtracting([section])
        return RoutinePlanSection.allCases.filter(all.contains)
    }
}

/// One selectable row of the Save Routine Changes sheet: a pending change
/// from `RoutineTemplateUpdate.pendingChanges`, named with the exercises it
/// affects.
struct RoutineChangeRow: Identifiable, Equatable {
    enum Label: Equatable {
        /// "Bench Press → Incline DB Press"
        case replacement(from: String, to: String)
        /// "Incline DB Press plan changes" — the exercise now in the slot.
        case planChanges(exercise: String)
    }

    var change: RoutineTemplateUpdate.PendingChange
    var label: Label
    /// Only for `.planChanges`.
    var plan: RoutinePlanChange?
    /// False when the routine no longer has what it would be written to. Shown,
    /// but can't be chosen.
    var isAvailable = true

    var id: RoutineTemplateUpdate.PendingChange { change }

    /// The localized row text.
    var title: String {
        switch label {
        case .replacement(let from, let to):
            return String(
                localized: "\(from) → \(to)",
                comment: "Save Routine Changes row: the routine's exercise (first) is replaced by the exercise used in this workout (second).")
        case .planChanges(let exercise):
            return String(
                localized: "\(exercise) plan changes",
                comment: "Save Routine Changes row: the plan edits made to this exercise during the workout. The placeholder is the exercise name.")
        }
    }
}

/// The sheet's rows for these slots, in workout order — per exercise, its
/// replacement row, then its plan-changes row (the order
/// `RoutineTemplateUpdate.pendingChanges` produces). Pure.
///
/// - Parameters:
///   - originalName: the name of the exercise a switched slot started with —
///     `PlanExercise.name` already holds the switched-in one.
///   - reviews: each slot against the routine as it is now; a slot without one
///     can't be saved. Nil skips that check.
func routineChangeRows(
    requests: [RoutineTemplateUpdate.SlotRequest],
    exercises: [PlanExercise],
    originalName: (UUID) -> String?,
    reviews: [PersistentIdentifier: RoutineTemplateUpdate.SlotReview]? = nil
) -> [RoutineChangeRow] {
    var currentNames: [PersistentIdentifier: String] = [:]
    for exercise in exercises {
        guard let id = exercise.routineExerciseID else { continue }
        currentNames[id] = exercise.name
    }
    let byID = Dictionary(
        requests.map { ($0.routineExerciseID, $0) },
        uniquingKeysWith: { first, _ in first })

    return RoutineTemplateUpdate.pendingChanges(for: requests).compactMap {
        change in
        guard let request = byID[change.routineExerciseID] else { return nil }
        let current = currentNames[change.routineExerciseID] ?? ""
        let review = reviews?[change.routineExerciseID]
        let isAvailable = reviews == nil || review != nil
        switch change.kind {
        case .replacement:
            let from =
                originalName(request.originalExerciseID)
                ?? String(localized: "Exercise")
            return RoutineChangeRow(
                change: change, label: .replacement(from: from, to: current),
                isAvailable: isAvailable)
        case .planChanges:
            return RoutineChangeRow(
                change: change, label: .planChanges(exercise: current),
                plan: RoutinePlanChange(
                    changed: request.changedSections, conflicts: review?.conflicts ?? [],
                    final: request.finalPlan, start: request.switchTimePlan,
                    base: review?.base ?? request.switchTimePlan),
                isAvailable: isAvailable)
        }
    }
}

// MARK: - Presentation

/// One presentation of the sheet: what it offers, frozen when Finish was
/// reached. A fresh value per presentation, so `.sheet(item:)` builds a fresh
/// sheet, and a fresh `RoutineChangeSelection`, every time.
struct RoutineChangesPresentation: Identifiable {

    /// The Exercise Order row.
    struct Order: Equatable {
        var isAvailable = true
        /// The routine was reordered meanwhile too; saving replaces that.
        var isConflicting = false
    }

    /// An exercise added during the session.
    struct Added: Identifiable, Equatable {
        /// Its session slot, so the same exercise added twice is two rows.
        var id: UUID
        var name: String
        var isAvailable = true
    }

    /// A line of the routine as it would be.
    struct Line: Equatable {
        var name: String
        /// The session slot of an exercise not in the routine yet.
        var addedSlotID: UUID?
    }

    let id = UUID()
    var rows: [RoutineChangeRow]
    var order: Order?
    var added: [Added] = []
    var outline = RoutineOutline()

    /// Nothing to offer: no sheet, only the plain finish confirmation.
    var isEmpty: Bool { rows.isEmpty && order == nil && added.isEmpty }

    /// The routine's blocks as they would be in this order, with these added,
    /// and with these exercises renamed (by routine slot).
    func lines(
        reorders: Bool, adding: Set<UUID>, renaming: [PersistentIdentifier: String] = [:]
    ) -> [Line] {
        outline.arranged(reorders: reorders, adding: adding).map { entry in
            switch entry {
            case .existing(let index):
                let names = outline.blocks[index].members.map {
                    renaming[$0.routineExerciseID] ?? $0.name
                }
                return Line(name: names.joined(separator: " + "))
            case .added(let slotID):
                return Line(
                    name: added.first { $0.id == slotID }?.name ?? "", addedSlotID: slotID)
            }
        }
    }

    /// What `selection` covers, as the sheet names it.
    func titles(of selection: RoutineTemplateUpdate.Selection) -> [String] {
        rows.filter { selection.changes.contains($0.id) }.map(\.title)
            + (selection.exerciseOrder ? [String(localized: "Exercise Order")] : [])
            + added.filter { selection.addedSlotIDs.contains($0.id) }.map(\.name)
    }
}

extension RoutineChangesPresentation {
    /// What the session leaves to save, held against the routine as it is now.
    /// Reads only. If the routine can't be read, everything shows as unable to
    /// be saved, and the workout can still be finished on its own.
    @MainActor
    init(
        plan: WorkoutPlan, sessionPlans: [UUID: SessionPlan],
        originalName: (UUID) -> String?, in ctx: ModelContext
    ) {
        let exercises = plan.blocks.flatMap(\.exercises)
        let requests = routineTemplateRequests(exercises: exercises, sessionPlans: sessionPlans)
        let structure = SessionStructure(plan: plan, sessionPlans: sessionPlans)
        var reviews: [PersistentIdentifier: RoutineTemplateUpdate.SlotReview] = [:]
        var review = RoutineTemplateUpdate.StructureReview()
        do {
            reviews = try RoutineTemplateUpdate.review(requests, in: ctx)
            review = try RoutineTemplateUpdate.reviewStructure(
                structure, slots: RoutineTemplateUpdate.routineExercisesByID(in: ctx), in: ctx)
        } catch {
            print("[RoutineTemplateUpdate] reading the routine failed:", error)
        }
        rows = routineChangeRows(
            requests: requests, exercises: exercises, originalName: originalName, reviews: reviews)
        if review.offersOrder {
            order = Order(
                isAvailable: review.hasRoutine,
                isConflicting: review.outline.wasReorderedMeanwhile)
        }
        added = exercises.compactMap { exercise in
            let slotID = exercise.routineSlotID
            guard exercise.isAdded else { return nil }
            if review.additions[slotID] != nil { return Added(id: slotID, name: exercise.name) }
            return review.unavailableSlotIDs.contains(slotID)
                ? Added(id: slotID, name: exercise.name, isAvailable: false) : nil
        }
        outline = review.outline
    }
}

// MARK: - Selection

/// What is checked, for one presentation of the sheet. Substitutions and plan
/// changes start checked, because the user made them on purpose and opts out;
/// the order and added exercises start unchecked, because they belong to the
/// workout unless the user says otherwise. Every row toggles on its own.
/// Never persisted. Pure.
struct RoutineChangeSelection: Equatable {
    enum CheckState: Equatable { case on, mixed, off }

    let rows: [RoutineChangeRow]
    /// The checked rows. A plan row is here while any of its sections is.
    private(set) var selected: Set<RoutineTemplateUpdate.PendingChange>
    private var sections: [RoutineTemplateUpdate.PendingChange: Set<RoutinePlanSection>]
    private(set) var savesOrder = false
    private(set) var addedSlotIDs: Set<UUID> = []
    private let offersOrder: Bool
    private let available: Set<UUID>

    init(
        rows: [RoutineChangeRow], order: RoutineChangesPresentation.Order? = nil,
        added: [RoutineChangesPresentation.Added] = []
    ) {
        self.rows = rows
        let rows = rows.filter(\.isAvailable)
        selected = Set(rows.map(\.id))
        sections = Dictionary(
            rows.compactMap { row in row.plan.map { (row.id, $0.changed) } },
            uniquingKeysWith: { first, _ in first })
        offersOrder = order?.isAvailable == true
        available = Set(added.filter(\.isAvailable).map(\.id))
    }

    init(_ presentation: RoutineChangesPresentation) {
        self.init(
            rows: presentation.rows, order: presentation.order, added: presentation.added)
    }

    func isSelected(_ id: RoutineTemplateUpdate.PendingChange) -> Bool {
        selected.contains(id)
    }

    /// The chosen sections of a plan row.
    func sections(of row: RoutineChangeRow) -> Set<RoutinePlanSection> { sections[row.id] ?? [] }

    func state(of row: RoutineChangeRow) -> CheckState {
        guard isSelected(row.id) else { return .off }
        return row.plan.map { sections(of: row) == $0.changed } ?? true ? .on : .mixed
    }

    /// A whole row. A partly chosen plan becomes wholly chosen.
    mutating func toggle(_ id: RoutineTemplateUpdate.PendingChange) {
        guard let row = rows.first(where: { $0.id == id }), row.isAvailable else { return }
        if state(of: row) == .on {
            selected.remove(id)
            if row.plan != nil { sections[id] = [] }
        } else {
            selected.insert(id)
            if let plan = row.plan { sections[id] = plan.changed }
        }
    }

    /// One section of a plan row, with those that depend on it.
    mutating func toggle(_ section: RoutinePlanSection, of row: RoutineChangeRow) {
        guard let plan = row.plan, row.isAvailable else { return }
        let chosen = plan.toggling(section, in: sections(of: row))
        sections[row.id] = chosen
        if chosen.isEmpty { selected.remove(row.id) } else { selected.insert(row.id) }
    }

    mutating func toggleOrder() {
        guard offersOrder else { return }
        savesOrder.toggle()
    }

    mutating func toggleAdded(_ slotID: UUID) {
        guard available.contains(slotID) else { return }
        addedSlotIDs.formSymmetricDifference([slotID])
    }

    /// The new names of the chosen substitutions, by routine slot.
    var renaming: [PersistentIdentifier: String] {
        rows.reduce(into: [:]) { names, row in
            if case .replacement(_, let to) = row.label, isSelected(row.id) {
                names[row.change.routineExerciseID] = to
            }
        }
    }

    var selection: RoutineTemplateUpdate.Selection {
        var result = RoutineTemplateUpdate.Selection(
            changes: selected, exerciseOrder: savesOrder, addedSlotIDs: addedSlotIDs)
        for row in rows where state(of: row) == .mixed {
            result.sections[row.change.routineExerciseID] = sections(of: row)
        }
        return result
    }

    /// Save Selected Changes is enabled only with something to save; zero
    /// selected is not quietly another action.
    var canSave: Bool { !selection.isEmpty }

    /// What Save Selected Changes records, or nil when it is disabled.
    var saveRequest: FinishRequest? {
        canSave ? .saveSelected(selection) : nil
    }
}

// MARK: - Sheet

extension RoutinePlanSection {
    var title: String {
        switch self {
        case .setsAndTargets: return String(localized: "Sets and Targets")
        case .rest: return String(localized: "Rest")
        case .effort: return String(localized: "Effort")
        case .tempo: return String(localized: "Tempo")
        case .warmups: return String(localized: "Warmup")
        case .techniques: return String(localized: "Techniques")
        case .cardioPlan: return String(localized: "Cardio Plan")
        case .notes: return String(localized: "Plan notes")
        }
    }

    /// The titles of `sections`, in the sheet's order.
    static func list(_ sections: Set<RoutinePlanSection>) -> String {
        allCases.filter(sections.contains).map(\.title).joined(separator: ", ")
    }
}

/// Save Routine Changes — shown at finish only when routine changes are
/// pending. It decides nothing itself: it returns the selected pending changes
/// (or none) and the caller hands them to `RoutineTemplateUpdate`.
struct RoutineChangesSheet: View {
    let routineName: String
    let presentation: RoutineChangesPresentation
    let onCancel: () -> Void
    let onFinish: (FinishRequest) -> Void

    @State private var selection: RoutineChangeSelection
    @State private var expanded: Set<RoutineTemplateUpdate.PendingChange> = []

    init(
        routineName: String,
        presentation: RoutineChangesPresentation,
        onCancel: @escaping () -> Void,
        onFinish: @escaping (FinishRequest) -> Void
    ) {
        self.routineName = routineName
        self.presentation = presentation
        self.onCancel = onCancel
        self.onFinish = onFinish
        _selection = State(initialValue: RoutineChangeSelection(presentation))
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(presentation.rows) { row in
                        changeRow(row)
                        if let plan = row.plan, expanded.contains(row.id) {
                            sectionRows(plan, of: row)
                        }
                    }
                } header: {
                    Text(
                        "Choose which changes to save to \u{201C}\(routineName)\u{201D}. Your workout will be recorded either way.",
                        comment: "Save Routine Changes sheet: explains the checklist. The placeholder is the routine's name."
                    )
                    .textCase(nil)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .padding(.bottom, 4)
                }
                if let order = presentation.order { orderSection(order) }
                if !presentation.added.isEmpty { addedSection }
            }
            .navigationTitle("Save Routine Changes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
            }
            .safeAreaInset(edge: .bottom) { actions }
        }
    }

    // MARK: Substitutions and plans

    private func changeRow(_ row: RoutineChangeRow) -> some View {
        HStack(spacing: 0) {
            CheckRow(
                title: row.title, state: selection.state(of: row), isAvailable: row.isAvailable
            ) {
                selection.toggle(row.id)
            } detail: {
                if let plan = row.plan, row.isAvailable {
                    let chosen = selection.sections(of: row)
                    Text(verbatim: RoutinePlanSection.list(chosen.isEmpty ? plan.changed : chosen))
                    let replaced = plan.conflicts.intersection(chosen)
                    if !replaced.isEmpty {
                        Text("Also changed in the routine: \(RoutinePlanSection.list(replaced)). Saving replaces it.")
                            .foregroundStyle(.orange)
                    }
                }
            }
            if row.plan != nil, row.isAvailable {
                let isExpanded = expanded.contains(row.id)
                Button {
                    withAnimation { expanded.formSymmetricDifference([row.id]) }
                } label: {
                    Image(systemName: "chevron.down")
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Choose parts of \(row.title)"))
                .accessibilityValue(isExpanded ? Text("Expanded") : Text("Collapsed"))
            }
        }
    }

    @ViewBuilder
    private func sectionRows(_ plan: RoutinePlanChange, of row: RoutineChangeRow) -> some View {
        let chosen = selection.sections(of: row)
        ForEach(RoutinePlanSection.allCases.filter(plan.changed.contains), id: \.self) { section in
            CheckRow(title: section.title, state: chosen.contains(section) ? .on : .off) {
                selection.toggle(section, of: row)
            } detail: {
                let companions = plan.companions(of: section)
                if !companions.isEmpty {
                    Text("Saved together with: \(RoutinePlanSection.list(Set(companions)))")
                }
                if plan.conflicts.contains(section) {
                    Text("Also changed in the routine. Saving replaces it.")
                        .foregroundStyle(.orange)
                }
            }
            .padding(.leading, 28)
        }
        // A cardio plan is only worth mentioning where there is one.
        let unchanged = Set(RoutinePlanSection.allCases).subtracting(plan.changed)
            .subtracting(plan.final.cardioSegments == nil ? [.cardioPlan] : [])
        if !unchanged.isEmpty {
            Text("Not changed: \(RoutinePlanSection.list(unchanged))")
                .font(.dsCaption)
                .foregroundStyle(.secondary)
                .padding(.leading, 28)
        }
    }

    // MARK: Order

    private func orderSection(_ order: RoutineChangesPresentation.Order) -> some View {
        Section {
            CheckRow(
                title: String(localized: "Exercise Order"), state: selection.savesOrder ? .on : .off,
                isAvailable: order.isAvailable
            ) {
                selection.toggleOrder()
            } detail: {
                if order.isAvailable {
                    let lines = presentation.lines(
                        reorders: true, adding: selection.addedSlotIDs, renaming: selection.renaming)
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        let name = line.addedSlotID == nil
                            ? line.name : String(localized: "\(line.name) (new)")
                        Text(verbatim: "\(index + 1). \(name)")
                    }
                    if order.isConflicting {
                        Text("The routine was also reordered. Saving replaces its order.")
                            .foregroundStyle(.orange)
                    }
                }
            }
        } footer: {
            Text("The routine’s exercises in this workout’s order.")
        }
    }

    // MARK: Added exercises

    private var addedSection: some View {
        Section {
            ForEach(presentation.added) { item in
                CheckRow(
                    title: item.name,
                    state: selection.addedSlotIDs.contains(item.id) ? .on : .off,
                    isAvailable: item.isAvailable
                ) {
                    selection.toggleAdded(item.id)
                } detail: {
                    if item.isAvailable { position(of: item) }
                }
            }
        } header: {
            Text("Added Exercises")
        } footer: {
            Text("Checked exercises are added to the routine with their plan from this workout.")
        }
    }

    /// Where it would go, given what else is checked.
    @ViewBuilder
    private func position(of item: RoutineChangesPresentation.Added) -> some View {
        let lines = presentation.lines(
            reorders: selection.savesOrder, adding: selection.addedSlotIDs.union([item.id]),
            renaming: selection.renaming)
        if let index = lines.firstIndex(where: { $0.addedSlotID == item.id }) {
            if index == 0 {
                Text("At the Beginning")
            } else {
                Text("After \(lines[index - 1].name)")
            }
        }
    }

    // MARK: Actions

    private var actions: some View {
        VStack(spacing: 8) {
            Button {
                onFinish(.finishOnly)
            } label: {
                Text("Finish This Workout Only")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)

            Button {
                if let request = selection.saveRequest { onFinish(request) }
            } label: {
                Text("Save Selected Changes")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!selection.canSave)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(.bar)
    }
}

/// A checkbox row with a caption underneath. One that can't be saved says so.
private struct CheckRow<Detail: View>: View {
    let title: String
    let state: RoutineChangeSelection.CheckState
    var isAvailable = true
    let action: () -> Void
    @ViewBuilder let detail: Detail

    var body: some View {
        Button {
            action()
            AppHaptics.play(.selectionChanged)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: symbol)
                    .imageScale(.large)
                    .foregroundStyle(state == .off ? Color.secondary : .accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title)
                        .foregroundStyle(isAvailable ? .primary : .secondary)
                    Group {
                        if isAvailable {
                            detail
                        } else {
                            Text("Won’t be saved: the routine or the exercise has changed since you started.")
                        }
                    }
                    .font(.dsCaption)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!isAvailable)
        // VoiceOver reads the state in words, not only the glyph. The value is
        // the single source of selection state: the `.isSelected` trait would
        // repeat "Selected" on a checked row and says nothing on an unchecked
        // one. The button trait comes from `Button`.
        .accessibilityValue(value)
    }

    private var symbol: String {
        guard isAvailable else { return "nosign" }
        switch state {
        case .on: return "checkmark.circle.fill"
        case .mixed: return "minus.circle.fill"
        case .off: return "circle"
        }
    }

    private var value: Text {
        guard isAvailable else { return Text("Not selected") }
        switch state {
        case .on: return Text("Selected")
        case .mixed: return Text("Partly selected")
        case .off: return Text("Not selected")
        }
    }
}

// MARK: - Finish confirmation flow

/// The active workout's finish confirmation: first the unfinished-exercises
/// alert when there are any (P7), then the plain Finish / Cancel dialog when
/// nothing is pending or the Save Routine Changes sheet when something is, and
/// the single-fire hand-off to `finish`. The caller decides which to present
/// (`nextFinishStep`).
///
/// Buttons only **record** a choice; what follows runs on a later main-actor
/// turn, after the alert, dialog or sheet has gone, so neither the sheet after
/// the alert nor the final navigation pop can race a dismissal.
struct FinishConfirmationFlow: ViewModifier {
    let routineName: String
    @Binding var unfinished: WorkoutFinalizer.Unfinished?
    @Binding var showFinishConfirm: Bool
    @Binding var routineChangesSheet: RoutineChangesPresentation?
    @Binding var pendingFinish: FinishRequest?
    /// Finish Anyway was chosen and the alert is gone. Finishes nothing itself.
    let onFinishAnyway: () -> Void
    let finish: (FinishRequest) -> Void

    @State private var choseFinishAnyway = false

    /// What the sheet's bottom action chose. Held until the sheet has fully
    /// dismissed (its `onDismiss`), then moved to `pendingFinish`. Cancel and
    /// swipe-to-dismiss leave it nil, so they finish nothing and write
    /// nothing.
    @State private var sheetFinishRequest: FinishRequest? = nil

    func body(content: Content) -> some View {
        content
            .alert(
                "Some exercises are unfinished",
                isPresented: Binding(
                    get: { unfinished != nil }, set: { if !$0 { unfinished = nil } }),
                presenting: unfinished
            ) { _ in
                Button("Return to Workout", role: .cancel) {}
                Button("Finish Anyway") { choseFinishAnyway = true }
            } message: { unfinished in
                Text("Partially completed: \(unfinished.partial)\nSkipped: \(unfinished.skipped)")
            }
            .onChange(of: choseFinishAnyway) { _, chosen in
                guard chosen else { return }
                Task { @MainActor in
                    choseFinishAnyway = false
                    onFinishAnyway()
                }
            }
            .confirmationDialog(
                "Finish this workout?",
                isPresented: $showFinishConfirm,
                titleVisibility: .visible
            ) {
                Button("Finish") { pendingFinish = .finishOnly }
                Button("Cancel", role: .cancel) {}
            }
            .sheet(
                item: $routineChangesSheet,
                onDismiss: {
                    pendingFinish = sheetFinishRequest
                    sheetFinishRequest = nil
                }
            ) { presentation in
                RoutineChangesSheet(
                    routineName: routineName,
                    presentation: presentation,
                    onCancel: { routineChangesSheet = nil },
                    onFinish: { request in
                        sheetFinishRequest = request
                        routineChangesSheet = nil
                    })
            }
            .onChange(of: pendingFinish) { _, request in
                guard request != nil else { return }
                // Next main-actor turn: the presenter's teardown has committed
                // by the time this runs. Consuming via `consumePendingFinish`
                // nils the slot first — the finish pipeline can only ever run
                // once per confirmation.
                Task { @MainActor in
                    guard let chosen = consumePendingFinish(&pendingFinish)
                    else { return }
                    finish(chosen)
                }
            }
    }
}
