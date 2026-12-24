# P1 migration verification — 2026-12-24

Evidence for P1 (additive history schema), implementation commit `e34cce4`,
base `6a1328c`. Counts and hashes only: no workout contents, names or stores
are recorded here or committed.

## Fields under test

All optional, default nil, no renames or removals:
`AppState.sessionLayoutJSON`, `WorkoutItem.sessionOrder`,
`WorkoutItem.statusRaw`, `SetLog.sequence`.

## Procedure

- **Source:** backup `LogContainer_2026_12_24_1009` (made 2026-12-24 before the
  `84bb75a` install). Verified against its `SHA256SUMS` before and after the
  rehearsal: intact. Never opened directly.
- **Copies:** five copies of its `default.store` (+ `-wal`, `-shm`) in the
  session scratchpad, each hash-checked against the backup first:
  - **A**: dumped by the pre-P1 build (baseline).
  - **B**: opened by the P1 build (Debug), then dumped.
  - **C**: never opened by the app; read-only SQLite baseline.
  - **D**: the P1 Debug app launched on it once in the Simulator.
  - **E**: opened by the P1 build compiled with the Swift optimizer.
- **Tool:** `LogTests/MigrationRehearsalTests` (opt-in through
  `TEST_RUNNER_LOG_REHEARSAL_STORE` / `TEST_RUNNER_LOG_REHEARSAL_OUT`; refuses
  any path under `Documents/Backup`). It opens the store with the production
  schema, which performs the lightweight migration exactly as app launch does,
  and writes a deterministic JSON dump. The dump covers:
  - counts of all 15 entities;
  - reachability: items, sets and snapshots not reachable from any workout;
  - every workout's exercise order as History groups it
    (`groupItemsBySourceBlock`) and its History summary line;
  - every set's stored values and every item's plan snapshot values;
  - routine block and slot order, exercise order, AppState.

  New-field values go to a separate file, so the main dump is comparable
  between builds.
- **Simulator:** iPhone 17 / iOS 26.5. The Simulator app's own store was set
  aside for the launch on copy D and restored byte-identical afterwards.
- **Not touched:** the phone, the real `Gym.Log` app, Log Verify, the backup.
  No rehearsal store was copied anywhere outside the scratchpad.

## Baseline (copy C, SQLite, read-only)

| Check | Value |
|---|---|
| `PRAGMA integrity_check` | ok |
| Workouts | 231 |
| Workout items | 1135 |
| Sets | 3771 |
| Routines | 14 |
| Exercises | 56 |
| Routine slots | 64 |
| Plan snapshots | 540 |
| AppState rows | 1 |
| Sum of reps / weight | 37066 / 114989.952 |

The pre-P1 dump (copy A) agrees on these counts.

## Results

| Comparison | Result |
|---|---|
| Dump of B (P1, Debug) vs A (pre-P1) | byte-identical, SHA-256 `fa4db057365b8be1…` |
| Dump of E (P1, `-O` whole module) vs A | byte-identical |
| SQLite figures of B vs C | identical (integrity, all counts, sums, disconnected counts) |
| New columns after migration (B) | all four present, 0 non-null values |
| New columns, pre-P1 store (C) | absent |
| Copy D after one app launch | integrity ok; same counts and sums; 0 values in the new columns |
| New-field values seen by the P1 build (B and E) | 0 items with session order, 0 with status, 0 sets with sequence, 0 AppState with layout |

So existing records stayed readable, counts, values, relationships and legacy
ordering are unchanged, and no existing record was given a value in a new
field.

## Tests

- Debug: `HistorySchemaCompatibilityTests` 10 (new): pass.
- Optimized (`SWIFT_OPTIMIZATION_LEVEL=-O`, whole module, Debug configuration;
  the app module was confirmed compiled with `-O`):
  `HistorySchemaCompatibilityTests`, `WorkoutItemGroupingTests`,
  `WorkoutResumeServiceTests`, `WorkoutSummaryTests` and the rehearsal on copy E,
  55 tests in total: pass.
- Builds: Debug and Release, generic iOS Simulator: succeed.

## Observation: records not linked to a workout (pre-existing)

These were already present in the backup and are **not caused by P1**. They
were counted identically before and after migration, and were not modified.

- 5 workout items have no workout. Each holds 1 set and 1 plan snapshot.
- 207 sets have no workout item.
- In total, 212 sets and 5 plan snapshots aren't reachable from any workout.
  History, Analytics and the chart never see them, because they read through
  workouts.

Origin unknown, probably from older builds before atomic saves and cascade
deletes. Any clean-up would be a separate, approved data change.

Also recorded for context: 121 items have no linked exercise (deleted
exercises; History shows their name snapshot). This is expected behavior.

## Known limitations

- The Simulator runs an older Core Data (`Persistence-1526`) than the phone
  (`Persistence-1634`); opening the phone-written store logs the expected
  "previously used on a build with Persistence-1634" message. The first
  migration on the newer framework happens at install, so back up first as
  usual.
- Lightweight migration is one-way. A pre-P1 build installed over a migrated
  store will probably fail to open it. Treat downgrades as unsupported.
- `LogTests` doesn't compile in the Release configuration because of a
  pre-existing Debug-only type (`MainThreadStallMonitor`), so the optimized
  check used Debug with `-O`. The Release app itself builds.
- History wasn't opened on screen in the launch on copy D. The dump exercises
  the same grouping and summary code History uses.
- Raw dumps and copies stayed in the temporary scratchpad. They are deliberately
  not committed, since they contain workout data.
