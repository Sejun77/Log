import Foundation

// ======================================================
// MARK: - Merging a session's plan into the routine (P8)
// ======================================================
//
// Three plans meet when an exercise's changes are saved to the routine:
//
//   start  the plan the session started the slot with (`switchTimePlan`)
//   final  the plan it ended with (`SessionPrescription.effective`)
//   base   the plan written to: the routine's slot *as it is now*, or the
//          prepared plan of a switched-in exercise
//
// Only what differs between start and final is written over base, so whatever
// was changed in the routine meanwhile stays, unless the session changed the
// same thing. The unit of choice is a **section**.

/// A part of a plan that can be saved to the routine on its own.
enum RoutinePlanSection: CaseIterable, Hashable {
    /// Sets, reps, duration and distance.
    case setsAndTargets
    case rest
    /// The mode with its single, progression and per-set values.
    case effort
    case tempo
    case warmups
    case techniques
    case cardioPlan
    case notes
}

extension SlotPlanBundle {

    private typealias Difference =
        (AlternativePrescriptionPayload, AlternativePrescriptionPayload) -> Bool

    /// What can differ in a section, one entry per value written on its own.
    private static func differences(in section: RoutinePlanSection) -> [Difference] {
        switch section {
        case .setsAndTargets:
            return [
                { $0.sets != $1.sets },
                { $0.repMin != $1.repMin }, { $0.repMax != $1.repMax },
                { $0.durationMinSeconds != $1.durationMinSeconds },
                { $0.durationMaxSeconds != $1.durationMaxSeconds },
                { $0.usesDuration != $1.usesDuration },
                { $0.targetDistanceMeters != $1.targetDistanceMeters
                    || $0.targetDistanceUnitRaw != $1.targetDistanceUnitRaw },
            ]
        case .rest:
            return [
                { $0.restSecondsBetweenSets != $1.restSecondsBetweenSets },
                { $0.restSecondsAfterExercise != $1.restSecondsAfterExercise },
            ]
        case .effort:
            return [{
                SessionPrescription.effortFields(of: $0) != SessionPrescription.effortFields(of: $1)
            }]
        case .tempo:
            return [{
                SlotAlternatives.trimmedOrNil($0.tempo) != SlotAlternatives.trimmedOrNil($1.tempo)
            }]
        case .warmups:
            return [{ $0.warmupSteps != $1.warmupSteps }]
        case .techniques:
            return [{ $0.techniques != $1.techniques }]
        case .cardioPlan:
            return [{ $0.cardioSegments != $1.cardioSegments }]
        case .notes:
            return [{
                normalizedOptionalNote($0.slotNotes ?? "") != normalizedOptionalNote($1.slotNotes ?? "")
            }]
        }
    }

    static func changedSections(
        from start: AlternativePrescriptionPayload, to final: AlternativePrescriptionPayload
    ) -> Set<RoutinePlanSection> {
        Set(RoutinePlanSection.allCases.filter { section in
            differences(in: section).contains { $0(start, final) }
        })
    }

    /// The sections where saving would replace something the routine changed
    /// meanwhile: a value the session changed that is also no longer what the
    /// routine had at the start (`original`). The same change made in both
    /// places is not a conflict.
    static func conflicts(
        saving final: AlternativePrescriptionPayload,
        changedFrom start: AlternativePrescriptionPayload,
        onto base: AlternativePrescriptionPayload,
        original: AlternativePrescriptionPayload
    ) -> Set<RoutinePlanSection> {
        changedSections(from: start, to: final).filter { section in
            let result = write([section], of: final, changedFrom: start, onto: base)
            return differences(in: section).contains { $0(result, base) && $0(base, original) }
        }
    }

    /// `base` with the chosen `sections` of what changed from `start` to
    /// `final`. A chosen section that didn't change writes nothing.
    ///
    /// Sets, reps, duration, distance and rest are independent values and are
    /// written one by one. Effort, warm-ups, techniques and the cardio plan are
    /// only meaningful whole, so each is replaced as a whole.
    ///
    /// - Parameter unusable: techniques of `base` the exercise can't use. The
    ///   session never had them, so replacing the techniques keeps them.
    static func merging(
        _ final: AlternativePrescriptionPayload,
        changedFrom start: AlternativePrescriptionPayload,
        onto base: AlternativePrescriptionPayload,
        sections: Set<RoutinePlanSection> = Set(RoutinePlanSection.allCases),
        keeping unusable: [TechniquePlanSnapshot] = []
    ) -> AlternativePrescriptionPayload {
        let chosen = validSelection(sections, final: final, start: start, base: base)
        var result = write(chosen, of: final, changedFrom: start, onto: base)
        if chosen.contains(.techniques) {
            let next = (result.techniques.map(\.order).max() ?? -1) + 1
            result.techniques += unusable.enumerated().map { i, technique in
                var technique = technique
                technique.order = next + i
                return technique
            }
        }
        return result
    }

