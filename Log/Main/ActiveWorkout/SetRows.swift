import SwiftUI

/// The mark of a logged set: a check once it is saved, and until then words,
/// so the two can't be mistaken for each other.
struct LoggedMark: View {
    let isUnsaved: Bool

    var body: some View {
        if isUnsaved {
            Label("Not saved", systemImage: "exclamationmark.triangle.fill")
                .font(.dsCaption.weight(.semibold))
                .foregroundStyle(.orange)
        } else {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
        }
    }
}

// MARK: - UI for a single set entry

struct SetEntryRow: View {
    @FocusState private var focusedField: Field?
    private enum Field { case reps, weight }

    let index: Int
    let template: PlanSetTemplate
    let isLogged: Bool
    /// Logged, but the save failed.
    var isUnsaved = false
    let canLog: Bool
    /// Resolved per-set effort target label (e.g. "RIR 2"); nil = none shown.
    var effortTarget: String?
    /// When true the exercise is bodyweight: the weight field, "×" separator,
    /// and kg/lb label are hidden and logged sets save a nil weight.
    var isBodyweight: Bool = false
    @Binding var reps: String
    @Binding var weight: String
    var onLog: (Int, Double?) -> Void
    var onUndo: () -> Void

    init(
        index: Int,
        template: PlanSetTemplate,
        isLogged: Bool,
        isUnsaved: Bool = false,
        canLog: Bool,
        effortTarget: String? = nil,
        isBodyweight: Bool = false,
        reps: Binding<String>,
        weight: Binding<String>,
        onLog: @escaping (Int, Double?) -> Void,
        onUndo: @escaping () -> Void
    ) {
        self.index = index
        self.template = template
        self.isLogged = isLogged
        self.isUnsaved = isUnsaved
        self.canLog = canLog
        self.effortTarget = effortTarget
        self.isBodyweight = isBodyweight
        self._reps = reps
        self._weight = weight
        self.onLog = onLog
        self.onUndo = onUndo
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("#\(index)")
                    .font(.dsCaption)
                    .foregroundStyle(.secondary)
                if let kindLabel = template.kind.activeRowLabel {
                    Text(kindLabel)
                        .font(.dsBody.weight(.semibold))
                }
                if isLogged { LoggedMark(isUnsaved: isUnsaved) }
                Spacer()
                if let effortTarget {
                    Text(effortTarget)
                        .font(.dsCaption)
                        .foregroundStyle(.secondary)
                }
            }

            HStack(spacing: 12) {
                TextField("Reps", text: $reps)
                    .font(.dsBody.monospacedDigit())
                    .keyboardType(.numberPad)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 60)
                    .disabled(isLogged)
                    .focused($focusedField, equals: .reps)

                // Bodyweight exercises log reps only — hide the "×" separator,
                // weight field, and unit label.
                if !isBodyweight {
                    Text("×").foregroundStyle(.secondary).fixedSize()

                    // "0.0" placeholder signals decimal entry (the .decimalPad's
                    // "." key is easy to miss). It's the stable discoverability cue
                    // for working-set weight — a section footer caption was tried
                    // but jumped with the keyboard on first focus, so it was dropped.
                    TextField("0.0", text: $weight)
                        .font(.dsBody.monospacedDigit())
                        // Weight supports fractional plates (e.g. 2.5 kg) — decimal
                        // pad. Reps above stays `.numberPad` (integer-only).
                        .keyboardType(.decimalPad)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 70)
                        .disabled(isLogged)
                        .focused($focusedField, equals: .weight)

                    Text(Units.weightIsKg ? "kg" : "lb")
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }

                Spacer(minLength: 8)

                if isLogged {
                    Button("Undo") { onUndo() }
                        .buttonStyle(.bordered)
                } else {
                    Button("Log") {
                        let r = Int(reps) ?? template.targetReps
                        let w = isBodyweight ? nil : Double(weight)
                        onLog(r, w)
                    }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(DSColor.textInverse)
                    .disabled(!canLog)
                }
            }
            .frame(minWidth: 80)
        }
    }
}

