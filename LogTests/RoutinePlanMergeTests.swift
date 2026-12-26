import XCTest

@testable import Log

/// P8: laying a session's plan changes over the routine's plan as it is now,
/// whole or by section. Pure values.
@MainActor
final class RoutinePlanMergeTests: XCTestCase {

    private typealias Plan = AlternativePrescriptionPayload
    private typealias Section = RoutinePlanSection
    private let all = Set(RoutinePlanSection.allCases)

    private func warmup(_ order: Int, reps: Int) -> WarmupStepSnapshot {
        WarmupStepSnapshot(order: order, kind: .fixedReps, reps: reps, weight: 40)
    }

    private func technique(_ order: Int, _ type: TechniqueType, sets: String? = nil) -> TechniquePlanSnapshot {
        TechniquePlanSnapshot(
            order: order, type: type, dropCount: 2, appliesToRaw: "lastWorkingSet",
            appliesToSetIndicesRaw: sets)
    }

    private var start: Plan {
        var p = Plan()
        p.sets = 3
        p.repMin = 8
        p.repMax = 10
        p.restSecondsBetweenSets = 90
        p.restSecondsAfterExercise = 120
        p.effortModeRaw = EffortMode.single.rawValue
        p.rir = 2
        p.rpe = 8
        p.tempo = "3-1-1-0"
        p.slotNotes = "Belt"
        p.warmupSteps = [warmup(0, reps: 8)]
        p.techniques = [technique(0, .dropset)]
        return p
    }

    private func cardio(_ seconds: Int) throws -> CardioSegmentPlan {
        try CardioSegmentPlan(groups: [
            CardioSegmentGroup(segments: [CardioSegment(kind: .work, durationSeconds: seconds)])
        ])
    }

    /// A plan that differs from `start` in every section.
    private func everythingChanged() throws -> Plan {
        var p = start
        p.sets = 5
        p.repMin = 5
        p.repMax = 6
        p.targetDistanceMeters = 1000
        p.targetDistanceUnitRaw = "km"
        p.restSecondsBetweenSets = 180
        p.restSecondsAfterExercise = nil
        p.effortModeRaw = EffortMode.custom.rawValue
        p.rir = nil
        p.rpe = nil
        p.customRIRTargets = [3, 2, 2, 1, 0]
        p.customRPETargets = [7, 8, 8, 9, 10]
        p.tempo = nil
        p.slotNotes = "No belt"
        p.warmupSteps = [warmup(0, reps: 5), warmup(1, reps: 3)]
        p.techniques = [technique(0, .restPause, sets: "4")]
        p.cardioSegments = try cardio(600)
        return p
    }

    func testChoosingEverythingGivesTheFinalPlan() throws {
        let final = try everythingChanged()
        XCTAssertEqual(SlotPlanBundle.changedSections(from: start, to: final), all)
        XCTAssertEqual(SlotPlanBundle.merging(final, changedFrom: start, onto: start), final)
    }

    func testChoosingNothingOrChangingNothingWritesNothing() throws {
        XCTAssertEqual(
            SlotPlanBundle.merging(
                try everythingChanged(), changedFrom: start, onto: start, sections: []), start)
        var routine = start
        routine.sets = 9
        XCTAssertEqual(SlotPlanBundle.merging(start, changedFrom: start, onto: routine), routine)
    }

    /// Each section alone writes that section and no other.
    func testASectionIsWrittenAlone() throws {
        var final = try everythingChanged()
        final.techniques = [technique(0, .restPause)]  // needs no particular set
        for section in Section.allCases {
            let result = SlotPlanBundle.merging(
                final, changedFrom: start, onto: start, sections: [section])
            XCTAssertEqual(
                SlotPlanBundle.changedSections(from: start, to: result), [section], "\(section)")
        }
    }

    func testEffortIsReplacedWhole() throws {
        var final = start
        final.effortModeRaw = EffortMode.progression.rawValue
        final.rir = nil
        final.rpe = nil
        final.rirStart = 4
        final.rirEnd = 1
        final.rpeStart = 6
        final.rpeEnd = 9
        // Meanwhile the routine got per-set targets.
        var routine = start
        routine.effortModeRaw = EffortMode.custom.rawValue
        routine.customRIRTargets = [2, 1, 0]
        routine.customRPETargets = [8, 9, 10]
        routine.sets = 4
        var expected = final
        expected.sets = 4
        XCTAssertEqual(SlotPlanBundle.merging(final, changedFrom: start, onto: routine), expected)
    }

    /// Stored values of the other modes survive a change within one mode.
    func testUnusedEffortValuesStayWhenTheModeDoes() {
        var routine = start
        routine.rirStart = 4
        routine.rirEnd = 1
        routine.customRIRTargets = [3, 2, 1, 0]
        var final = start
        final.rir = 0
        final.sets = 5
        var expected = routine
        expected.rir = 0
        expected.sets = 5
        XCTAssertEqual(SlotPlanBundle.merging(final, changedFrom: start, onto: routine), expected)
    }

    /// Per-set targets saved without the set count, and the other way round.
    func testPerSetTargetsFitTheSetsTheyLandOn() throws {
        let final = try everythingChanged()
        let effort = SlotPlanBundle.merging(
            final, changedFrom: start, onto: start, sections: [.effort])
        XCTAssertEqual(effort.sets, 3)
        XCTAssertEqual(effort.customRIRTargets, [3, 2, 2])
        XCTAssertEqual(effort.customRPETargets, [7, 8, 8])

        var custom = start
        custom.effortModeRaw = EffortMode.custom.rawValue
        custom.customRIRTargets = [2, 1, 0]
        var more = custom
        more.sets = 5
        more.customRIRTargets = [3, 3, 2, 1, 0]
        let sets = SlotPlanBundle.merging(
            more, changedFrom: custom, onto: custom, sections: [.setsAndTargets])
        XCTAssertEqual(sets.sets, 5)
        XCTAssertEqual(sets.customRIRTargets, [2, 1, 0, 0, 0])
    }