    /// The sections actually written when the user picks `sections`: those that
    /// changed, plus any the picked ones can't do without.
    ///
    /// The one dependency: a technique can name a set by its number, so saving
    /// the techniques without the sets (or fewer sets without the techniques)
    /// could leave one on a set that doesn't exist. Then both are saved. The
    /// UI should use this too, so nothing is saved that isn't shown as chosen.
    static func validSelection(
        _ sections: Set<RoutinePlanSection>,
        final: AlternativePrescriptionPayload,
        start: AlternativePrescriptionPayload,
        base: AlternativePrescriptionPayload
    ) -> Set<RoutinePlanSection> {
        let changed = changedSections(from: start, to: final)
        let chosen = sections.intersection(changed)
        let pair: Set<RoutinePlanSection> = [.setsAndTargets, .techniques]
        guard pair.isSubset(of: changed), chosen.intersection(pair).count == 1,
            hasTechniqueOnMissingSet(write(chosen, of: final, changedFrom: start, onto: base))
        else { return chosen }
        return chosen.union(pair)
    }

    private static func hasTechniqueOnMissingSet(_ plan: AlternativePrescriptionPayload) -> Bool {
        guard let sets = plan.sets, sets > 0 else { return false }
        return plan.techniques.contains { ($0.appliesToSetIndices.max() ?? 0) >= sets }
    }

    private static func write(
        _ sections: Set<RoutinePlanSection>,
        of final: AlternativePrescriptionPayload,
        changedFrom start: AlternativePrescriptionPayload,
        onto base: AlternativePrescriptionPayload
    ) -> AlternativePrescriptionPayload {
        var result = base
        func copy<V: Equatable>(_ field: WritableKeyPath<AlternativePrescriptionPayload, V>) {
            if final[keyPath: field] != start[keyPath: field] {
                result[keyPath: field] = final[keyPath: field]
            }
        }
        /// Half a range changed here and the other half in the routine can
        /// cross; then the session's range is taken whole.
        func copyRange(
            _ low: WritableKeyPath<AlternativePrescriptionPayload, Int?>,
            _ high: WritableKeyPath<AlternativePrescriptionPayload, Int?>
        ) {
            copy(low)
            copy(high)
            guard final[keyPath: low] != start[keyPath: low]
                || final[keyPath: high] != start[keyPath: high],
                let l = result[keyPath: low], let h = result[keyPath: high], l > h
            else { return }
            result[keyPath: low] = final[keyPath: low]
            result[keyPath: high] = final[keyPath: high]
        }

        for section in sections {
            switch section {
            case .setsAndTargets:
                copy(\.sets)
                copyRange(\.repMin, \.repMax)
                copyRange(\.durationMinSeconds, \.durationMaxSeconds)
                copy(\.usesDuration)
                // A pair, so the two never disagree about whether a target exists.
                if final.targetDistanceMeters != start.targetDistanceMeters
                    || final.targetDistanceUnitRaw != start.targetDistanceUnitRaw
                {
                    result.targetDistanceMeters = final.targetDistanceMeters
                    result.targetDistanceUnitRaw = final.targetDistanceUnitRaw
                }
            case .rest:
                copy(\.restSecondsBetweenSets)
                copy(\.restSecondsAfterExercise)
            case .effort:
                writeEffort(of: final, to: &result)
            case .tempo:
                result.tempo = final.tempo
            case .warmups:
                result.warmupSteps = final.warmupSteps
                // The session doesn't know the scheme's name.
                result.warmupSchemeName = final.warmupSchemeName
                    ?? (final.warmupSteps.isEmpty ? nil : base.warmupSchemeName)
            case .techniques:
                result.techniques = final.techniques
            case .cardioPlan:
                result.cardioSegments = final.cardioSegments
            case .notes:
                result.slotNotes = final.slotNotes
            }
        }

        // Per-set targets saved without the sets (or the other way round) are
        // fitted to the count they land on, as the editor does. In any other
        // mode a stored list isn't used, so it is left as it is.
        if !sections.isDisjoint(with: [.setsAndTargets, .effort]),
            let sets = result.sets, sets > 0,
            WorkoutEffortTargetResolver.effortMode(
                for: SessionPrescription.effortFields(of: result)) == .custom
        {
            result.customRIRTargets = result.customRIRTargets.map {
                EffortTargetList.resized($0, to: sets)
            }
            result.customRPETargets = result.customRPETargets.map {
                EffortTargetList.resized($0, to: sets)
            }
        }
        return result.normalized()
    }

    /// A plan can also store values of the modes it isn't in, for switching
    /// back in the editor. In the same mode those stay; a mode change replaces
    /// everything, so no two modes' values are ever mixed.
    private static func writeEffort(
        of final: AlternativePrescriptionPayload, to plan: inout AlternativePrescriptionPayload
    ) {
        func mode(_ p: AlternativePrescriptionPayload) -> EffortMode {
            WorkoutEffortTargetResolver.effortMode(for: SessionPrescription.effortFields(of: p))
        }
        let used = mode(final)
        let all = used == .none || used != mode(plan)
        plan.effortModeRaw = final.effortModeRaw
        if all || used == .single {
            plan.rir = final.rir
            plan.rpe = final.rpe
        }
        if all || used == .progression {
            plan.rirStart = final.rirStart
            plan.rirEnd = final.rirEnd
            plan.rpeStart = final.rpeStart
            plan.rpeEnd = final.rpeEnd
        }
        if all || used == .custom {
            plan.customRIRTargets = final.customRIRTargets
            plan.customRPETargets = final.customRPETargets
        }
    }
}
