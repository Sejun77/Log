import Foundation
import SwiftData
import XCTest

@testable import Log

/// Opt-in migration rehearsal. Skipped unless both environment variables are
/// set, so a normal test run never opens anything outside memory:
///
///   TEST_RUNNER_LOG_REHEARSAL_STORE=/path/to/copy/default.store \
///   TEST_RUNNER_LOG_REHEARSAL_OUT=/path/to/dump.json \
///   xcodebuild test -only-testing:LogTests/MigrationRehearsalTests ...
///
/// It opens the store with the app's production schema (lightweight migration
/// happens here, exactly as on launch) and writes a deterministic JSON dump of
/// counts, relationships, ordering and values, so the same store dumped by two
/// builds can be compared byte for byte.
///
/// ONLY ever point it at a disposable copy: opening migrates the file in place.
/// It refuses any path under `Documents/Backup`.
@MainActor
final class MigrationRehearsalTests: XCTestCase {

    /// Must match `LogApp`'s `.modelContainer(for:)` list.
    static let productionSchema = Schema([
        Exercise.self, SetTemplate.self, RoutineExercise.self, RoutineBlock.self,
        RoutineVariant.self, Routine.self, WarmupStep.self, WarmupScheme.self,
        TechniquePlan.self, SlotPrescription.self, PlannedPrescriptionSnapshot.self,
        SetLog.self, WorkoutItem.self, Workout.self, AppState.self,
    ])

    private func rehearsalPaths() throws -> (store: URL, out: URL) {
        let env = ProcessInfo.processInfo.environment
        guard let store = env["LOG_REHEARSAL_STORE"], let out = env["LOG_REHEARSAL_OUT"]
        else { throw XCTSkip("Set LOG_REHEARSAL_STORE and LOG_REHEARSAL_OUT to rehearse.") }
        guard !store.contains("/Documents/Backup") else {
            throw XCTSkip("Refusing to open a backup in place; use a copy.")
        }
        return (URL(fileURLWithPath: store), URL(fileURLWithPath: out))
    }

    func testDumpRehearsalStore() throws {
        let paths = try rehearsalPaths()
        let container = try ModelContainer(
            for: Self.productionSchema,
            configurations: ModelConfiguration(url: paths.store))
        let ctx = ModelContext(container)
        let dump = try Self.dump(ctx)
        let data = try JSONSerialization.data(
            withJSONObject: dump, options: [.sortedKeys, .prettyPrinted])
        try data.write(to: paths.out)

        // P1: how many existing rows hold a value in the new fields (expected
        // 0 everywhere). Separate file, so the dump above stays comparable
        // with one made by a pre-P1 build.
        let items = try ctx.fetch(FetchDescriptor<WorkoutItem>())
        let p1: [String: Int] = [
            "itemsWithSessionOrder": items.filter { $0.sessionOrder != nil }.count,
            "itemsWithStatus": items.filter { $0.statusRaw != nil }.count,
            "setsWithSequence":
                try ctx.fetch(FetchDescriptor<SetLog>()).filter { $0.sequence != nil }.count,
            "appStatesWithLayout":
                try ctx.fetch(FetchDescriptor<AppState>()).filter { $0.sessionLayoutJSON != nil }.count,
        ]
        let p1Data = try JSONSerialization.data(withJSONObject: p1, options: [.sortedKeys])
        try p1Data.write(to: paths.out.appendingPathExtension("p1.json"))
    }

    // MARK: - Dump (legacy fields only, so every build can produce it)