// MARK: - UI for a single time-based set entry

struct TimeSetEntryRow: View {
    let index: Int
    let template: PlanSetTemplate
    let isLogged: Bool
    /// Logged, but the save failed.
    var isUnsaved = false
    let canLog: Bool
    /// Resolved per-set effort target label (e.g. "RIR 2"); nil = none shown.
    var effortTarget: String? = nil
    /// Cardio Slice 4 — the optional metrics draft for this set.
    ///
    /// **nil means "not a cardio exercise"**, and the row then renders exactly
    /// as it did before Slice 4: no Details disclosure, no extra height, no
    /// behavior change. Timed holds (Plank) pass nil, so the guarantee that
    /// they are untouched is structural rather than a matter of testing every
    /// path. Non-nil adds the collapsed Details section below the duration row.
    var cardioDraft: Binding<CardioEntryDraft>? = nil
    @Binding var duration: String
    var onStart: (Int) -> Void
    var onLog: (Int) -> Void
    var onUndo: () -> Void

    /// Seconds this row would start/log right now.
    ///
    /// `duration` is the total-seconds string the duration setter writes, so it
    /// can be empty (cleared) or, from an older build's draft, partial or
    /// larger than the app's bound. `DurationLimits.parseSeconds` resolves
    /// empty/non-numeric input to nil (falling back to the planned duration)
    /// and clamps anything oversized, so neither button can act on a negative
    /// or out-of-range value. The buttons, the setter's own value chip, and the
    /// cardio pace/speed preview all read this, so what the user sees is
    /// exactly what gets logged.
    private var resolvedDuration: Int {
        DurationLimits.parseSeconds(
            duration, max: DurationLimits.maxExerciseSeconds)
            ?? DurationLimits.normalizedExerciseDuration(
                template.durationSeconds) ?? 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("#\(index)")
                    .font(.dsCaption)
                if let kindLabel = template.kind.activeRowLabel {
                    Text(kindLabel)
                        .font(.dsBody.weight(.semibold))
                }
                if isLogged { LoggedMark(isUnsaved: isUnsaved) }
                Spacer()
                if let effortTarget {
                    Text(effortTarget)
                        .font(.dsCaption)
                        .foregroundStyle(.secondary)
                }
            }

            // Duration is picked with the app's scrolling duration setter, the
            // same control rest and routine prescriptions use. The binding
            // underneath is still the same total-seconds string, so
            // `resolvedDuration`, the planned-duration fallback, the clamp, and
            // draft persistence are all unchanged — only the input surface is.
            // Start / Log are handed to the setter so they stay on the value's
            // line while the wheels open below them.
            ActiveDurationSetter(
                secondsText: $duration, isDisabled: isLogged
            ) {
                if isLogged {
                    Button("Undo") { onUndo() }
                        .buttonStyle(.bordered)
                } else {
                    Button("Start") {
                        let d = resolvedDuration
                        guard d > 0 else { return }
                        onStart(d)  // just runs the set timer/overlay
                    }
                    .buttonStyle(.bordered)
                    .disabled(!canLog)

                    Button("Log") {
                        let d = resolvedDuration
                        guard d > 0 else { return }
                        onLog(d)  // persist + trigger rest
                    }
                    .buttonStyle(.borderedProminent)
                    .foregroundStyle(DSColor.textInverse)
                    .disabled(!canLog)
                }
            }

            // Cardio only. Placed below the primary row so the duration control
            // and Log button keep their exact position and tap targets, and so
            // the Log gate stays `d > 0` — metrics never block logging.
            if let cardioDraft {
                CardioDetailsSection(
                    draft: cardioDraft,
                    durationSeconds: resolvedDuration,
                    isLogged: isLogged
                )
            }
        }
    }
}