    /// A technique on set 5 can't be saved to a 3-set plan without the sets.
    func testATechniqueOnANewSetBringsTheSets() throws {
        let final = try everythingChanged()
        XCTAssertEqual(
            SlotPlanBundle.validSelection([.techniques], final: final, start: start, base: start),
            [.techniques, .setsAndTargets])
        let result = SlotPlanBundle.merging(
            final, changedFrom: start, onto: start, sections: [.techniques])
        XCTAssertEqual(result.sets, 5)
        XCTAssertEqual(result.techniques, final.techniques)
        XCTAssertEqual(result.rir, 2, "nothing else comes along")

        // The routine already has five sets: nothing extra is needed.
        var routine = start
        routine.sets = 5
        XCTAssertEqual(
            SlotPlanBundle.validSelection([.techniques], final: final, start: start, base: routine),
            [.techniques])
    }

    func testFewerSetsBringTheTechniquesThatMoved() throws {
        var before = start
        before.sets = 5
        before.techniques = [technique(0, .dropset, sets: "4")]
        var final = before
        final.sets = 3
        final.techniques = [technique(0, .dropset, sets: "2")]
        let result = SlotPlanBundle.merging(
            final, changedFrom: before, onto: before, sections: [.setsAndTargets])
        XCTAssertEqual(result, final)
    }

    /// Changes made to the routine meanwhile stay, field by field.
    func testRoutineEditsMadeMeanwhileStay() throws {
        var final = start
        final.sets = 5
        final.warmupSteps = [warmup(0, reps: 5)]
        var routine = start
        routine.repMax = 12
        routine.restSecondsBetweenSets = 60
        routine.tempo = "2-0-2-0"
        routine.techniques = []
        routine.slotNotes = "New bench"
        routine.warmupSchemeName = "Ramp"
        routine.setTemplates = [
            SetTemplatePayload(
                order: 0, kindRaw: SetKind.working.rawValue, targetReps: 12, targetWeight: 50,
                restSecondsAfter: nil)
        ]
        var expected = routine
        expected.sets = 5
        expected.warmupSteps = [warmup(0, reps: 5)]
        XCTAssertEqual(SlotPlanBundle.merging(final, changedFrom: start, onto: routine), expected)

        final.warmupSteps = []
        XCTAssertNil(
            SlotPlanBundle.merging(final, changedFrom: start, onto: routine).warmupSchemeName,
            "no steps, no scheme")
    }

    func testRangesNeverCross() throws {
        var final = start
        final.repMin = 9
        var routine = start
        routine.repMin = 4
        routine.repMax = 6
        let result = SlotPlanBundle.merging(final, changedFrom: start, onto: routine)
        XCTAssertEqual([result.repMin, result.repMax], [9, 10])
    }

    // MARK: - Choosing sections

    private func row(_ final: Plan, from start: Plan) -> RoutinePlanChange {
        RoutinePlanChange(
            changed: SlotPlanBundle.changedSections(from: start, to: final),
            final: final, start: start, base: start)
    }

    /// A technique on a new set and the set count go in and out together;
    /// everything else is independent.
    func testLinkedSectionsToggleTogether() throws {
        let plan = row(try everythingChanged(), from: start)
        XCTAssertEqual(plan.companions(of: .techniques), [.setsAndTargets])
        XCTAssertEqual(plan.companions(of: .setsAndTargets), [])
        XCTAssertEqual(plan.toggling(.techniques, in: []), [.techniques, .setsAndTargets])
        XCTAssertEqual(
            plan.toggling(.setsAndTargets, in: all), all.subtracting([.setsAndTargets, .techniques]))
        XCTAssertEqual(plan.toggling(.techniques, in: all), all.subtracting([.techniques]))
        for section in Section.allCases where section != .techniques {
            XCTAssertEqual(plan.toggling(section, in: []), [section])
        }
        // Whatever is tapped, what is shown is what is saved.
        var chosen: Set<Section> = []
        for section in Section.allCases + Section.allCases.reversed() + [.techniques, .rest] {
            chosen = plan.toggling(section, in: chosen)
            XCTAssertEqual(plan.completed(chosen), chosen, "\(section)")
        }
    }

    func testAnUnchangedSectionCannotBeChosen() {
        var final = start
        final.sets = 4
        XCTAssertEqual(row(final, from: start).toggling(.rest, in: []), [])
    }

    func testEveryNewStringIsTranslated() throws {
        let path = try XCTUnwrap(Bundle.main.path(forResource: "ko", ofType: "lproj"))
        let ko = try XCTUnwrap(Bundle(path: path))
        for key in [
            "%@ (new)", "Added Exercises", "Also changed in the routine. Saving replaces it.",
            "Also changed in the routine: %@. Saving replaces it.",
            "Checked exercises are added to the routine with their plan from this workout.",
            "Choose parts of %@", "Collapsed", "Exercise Order", "Expanded", "Not changed: %@",
            "Partly selected", "Saved together with: %@", "Sets and Targets",
            "Some Changes Not Saved", "The routine was also reordered. Saving replaces its order.",
            "The routine’s exercises in this workout’s order.",
            "Won’t be saved: the routine or the exercise has changed since you started.",
            "Your workout was saved to History. These changes no longer fit the routine and weren’t saved to it:\n%@",
        ] {
            XCTAssertNotEqual(ko.localizedString(forKey: key, value: key, table: nil), key, key)
        }
    }
}