    static func dump(_ ctx: ModelContext) throws -> [String: Any] {
        func count<T: PersistentModel>(_ t: T.Type) throws -> Int {
            try ctx.fetchCount(FetchDescriptor<T>())
        }
        let counts: [String: Int] = [
            "Exercise": try count(Exercise.self),
            "SetTemplate": try count(SetTemplate.self),
            "RoutineExercise": try count(RoutineExercise.self),
            "RoutineBlock": try count(RoutineBlock.self),
            "RoutineVariant": try count(RoutineVariant.self),
            "Routine": try count(Routine.self),
            "WarmupStep": try count(WarmupStep.self),
            "WarmupScheme": try count(WarmupScheme.self),
            "TechniquePlan": try count(TechniquePlan.self),
            "SlotPrescription": try count(SlotPrescription.self),
            "PlannedPrescriptionSnapshot": try count(PlannedPrescriptionSnapshot.self),
            "SetLog": try count(SetLog.self),
            "WorkoutItem": try count(WorkoutItem.self),
            "Workout": try count(Workout.self),
            "AppState": try count(AppState.self),
        ]

        let workouts = try ctx.fetch(FetchDescriptor<Workout>()).sorted {
            ($0.date, $0.id.uuidString) < ($1.date, $1.id.uuidString)
        }
        var reachableItems = 0, reachableSets = 0, reachableSnapshots = 0
        var itemsWithoutExercise = 0
        var workoutDumps: [[String: Any]] = []
        for w in workouts {
            reachableItems += w.items.count
            var groups: [[String: Any]] = []
            for group in groupItemsBySourceBlock(w.items) {
                var items: [[String: Any]] = []
                for item in group.items {
                    reachableSets += item.setLogs.count
                    if item.plannedPrescriptionSnapshot != nil { reachableSnapshots += 1 }
                    if item.exercise == nil { itemsWithoutExercise += 1 }
                    let logs = item.setLogs.sorted {
                        ($0.indexInExercise, $0.subIndex ?? -1, $0.timestamp)
                            < ($1.indexInExercise, $1.subIndex ?? -1, $1.timestamp)
                    }
                    items.append([
                        "exerciseID": item.exercise?.id.uuidString ?? "nil",
                        "exerciseName": item.exercise?.name ?? "nil",
                        "nameSnapshot": item.exerciseNameSnapshot ?? "nil",
                        "routineSlotID": item.routineSlotID?.uuidString ?? "nil",
                        "sourceBlockOrder": item.sourceBlockOrder.map { $0 as Any } ?? "nil",
                        "sourceExerciseOrderInBlock":
                            item.sourceExerciseOrderInBlock.map { $0 as Any } ?? "nil",
                        "snapshot": item.plannedPrescriptionSnapshot.map { s -> [String: Any] in
                            ["sets": s.sets ?? -1, "repMin": s.repMin ?? -1,
                             "repMax": s.repMax ?? -1, "rir": s.rir ?? -1,
                             "rpe": s.rpe ?? -1, "usesDuration": s.usesDuration]
                        } ?? [:],
                        "warmupBytes": item.warmupStepsSnapshotData?.count ?? 0,
                        "techniqueBytes": item.techniquePlansSnapshotData?.count ?? 0,
                        "sets": logs.map { l -> [Any] in
                            [l.indexInExercise, l.subIndex ?? -99, l.kindRaw, l.reps,
                             l.weight ?? -1, l.durationSeconds ?? -1, l.restSeconds ?? -1,
                             l.timestamp.timeIntervalSince1970, l.distanceMeters ?? -1]
                        },
                    ])
                }
                groups.append(["isSuperset": group.isSuperset, "items": items])
            }
            workoutDumps.append([
                "id": w.id.uuidString,
                "date": w.date.timeIntervalSince1970,
                "completedAt": w.completedAt?.timeIntervalSince1970 ?? -1,
                "routineName": w.routineName ?? "nil",
                "routineID": w.routineID?.uuidString ?? "nil",
                "notesLength": w.notes?.count ?? -1,
                "excludedFromPrefill": w.excludedFromPrefill,
                "summary": WorkoutSummary(workout: w).subtitle,
                "groups": groups,
            ])
        }

        let routines = try ctx.fetch(FetchDescriptor<Routine>()).sorted {
            ($0.order, $0.name) < ($1.order, $1.name)
        }
        let routineDumps: [[String: Any]] = routines.map { r in
            [
                "name": r.name,
                "blocks": r.blocks.sorted { $0.order < $1.order }.map { b -> [String: Any] in
                    [
                        "order": b.order, "isSuperset": b.isSuperset,
                        "exercises": b.exercises.sorted { $0.order < $1.order }.map { re in
                            [re.exercise?.name ?? "nil", re.slotID.uuidString,
                             re.prescription?.sets ?? -1, re.prescription?.repMin ?? -1,
                             re.prescription?.repMax ?? -1]
                        },
                    ]
                },
            ]
        }

        let exercises = try ctx.fetch(FetchDescriptor<Exercise>()).sorted {
            ($0.order, $0.name, $0.id.uuidString) < ($1.order, $1.name, $1.id.uuidString)
        }
        let appState = try ctx.fetch(FetchDescriptor<AppState>()).first

        return [
            "counts": counts,
            "integrity": [
                "orphanItems": counts["WorkoutItem", default: 0] - reachableItems,
                "orphanSets": counts["SetLog", default: 0] - reachableSets,
                "unreachableSnapshots":
                    counts["PlannedPrescriptionSnapshot", default: 0] - reachableSnapshots,
                "itemsWithoutExercise": itemsWithoutExercise,
            ],
            "workouts": workoutDumps,
            "routines": routineDumps,
            "exercises": exercises.map { [$0.order, $0.name, $0.id.uuidString] as [Any] },
            "appState": [
                "workoutStateRaw": appState?.workoutStateRaw ?? "nil",
                "activeWorkoutID": appState?.activeWorkoutID?.uuidString ?? "nil",
                "sessionPlansJSONLength": appState?.sessionPlansJSON?.count ?? -1,
            ],
        ]
    }
}
