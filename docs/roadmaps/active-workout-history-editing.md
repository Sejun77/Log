# Log — Active Workout and History Editing Roadmap

**Status:** P0 and P0.1 merged into `main` (merge `57e171f`), P1 merged (merge `c14d786`), 2026-12-24; P2 and P2.1 merged (merge `68a3cb0`), 2026-12-24. P3 merged (merge `57124e9`), 2026-12-24. **Milestone 1 complete.** P4 merged (merge `e442c36`), 2026-12-25. P5 merged (merge `bafe468`), 2026-12-25. P6 merged (merge `5800841`), 2026-12-25. P7 merged (merge `32e2189`), 2026-12-26. P8 merged (merge `dc1e067`), 2026-12-26. **Milestone 2 complete and integration verified in the Simulator**, 2026-12-26 (merge `e6b425a`, four defects fixed). Nothing from Milestones 1 or 2 is installed on a device. Milestone 3 not started.  
**Last consolidated:** 2026-12-24  
**Source:** User-approved product decisions and Claude's read-only architecture audit.  
**Purpose:** Durable source of truth for implementation, independent of chat context.

> This is a product/implementation plan, **not** a claim that features are implemented. The coding agent must inspect the current repository before modifying code. Changes to agreed requirements need explicit user approval. Keep this document in the repository at `docs/roadmaps/active-workout-history-editing.md` and update its phase checklist as work is verified.

## 1. Non-negotiable principles

- Protect all existing user workout/routine data. No destructive testing or uninstall/reset of the production `Gym.Log` installation.
- Keep session edits separate from saved routines unless the user explicitly elects to save particular changes.
- Store actual logged performance independently of planned prescriptions. Never silently rewrite, drop or reassign actual performance when a plan changes.
- Use safe SwiftData persistence; no silent `try? save()`, no computed `persistentModelID` inside `#Predicate`, and exercise save-failure recovery in tests, including optimized builds where practical.
- Keep existing data compatible; prefer optional additive model fields with defined legacy fallbacks. Rehearse migrations only against a copy of a backup in a disposable environment.
- Prefer reusing existing editor architecture to duplicating full prescription-editing logic.
- Deliver and verify incrementally; do not merge/push/deploy to the real app without user approval.

## 2. Approved product requirements

### 2.1 Active Workout structure, navigation, completion

- Reorder exercises at any point, even if partially/fully logged. Preserve every logged set, exercise association, session progress, and currently selected exercise. Persist layout across quit/resume.
- Treat supersets as indivisible movable units with fixed membership and internal exercise order. Superset Jump should target the group's appropriate current round.
- Provide independent Jump to Exercise navigation without changing order, wiping drafts, or resetting logged sets. Jumping while rest runs preserves the timer; logging another set replaces the existing timer/notification/Live Activity with the new appropriate rest timer.
- Add exercises mid-workout; choose an insertion position (default after current exercise/superset), never splitting a superset. Allow full plan configuration. The new exercise is session-only by default and can optionally be added to the routine at Finish.
- Do not allow removing an exercise in an active workout; provide Skip and Unskip. **Exception (approved 2026-12-25):** an exercise added during the workout may be removed while it has no logged sets of any kind (working, warm-up or drop), to undo a mistaken addition. It then doesn't appear in History. During session distinguish untouched versus explicitly skipped. At Finish, zero logged sets => **Skipped** regardless of whether explicitly skipped; some but fewer-than-planned sets => **Partially Completed**; all prescribed sets => **Completed**. Preserve logged sets on skip. Do not offer removing skipped exercises from the saved routine.
- Keep skipped exercises in their original final session position in History (do not move to bottom). Workout overall remains Completed when user chooses Finish Anyway.
- Allow Finish at any point. When unfinished exercises exist, show nonblocking confirmation/counts with Return to Workout and Finish Anyway.
- Prevent reducing the prescribed working-set count below retained logged working sets. Handle warm-up/technique-generated sets according to their respective structures, not by blindly counting all sets.

### 2.2 Complete plan editing and substitutions

- Active Workout must be able to edit the full plan available in Routine Editor: warm-ups, technique plans, effort modes, per-set RIR/RPE progressions/custom targets, sets, reps/weights/duration/distance as relevant, rest, tempo, notes and cardio segments.
- Exercise substitution **Keep Current Plan** retains the session plan, including warm-ups; fixed-weight warm-ups may need a lightweight warning, and remain editable. **Reset Plan** uses defaults for the new exercise and does not force-open the full editor; editor remains accessible.
- Full final *session* prescription must be recorded in History, not the initial routine plan. Planned targets never overwrite actual set results.

### 2.3 Save Routine Changes

- Changes to the active session never automatically modify its saved routine.
- At Finish, provide **Exercise Order** checkbox, separate and unchecked by default.
- Newly added exercises can be explicitly added to the routine; default off.
- For prescription changes, default to one checkbox for the whole edited exercise plan, with expandable controls for saving chosen subsections (warm-ups, techniques, effort, etc.). Avoid invalid partially merged prescriptions.
- Keep substitutions/other existing save behaviors intact and merge only changed fields relative to the starting plan to avoid overwriting unrelated routine edits.

### 2.4 History display and editing

- Grouped History defaults to exercises in final session order (including skipped exercises), preserving supersets as groups.
- An alternate chronological view lists **individual** logged sets in explicit performed/manual order, even when consecutive sets belong to the same exercise. Exact timestamps need not be displayed.
- Exercise group order and chronological set order are **independent**. Editing one never silently reorders the other.
- Edit any completed/legacy workout from History without reopening a live session, timer or notification, and without affecting a saved routine.
- History editor can add/remove/reorder/substitute exercises; correct individual set data/notes; add/delete/reposition individual sets in chronological order; fully edit historical prescriptions; and edit workout start and finish times (duration derived, finish cannot precede start).
- Exercises added retrospectively may be placed anywhere in grouped exercise order; their sets anywhere in chronological sequence. Do not require a timestamp. Preserve existing timestamps internally, but **do not expose manual set timestamp editing**.
- On substitution with compatible tracking types, preserve all actual logged sets. For incompatible tracking, require explicit warning/confirmation or adjustment, never silently corrupt values. This feature is required for **History**. Changing active-session substitution behavior is not required by this roadmap.
- In History, superset structure is fixed: reorder an entire group; substitute an exercise within a group; do not split/combine groups or add/remove individual superset members. Whole-group deletion is allowed subject to deletion safeguards.
- Deleting an exercise containing logged sets requires confirmation; deleting an empty exercise does not. All deletions remain draft-only until Save.
- Editing a historical prescription must not reduce prescribed working sets below the number of remaining actual working sets; if actual sets are deleted first, reducing the prescription is permitted.
- Support **Edit → Save / Cancel**: drafts keep all changes isolated until a successful commit; failure keeps draft intact and retryable. Cancel discards changes.
- Include **Undo/Redo in the initial History editor**, for all draft edits including position, plan, exercise, set, time and dependent changes. Group dependent operations or restore related fields so undo/redo always produces a valid state. Undo history clears on successful Save or Cancel, and **does not persist between editing sessions**.
- Saving History changes recalculates relevant derived stats, PRs, volume, progress charts and summaries consistently; no stale caches or manual refresh requirements.
- Workouts lacking `completedAt` remain editable; retain the optional finish time unless explicitly set. Do not silently mark them completed.

### 2.5 Data and ordering semantics

- Distinguish exercise-group order from cross-exercise set sequence and from timestamps.
- Performed set results stay attached to their set identity even if repositioned. Prescription targets may be position-based, but any remapping behavior must be explicit, validated, and tested.
- Existing workout records must continue to sort/render as before when newly added fields are absent.

## 3. Audit-derived architecture (verify in code before use)

The read-only audit reported:

- `AlternativePrescriptionPayload` (`Services/SlotAlternatives.swift`) holds a full editable exercise plan, and `AlternativeDraftStore` (`Models/AlternativeDraft.swift`) runs existing Routine Editor UI using an in-memory scratch store. Reuse these for Active Workout and History.
- Session overlay `SessionPlan` and `AppState.sessionPlansJSON` cannot currently represent all plan fields. `WorkoutItemSnapshotWriter.populate` reportedly snapshots the start-of-workout plan, ignoring session edits.
- Workout items are reportedly created when a set is logged or an exercise switched; untouched/skipped exercises are absent from History.
- Resume and History ordering reportedly derive from original routine position, rather than session order. Timestamp is the main cross-exercise ordering signal.
- `WorkoutLifecycleService` already has an atomic save/rollback and cascade-loading pattern that should be reused carefully. Workout deletion in History/All Workouts reportedly has silent-save paths.
- Historical calendar, progress, PR and Analytics derivations depend on SwiftData `@Query` and `.onChange(of: workouts)` and **might** not refresh after an in-place edit. This is a hypothesis to test before altering refresh logic.
- `WorkoutSummary.exerciseCount = items.count` could count empty skipped items; adjust semantics after adding them.
- Optional additive fields proposed by audit (exact definitions must be verified against current schema): `AppState.sessionLayoutJSON`, `WorkoutItem.sessionOrder`, `WorkoutItem.statusRaw`, `SetLog.sequence`.
- Proposed historical draft: pure value-type `WorkoutEditDraft` with snapshot Undo/Redo and diff-based atomic persistence. Proposed shared History revision/invalidation only after successful changes.

Audit-recommended details (subject to code verification):

1. Track current session exercise by stable slot identifier, not only array index.
2. Persist layout with ordered blocks/slots, added exercise payloads, and skip IDs; on resume reconcile missing/unknown IDs safely.
3. Create missing `WorkoutItem`s at **Finish**, not at workout start, and snapshot final session plans/status/order/sequence within the same successful persistence operation.
4. Ensure all finish paths (early finish, normal finish, resumed session) use this logic.
5. Keep legacy sorting and status behavior when optional new fields are nil.
6. For History edits, load affected SwiftData object graphs before cascade deletion; match persistent IDs in memory rather than with predicates; recover safely after failed saves.
7. If necessary introduce app-level History revision notification/counter to invalidate derived UI after successful finish/delete/edit, without triggering expensive recomputations on every incidental event.

## 4. Phased implementation roadmap

Checklist values indicate completion only when implementation and appropriate verification evidence are documented.

### Milestone 1 — Persistence foundations (complete, 2026-12-24)

- [x] **P0 — History refresh & deletion safety:** Probe in-place edit refresh; implement simplest reliable invalidation; replace silent deletion saves with safe atomic error-handled path. No schema changes. Verify forced save failures, fresh-context rollback, and affected derived views.
- [x] **P1 — Additive schema & compatibility:** Optional session layout / item order / item status / set sequence fields with legacy fallbacks; test old data and migration against disposable copy of backup, never real store.
- [x] **P2 — Full session plan persistence:** Full payload in session JSON (backward-compatible) survives cold resume; reconcile quick editor and complete plan.
- [x] **P3 — Finish → History correctness:** Write final session prescription, group order, set sequence and exercise completion state; create zero-set skipped/untouched items at Finish; handle every finish path, and preserve legacy analytics/prefill semantics.

### Milestone 2 — Active Workout flexibility (complete, integration verified in the Simulator, 2026-12-26, merge `e6b425a`)

- [x] **P4 — Full in-session prescription editor:** Reuse complete scratch editor; Keep/Reset behavior; set count validation; routine remains unchanged.
- [x] **P5 — Session jump/reorder/skip:** Supersets indivisible; identity-based selection; rest timer unaffected by navigation; cold resume preserves layout; Finish accessible from any position.
- [x] **P6 — Add exercise:** Chosen insertion point, full plan and cold resume, optional routine source ID, session-only until explicit routine writeback.
- [x] **P7 — Finish confirmation:** Return to Workout / Finish Anyway for unfinished sets/exercises; correct History statuses.
- [x] **P8 — Save Routine Changes:** Selective plan sections, exercise order and added exercises, default-off controls, existing substitution integration, atomic writeback.

### Milestone 3 — History editing engine

- [ ] **P9 — Pure draft & Undo/Redo:** Workouts, full plans, exercise groups and individual set order; valid states and dependent action semantics; snapshot history scoped to draft.
- [ ] **P10 — Atomic History save:** Diff application and rollback with cascades loaded, failure preserves draft, legacy compatibility, post-success refresh; verify data-integrity and Release behavior.

### Milestone 4 — History editor UI (split into reviewable slices)

- [ ] **P11a — Basic editing workflow:** Enter Edit; Cancel/Save; workout start/end times, set value corrections, empty/filled deletion safeguards; Undo/Redo.
- [ ] **P11b — Exercise structure:** Add/remove/reorder exercises and supersets as units; complete session-order preservation; independent set-sequence editing.
- [ ] **P11c — Plans and substitutions:** Full prescription editing; compatible-substitution set preservation **required**; incompatible-type handling; set-count validation.
- [ ] **P11d — Integration:** Full History/Analytics/chart/PR update verification, retrospective insertion, edge cases and UI quality.

### Deferred / nonblocking

- Optional decorative badges/UI refinements; the underlying completed/partial/skipped **status must be available**.
- Optional reconciliation of legacy analytics behavior for workouts without `completedAt` (must not silently alter existing meaning).
- Preserving sets for *active-workout* substitution (not required by current History substitution decision).
- **Resuming after a relaunch:** the workout not opening by itself is fixed. The one lost tap on Resume workout didn't recur and stays open. See the Milestone 2 integration notes.

## 5. Phase dependencies

- P0: independent.
- P1: after P0 preferred.
- P2: independent of P1; coordinate JSON compatibility.
- P3: after P1 and P2.
- P4: after P2.
- P5: after P1; integrate with P3 and early finish.
- P6: after P5.
- P7: after P5.
- P8: after P4 and P6.
- P9: after P1.
- P10: after P9 and P0.
- P11a–d: after P10; full plan UI reuse from P4.

## 6. Testing and data-safety gates

- Test adapters, JSON decoding, sequence/order reconciliation, validation, overlay section merge and Undo/Redo as pure code where possible.
- Test SwiftData atomic success/failure, rollback, cascade loading in a fresh context, unrelated-record preservation and persisted reload in a new context.
- Test legacy rows with absent optional fields; nil completion time; zero-set skipped items; superset navigation/round order; changing prescribed sets after set deletion; set identity vs planned target position; historical stats after corrections.
- Rehearse schema migration using a copy in a disposable Simulator; compare counts and representative records, and never copy a migrated store back onto the phone.
- At key persistence milestones, verify optimized Release using **Log Verify** or disposable app data, not by exposing live production data to destructive paths.
- Track build/test commands, pass/fail, risks and branches in the implementation log below. Do not treat an unexecuted check as passed.

## 7. Progress log (update after each verified phase)

| Phase | Status | Branch / commit | Verification | Notes |
|---|---|---|---|---|
| P0 | Done, merged | `6d62e2c`, merged in `57e171f` | 2026-12-24: focused Debug tests on iPhone 17 / iOS 26.5 — `HistoryPersistenceTests` 10, `HistoryRefreshProbeTests` 3, `WorkoutLifecycleServiceTests` 17, plus callers `SessionNotesCommitTests` 10, `WorkoutExitNavigationTests` 12, `WorkoutExitFailureTests` 3, `RoutineTemplateUpdateTests` 68: all pass. Debug and Release Simulator builds succeed. | See P0 notes below |
| P0.1 | Done, merged | `2e949a3`, merged in `57e171f` | 2026-12-24: `EndActiveSessionTests` 5 (new), `HistoryPersistenceTests` 10, `HistoryRefreshProbeTests` 3, `WorkoutLifecycleServiceTests` 17, `SessionNotesCommitTests` 10: all pass. Simulator UI checks passed (see notes). Debug and Release Simulator builds succeed. | See P0.1 notes below |
| P1 | Done, merged | `e34cce4` (+ report `3efc717`), merged in `c14d786` | 2026-12-24: `HistorySchemaCompatibilityTests` 10 (new) pass in Debug; with the Swift optimizer (`-O`, whole module) `HistorySchemaCompatibilityTests`, `WorkoutItemGroupingTests`, `WorkoutResumeServiceTests`, `WorkoutSummaryTests` and the rehearsal: 55 pass. Migration rehearsal on disposable copies of backup `LogContainer_2026_12_24_1009`: identical before/after. Debug and Release Simulator builds succeed. | See P1 notes below |
| P2 | Merged | P2 `0a6a775`, P2.1 `958f725`; merge `68a3cb0` (pushed) | 2026-12-24: `SessionPrescriptionTests` 15 (new) plus 15 related classes (switch, resume, session plan, alternatives, routine update, lifecycle): 412 tests pass in Debug. With `-O` (whole module): 114 tests pass. Debug and Release Simulator builds succeed. Simulator start/resume check passed (see notes). P2.1: `SessionPrescriptionTests` 23 (8 new); 18 classes, 489 tests pass in Debug; 80 tests pass with `-O`; Debug and Release builds succeed. | See P2 and P2.1 notes below |
| P3 | Merged | `70207cd`, presentation fix `c93f5e7`; merge `57124e9` (pushed) | 2026-12-24: `WorkoutFinalizerTests` 14 (new) plus 34 related classes (lifecycle, History, summary, grouping, analytics, prefill, CSV, switch, resume, session plans, localization): 782 tests pass in Debug. With `-O` (whole module), 10 classes: 138 pass. Debug and Release Simulator builds succeed. Presentation fix: `HistoryItemStatusLabelTests` 6 (new) with 6 related classes, 183 pass in Debug; 20 pass with `-O`; both builds succeed. | See P3 notes below |
| P4 | Merged | slice 1 `b85ed4a`, slice 2 `47aae03`; merge `e442c36` (pushed) | 2026-12-25: `SessionPlanEditingTests` 23 (new). Full `LogTests` (2,942 tests, 1 opt-in skip): 0 failures in Debug and with `-O`, run one after the other; `MainThreadStallMonitorTests.test_recordsALongPass`, which failed under parallel load in slice 1, passes in both. `PlanEditorTests` (5 UI tests) pass on disposable Simulators. Debug and Release Simulator builds succeed. | See P4 slice 1 and slice 2 notes below |
| P5 | Merged | slice 1 `a3a5c3d`, slice 2 `19dff5d`; merge `bafe468` (pushed) | 2026-12-25: `SessionLayoutTests` 31 (new). Full `LogTests` (2,974 tests, 1 opt-in skip): 0 failures in Debug and with `-O`, run one after the other. UI tests on disposable Simulators: `SessionLayoutUITests` 4 (new) and `PlanEditorTests` 5 pass. Debug and Release Simulator builds succeed. | See P5 slice 1 and slice 2 notes below |
| P6 | Merged | slice 1 `bb5221e`, slice 2 `f3ea7f5`; merge `5800841` (pushed) | 2026-12-25: `SessionAddedExerciseTests` 24 (new). Full `LogTests` (2,998 tests, 1 opt-in skip): 0 failures in Debug and with `-O`, run one after the other. UI tests on disposable Simulators: `SessionLayoutUITests` 6 (2 new) and `PlanEditorTests` 5 pass. Debug and Release Simulator builds succeed. | See P6 slice 1 and slice 2 notes below |
| P7 | Merged | `7a364d8`; merge `32e2189` (pushed) | 2026-12-26: `UnfinishedWorkoutTests` 16 (new). Full `LogTests` (3,014 tests, 1 opt-in skip): 0 failures in Debug and with `-O`, run one after the other. UI tests on disposable Simulators: `SessionLayoutUITests` 9 (3 new) and `PlanEditorTests` 5 pass. Debug and Release Simulator builds succeed. | See P7 notes below |
| P8 | Merged | slice 1 `050226f`, slice 2 `50052c6`; merge `dc1e067` (pushed) | 2026-12-26: `FinishRoutineUpdateTests` 26, `RoutinePlanMergeTests` 13 (new). Full `LogTests` (3,055 tests, 1 opt-in skip): 0 failures in Debug and with `-O`, run one after the other. UI tests on disposable Simulators: `SessionLayoutUITests` 11 (2 new in P8) and `PlanEditorTests` 5 pass. Debug and Release Simulator builds succeed. | See P8 slice 1 and slice 2 notes below |
| P9 | Not started | — | — | |
| P10 | Not started | — | — | |
| P11a | Not started | — | — | |
| P11b | Not started | — | — | |
| P11c | Not started | — | — | |
| P11d | Not started | — | — | |

### Milestone 1 summary (complete, 2026-12-24)

| Phase | Merge | Key evidence |
|---|---|---|
| P0 / P0.1 | `57e171f` | History refresh revision; atomic deletion and Routine Editor end; forced-failure tests; Simulator UI checks |
| P1 | `c14d786` | Optional fields; migration rehearsal on disposable copies of backup `LogContainer_2026_12_24_1009`, dumps byte-identical before/after |
| P2 / P2.1 | `68a3cb0` | Complete session prescription in session JSON; cold-resume Simulator check; unsaved banner, Retry, exit safeguards |
| P3 | `57124e9` | Final prescriptions, every exercise with status and order, set sequence, inside Finish's single save; both finish paths |

- **Last verification:** P3 782 Debug tests over 35 classes, 138 with `-O`; the presentation fix added 183 Debug and 20 `-O` tests. The merged tree is identical to the tested commit. Debug and Release Simulator builds succeed.
- **Limitations carried forward:**
  - **Device:** none of P0–P3 is installed; the real `Gym.Log` still runs `84bb75a`. The first device install will run the P1 lightweight migration on the newer Core Data framework: back up first and treat downgrades as unsupported.
  - **Not seen on screen:** the P2.1 unsaved banner and alert and P3's "Skipped" / "Partially Completed" History labels were verified by tests only.
  - **Release tests:** `LogTests` doesn't compile in the Release configuration (Debug-only `MainThreadStallMonitor`); optimized checks use Debug with `-O`.
  - **Not done by P3:** sequence follows the latest re-logging time. A never-logged exercise deleted mid-workout gets no item. Pre-existing disconnected records (5 items, 207 sets) are untouched.
  - **Cold-start resets:** `RootTabView.checkForActiveSession` / `BootstrapRoot` still use `try? save()` (stale-pointer clean-ups only).

### P0 notes (2026-12-24)

- **Confirmed:** an in-place edit (a logged set, a completion, a changed date) leaves the fetched `[Workout]` equal, so `.onChange(of: workouts)` never runs for it (`HistoryRefreshProbeTests`). Affected caches: History calendar days, `ProgressChart` points and PR markers, `AnalyticsView`. Recent Workouts and All Workouts summaries are computed in `body` and already refreshed.
- **Invalidation:** `HistoryRevision.shared` (`Log/Services/HistoryRevision.swift`), an `ObservableObject` counter.
  - `didPersistChange()` is called only after a successful save: `WorkoutLifecycleService.finish`, `discard` and `deleteFromHistory`.
  - The three caches also recompute on `historyRevision.value`. Views opened later compute on appear or `initial: true`.
  - **P10/P11 must call `didPersistChange()` after a successful History save.**
- **Deletion:** `WorkoutLifecycleService.deleteFromHistory(_:activeWorkoutID:in:save:history:)`.
  - Loads the cascade, then deletes through `ModelContextSave.atomically`.
  - Refuses the active workout.
  - `HistoryWorkoutDeletion` maps the result for History and All Workouts: success haptic only after the save; a new "Couldn’t Delete Workout" alert (en/ko) on failure; the existing active-workout alert.
- **Not covered:**
  - Save & Exit and per-set logging don't bump the revision. This avoids recomputing on every set; Finish refreshes.
  - Exercise deletion (`ExerciseDeletionService`) nullifies `WorkoutItem.exercise` in place without a bump.
  - `RoutineEditor.endActiveSessionIfAny` still finishes a workout with a silent save and no bump (left for P3).
  - The SwiftUI wiring (`onChange` on the revision, alerts) was compiled but not exercised in a UI run.

### P0.1 notes (2026-12-24)

- **Confirmed unsafe transition:** Routine Editor → Start New (`RoutineEditor.endActiveSessionIfAny`).
  - It set `completedAt`, cleared rest notifications and persisted timer state **before** saving, and cleared only part of the active AppState (`sessionPlansJSON`, `activeBlockIndex` and `activeExerciseIndex` were left behind).
  - It then ran `try? ctx.save()` and always started the new workout.
- **Fix:** a new `WorkoutLifecycleService.endActiveSession(workoutID:in:now:save:history:)` fetches the workout by its stored `id` and reuses `finish`, so it is atomic, clears the whole active state and bumps `HistoryRevision` only on success.
  - The editor starts the new workout only when that succeeds.
  - Rest notification and timer clean-up and `activeGuard.endSession()` run only after success.
  - On failure: the "Couldn’t End Workout" alert (en/ko) and a rejected haptic; the old session stays active and nothing new starts.
  - A missing workout still only clears the stale state, as before.
- **Related paths checked and left unchanged:** the cold-start resets in `RootTabView.checkForActiveSession` and the `BootstrapRoot` reset. They still `try? save()`, but only clear a pointer to a missing or unresumable workout: no workout data is changed and no session starts. Candidates for a later reliability pass.
- **Simulator UI checks** (iPhone 17 / iOS 26.5, Debug, `--ui-testing` fixture data only; a temporary XCUITest plus a Debug-Simulator-only delete-failure switch, both removed before commit, 0 references in source and the Release binary):
  - after finishing a workout, the History calendar marks today, the progress chart gains today's point and Recent Workouts lists it;
  - Analytics (Real History) volume shows the new session (960 → 480 for the last week, running total 38,400 → 38,880);
  - deletes from History and All Workouts remove only the chosen row;
  - a forced delete failure shows "Couldn’t Delete Workout" in both screens, and the row stays.
- **Limit of the UI checks:** the workout runs in the Routines tab, so returning to History or Settings also triggers `onAppear`. The on-screen checks therefore show that refresh happens, but can't isolate the revision counter from `onAppear`; `HistoryRefreshProbeTests` and `HistoryPersistenceTests` do that. The Start New failure alert was verified by unit tests only (the UI flow needs a second routine); the same alert-after-alert pattern was verified on screen for deletion.

### P1 notes (2026-12-24)

- **Fields (all optional, default nil, no renames or removals):** `AppState.sessionLayoutJSON: String?`, `WorkoutItem.sessionOrder: Int?`, `WorkoutItem.statusRaw: String?`, `SetLog.sequence: Int?`. New `WorkoutItemStatus` enum (`completed`, `partial`, `skipped`) and a read-only `WorkoutItem.status` (nil for nil or an unknown raw value; the raw value is kept as stored). Nothing writes the new fields yet, and no existing record is back-filled.
- **Fallbacks:**
  - `sessionLayoutJSON`: not read anywhere; sessions and resume use the routine layout whatever it holds (pinned by a test).
  - `sessionOrder`: `groupItemsBySourceBlock` sorts groups by it **only when every item has one** (group key = lowest member value; superset members keep authoring order). Any nil → the unchanged `sourceBlockOrder` rule, so a mixed workout is never half-sorted.
  - `statusRaw`: nothing presents it yet; History is unchanged.
  - `sequence`: new `SetSequence.chronological` uses it only when every set has one, otherwise `timestamp`; ties keep input order. Not yet called by any screen (P5/P9 will).
- **Migration rehearsal** (`LogTests/MigrationRehearsalTests`, opt-in via `TEST_RUNNER_LOG_REHEARSAL_STORE`/`_OUT`, refuses paths under `Documents/Backup`):
  - Source: backup `LogContainer_2026_12_24_1009`, hash-verified intact before and after; only copies under the session scratchpad were opened. Nothing was copied to the phone.
  - Baseline: the pre-P1 build dumped copy A (counts of all 15 entities, orphan/reachability counts, every workout's grouped item order, snapshot values, every set's values, routine block/slot order, exercise order, AppState). SQLite on untouched copy C: integrity ok; 231 workouts, 1135 items, 3771 sets, 14 routines, 56 exercises, 64 slots, 540 snapshots; sum reps 37066, sum weight 114989.952; 5 orphan items, 207 orphan sets (pre-existing, unchanged).
  - P1: copy B opened with the P1 schema (lightweight migration). Dump **byte-identical** to the baseline (SHA-256 `fa4db057…`); SQLite figures identical; the four new columns exist with 0 non-null values. The same held for copy E under the optimized build.
  - App: the P1 Debug app was launched once in the Simulator on copy D (Simulator's own store set aside and restored byte-identical afterwards). It opened normally with the real routines; afterwards the store still had identical counts and sums and 0 values in the new columns.
  - Expected noise: "Persistence-1634 … now running on Persistence-1526" (phone-written store opened by the Simulator), see memory note on store versions. Rehearsal stores must never go back to the phone.
- **Pre-existing disconnected records (not a P1 regression, not modified):** 5 workout items without a workout (1 set and 1 snapshot each) and 207 sets without an item; identical before and after migration. Full report: `docs/roadmaps/p1-migration-verification-2026-12-24.md`.
- **Risks / notes for later phases:**
  - `LogTests` doesn't compile in the Release configuration (a pre-existing Debug-only type, `MainThreadStallMonitor`); the optimized check used Debug with `-O` instead.
  - Older builds opening a P1 store: lightweight migration is one-way. A pre-P1 build installed over a P1 store would likely fail to open it; treat downgrades as unsupported and keep the backup procedure.
  - Writers (P3/P5/P9) must set `sessionOrder` / `sequence` on **every** item / set of a workout, or the all-or-nothing rule falls back to legacy order.
  - The rehearsal used Simulator Core Data (Persistence-1526); the phone runs a newer one. A real-device migration is first exercised on install; back up first as usual.

### P2 notes (2026-12-24)

- **Confirmed gap:** only the quick-edit `SessionPlan` fields were persisted, and only after an Edit Plan close or a switch (never at start). On a cold resume, an unswitched slot's warm-ups, techniques, effort mode and progression, custom targets, cardio segments, slot note and set templates were re-read from the **live routine**, so a routine edited during a workout changed that workout. Switched slots were already restored from their `WorkoutItem` snapshots.
- **Representation:** no second prescription model and no schema change. `SessionPlan.basePlan: SessionBasePlan?` (inside the existing `AppState.sessionPlansJSON`) holds the slot's complete base, `SlotPlanBundle.switchTimePlan(of:)` (an `AlternativePrescriptionPayload`), plus its set templates and whether a prescription snapshot existed. It is frozen at workout start and re-frozen after each switch (Keep, Reset, prepared alternative).
- **Single rule for the effective prescription:** `SessionPrescription.effective` = `SlotPlanBundle.overlaying(quick edits, over: sessionBaseline, onto: base)`, the same definition Save Routine Changes already uses. Quick-edit fields win only where the user changed them; everything else comes from the base. Quick edits never write the base; only start and a switch do.
- **Resume:** `freezeOrRestore` restores each slot's base into the plan's snapshots and templates (equipment and setup notes still come from the `Exercise`), writing nothing. A slot without a base (new workout, or a session saved by a pre-P2 build) is frozen from the plan as built, with one persist. Tempo and notes are captured raw so a restore is exact and shows no phantom edit.
- **Persistence:** `SessionPrescription.persist` encodes first. An encoding failure (e.g. a non-finite number) now throws and leaves the stored JSON in place; it used to write nil through `try?`. A failed save stays pending (no rollback) and is logged. `decode` is per slot, so one unreadable entry, or an unreadable base, costs only that slot. It used to drop every slot's edits. Set logging still writes no session plans. A switch is still one write.
- **Finish / Save & Exit / Discard:** unchanged. The plans live in AppState: Save & Exit keeps them, a failed Finish rolls back to them, a successful Finish or Discard clears them. Completed workouts are not touched.
- **Simulator check** (iPhone 17 / iOS 26.5, Debug, temporary XCUITest removed before commit):
  - started the fixture workout; the store then held a `basePlan` for the slot (3 sets, 3 templates);
  - changed the routine's set count to 6 directly in the disposable Simulator store, relaunched without `--ui-testing` and resumed;
  - the screen showed the frozen 3 sets ("Logged 0/3"), with no edit marker, and the stored session JSON was byte-identical (restore wrote nothing).
- **Risks / follow-ups:**
  - P3 must write `effective` into History at Finish; P2 only makes it available.
  - The cardio plan is stored as a structure and re-encoded on restore. Byte-level differences are possible, but the content and segment IDs are kept. A segment payload this build can't decode is not carried.
  - The base of a session saved by a pre-P2 build is frozen at its first P2 resume, from the routine as it is then (the old behavior). It is frozen from that point on.
  - ~~Session-plan persist failures are still only logged (no UI).~~ Addressed in P2.1 below.
  - Device-level verification awaits an approved install.

### P2.1 notes: persistence reliability (2026-12-24)

- **Merge:** merged into `main` with `--no-ff` as `68a3cb0` (P2 `0a6a775`, P2.1 `958f725`, base `77dc1a9`) and pushed 2026-12-24. The merged tree is identical to the tested `958f725`, so tests were not re-run. Not installed on any device; the banner/alert and the Routine Editor finish path remain as noted below.

- **Writers of `AppState.sessionPlansJSON`:** `persistSessionPlans` (start freeze or legacy freeze on resume, Edit Plan dismissal, after a switch, and now Retry / backgrounding / before Save & Exit and Finish) and `WorkoutLifecycleService.clearActiveAppState` (successful Finish or Discard, which clear it by design). Restoration only reads. Set logging never writes it.
- **Typed failures:** `SessionPrescription.PersistError` is `.encoding` (nothing written; recurs until the plans change) or `.save` (the JSON stays pending in the context, and a retry or any later save may store it).
- **State:** `SessionPlanSaveState` (in the view as `sessionPlanSave`) records the last outcome. While unsaved, the store holds the last successfully persisted plans and the in-memory plans hold the user's latest. A retry re-encodes the in-memory plans in full, so it also recovers a pending write that another operation's rollback discarded. The state errs toward "unsaved": an unrelated save can commit a pending JSON without it knowing.
- **Feedback:** a non-blocking top banner, "Plan changes not saved. They'll be lost if the app closes.", with **Retry**. It shows until a persist succeeds. Nothing claims that unsaved changes survive termination.
- **Retry points:** the banner, the app moving to the background (and, with the Edit Plan sheet open, its in-memory edits are now committed and persisted on backgrounding), before Save & Exit, before Finish. Set logging still has no session-plan write.
- **Transitions:**
  - Save & Exit retries first. If the save still fails, the existing "Couldn't Save Workout" alert keeps the user in the workout. If encoding fails, "Plan Changes Not Saved" offers **Stay** or **Exit Anyway**; Exit Anyway resumes later with the last saved plans.
  - Finish retries first, then proceeds. A successful Finish clears the plans by design; Save Routine Changes reads the in-memory plans. A failed Finish keeps the workout active with the plans stored as well as they can be.
  - Discard deletes them, as intended.
- **Tests (new, in `SessionPrescriptionTests`):**
  - encoding failure: reported as encoding, last saved plans recoverable, then stored once encodable;
  - save failure: reported as save, last saved plans recoverable;
  - retry success clears the state;
  - retry after another operation's rollback;
  - Save & Exit blocker mapping;
  - Save & Exit retries before leaving;
  - Exit Anyway resumes with the last saved plans;
  - Finish with unsaved plans, including failures at both saves and the conservative state.
- **Not verified visually:** the banner and the alert. A save failure can't be forced in the running app without a test seam in the UI. Strings have Korean translations.
- **Remaining:** `RoutineEditor.endActiveSessionIfAny` finishes a workout outside the Active Workout screen with its own save (unchanged, P3). Persistence is still not retried automatically on a timer, by design.

### P3 notes (2026-12-24)

- **Confirmed gaps:**
  - an item's snapshot was written once, when the item was created (first logged set or switch), from the plan's base, so History ignored later quick edits;
  - exercises with no logged set had no item and were missing from History;
  - `sessionOrder`, `statusRaw` and `sequence` were never written;
  - the Routine Editor finish wrote none of it.
- **Implementation:** `WorkoutFinalizer` (`Log/Services/WorkoutFinalizer.swift`) mutates only; `WorkoutLifecycleService.finish(…, finalize:)` runs it inside its `atomically` block before `completedAt` and the AppState clear. It loads the workout's cascade first (rollback safety) and refreshes items, sets, snapshots and exercises after a failure. A failed Finish therefore leaves no item, status, order, sequence or snapshot change behind, and a retry recomputes everything.
- **Final prescription:** `SessionPrescription.effective` (frozen P2 base + quick edits through `SlotPlanBundle.overlaying`) restored into the slot (`finalPlanExercise`) and written by the existing `WorkoutItemSnapshotWriter.populate`: snapshot (sets, reps, rest, RIR/RPE, effort mode and progression, custom targets, tempo, duration, distance, cardio segments), warm-ups, techniques and slot note. Equipment and setup still come from the exercise (switched exercise resolved live, as before). The earlier snapshot is deleted, not orphaned. `populate` now writes nil for empty warm-up/technique lists (new items start nil, so creation is unchanged). A slot without a prescription gets one only if the session gave it prescription values. The routine is never written.
- **Every exercise:** each plan slot gets an item: the existing one (matched by `routineSlotID`), else a new one for the slot's current exercise (none if that exercise no longer exists). Items no slot claims are kept after the plan's, in their previous History order.
- **Status (`WorkoutFinalizer.status`):** no logged set of any kind → `skipped`; distinct working sets (`indexInExercise >= 0`, no `subIndex`) ≥ prescribed working sets (`SessionPlanResolver.effectiveSetCount`, the same count as the "Logged x/y" header) → `completed`; otherwise `partial`. Warm-ups (negative index) and drop-set sub-rows never count toward it; other techniques don't create rows.
- **Order:** `sessionOrder` = position in the final plan order (blocks, then exercises in a block), so `groupItemsBySourceBlock` keeps supersets together and in authoring order. Every item of a finished workout gets one.
- **Set sequence:** every set gets `sequence` 0…n−1 by `timestamp`. Ties go by the exercise's final position, then warm-ups before working sets, then set and drop number. Timestamps and values are never written.
- **Finish paths audited:**
  - Active Workout Finish: finalizes from its in-memory plan and session plans (after the P2.1 retry).
  - Routine Editor → Start New (`endActiveSession`): finalizes from `activeGuard.activePlan` when present, else the cold-resume rebuild, with P2 bases restored, and from `activeGuard.unsavedSessionPlans` (new; mirrored by the Active Workout screen while a persist is failing, cleared on success, Exit Anyway and `endSession`), else the stored session plans. So it no longer bypasses P2.1: unsaved plans aren't silently replaced by older stored ones. Still starts nothing unless the save succeeded.
  - No other path sets `completedAt`. Save & Exit and Discard don't finish. `RootTabView.checkForActiveSession` and the `BootstrapRoot` reset only clear a stale pointer. CSV import and the Debug UI-test fixtures create records, they don't finish sessions.
- **Readers:**
  - `WorkoutSummary.exerciseCount` excludes `skipped` items; legacy items (nil status) count as before, a legacy empty item included.
  - History shows "Skipped" (en/ko) for a skipped item instead of "No sets logged", and "Partially Completed" (en/ko, 일부 완료) above a partial item's sets; completed and legacy items read as before (`HistoryItemStatusLabel`, `HistoryItemStatusLabelTests` 6).
  - The progress chart's earliest date ignores skipped items.
  - Unaffected because they read sets: analytics, chart points, PRs, prefill (skips workouts without working sets for the exercise), CSV export.
- **Tests (new `WorkoutFinalizerTests`, 14):**
  - full prescription with warm-ups, techniques, progression and custom targets;
  - a routine edited mid-workout neither leaks into History nor is changed by Finish;
  - cardio segments, distance and duration with no set logged;
  - substitution;
  - skipped exercises in place;
  - partial / completed status vs warm-ups and drop sets, and the status rule itself;
  - set sequence with ties;
  - Routine Editor end, cold and with unsaved plans plus the live plan;
  - failed Finish and failed Routine Editor end write nothing, and a retry succeeds;
  - legacy workouts untouched and presented as before;
  - summary counts.
- **Risks / follow-ups:**
  - **History UI:** the "Skipped" label wasn't checked on screen (no Simulator UI run).
  - **Re-logging:** a set's timestamp is updated when it is re-logged, so the sequence reflects the latest logging, not the first.
  - **Deleted exercise:** an exercise deleted mid-workout that was never logged gets no item (nothing to attach it to).
  - **Edit Plan open:** a Routine Editor finish while the Active Workout screen still has an open, unsaved Edit Plan sheet isn't reachable in the current navigation: the screen must be left first, and Save & Exit commits or blocks.
  - **P5:** must keep `sessionOrder` complete when reordering, and P7 owns the unfinished-exercise confirmation.
  - **Device:** device-level verification awaits an approved install.

### P4 slice 1 notes: edited plan, no editor UI (2026-12-25)

- **Layers** (`Log/Services/SessionPlanEditing.swift`): base (`SessionPlan.basePlan`, never written by an edit) → full editor's plan (new optional `SessionPlan.editedPlan`) → quick edits. `SessionPrescription.effective` is still the only calculation. A full commit also sets the quick fields to the committed values, so a quick field wins afterwards only if it was changed after that commit. A plan equal to the base clears `editedPlan`. Stored in `AppState.sessionPlansJSON`; no SwiftData schema change. Older JSON decodes, and an unreadable edited plan costs only itself.
- **Live screen:** warm-up rows, technique chips, drop sets, effort labels, the cardio checklist, set count, targets and rest now read the effective plan.
- **Validation** (`SessionPrescription.commitEdit`): refuses, changing nothing, when
  - working sets would fall below the highest logged set number (not the count);
  - a logged warm-up step is removed, moved or changed (logs know only its position, so the whole step is locked);
  - logged drops lose their drop set, including a "last set" drop set that would move when sets are added.
  - The current Edit Plan sheet's set stepper follows the same limits (`allowedSetCounts`).
- **Keep:** the effective plan (warm-ups, techniques, effort progression, custom targets) becomes the new base. What can't carry over is listed in the Keep / Reset dialog before the user chooses, computed by running the real switch on a copy. The plan note still never carries over; it is now listed.
- **Reset:** the app defaults for the new exercise's tracking type; the editor is never opened automatically.
- **Save Routine Changes:** same fields as before. An effort change to, from or within a progression or custom targets is not offered, because only its single RIR/RPE half could be written.
- **Related fixes:**
  - a rest cleared to None in Edit Plan is now really none (the starting rest used to come back);
  - a quick RIR/RPE set over a stored "none" mode is recorded in History as a single target;
  - editing a plan no longer rewrites a logged row's displayed reps or duration when they equalled the old target.
- **Slice 2 must:** seed the scratch editor with `effective`, commit through `commitEdit` and show its violations, then run the existing Edit Plan dismissal steps (inputs, cardio drafts, persist) plus the cardio checklist reconcile. Consider the fixed-weight warm-up warning after Keep.
- **Not verified on screen in slice 1:** the dialog text, the set-stepper limit and its caption. All seen on screen in slice 2.

### P4 slice 2 notes: full editor UI (2026-12-25)

- **Merge:** both slices merged into `main` with `--no-ff` as `e442c36` (base `9b0fa90`) and pushed 2026-12-25. The merged tree is identical to the tested `47aae03`, so tests were not re-run.
- **Entry:** Active Workout → Plan card → Edit Plan → **Edit Full Plan** (`SessionPrescriptionEditor`). The quick sheet is otherwise unchanged. The whole Plan row is now tappable (its empty middle ignored taps before).
- **Reuse:** the Routine Editor's `SlotPrescriptionSection` with its warm-up, technique, effort-mode and cardio-segment editors, over an `AlternativeDraftStore` scratch container. No second set of controls and no new representation. Prepared alternatives are hidden.
- **Flow:** `SessionPlanDraft` seeds from `SessionPrescription.effective` → edits stay in the scratch store → Save turns them into an `AlternativePrescriptionPayload` → `commitEdit` validates and stores `SessionPlan.editedPlan` → the Edit Plan dismissal steps run (inputs, cardio drafts, checklist reconcile, persist). An unchanged draft writes nothing. Neither the routine nor `basePlan` is written.
- **Cancel / rejection:** Cancel drops the scratch store. The sheet can't be swiped away. A refused Save shows "Can’t Save This Plan" with the reasons, keeps the draft open and leaves the previous plan as it was.
- **Logged work:** `PlanEditLimits` (an environment value, nil in the Routine Editor) disables what `commitEdit` would refuse and says why: the set stepper's floor, logged warm-up steps, and a drop set with logged drops. `commitEdit` remains the authority.
- **Drop set on "last set":** once it has logged drops, the full editor pins it to its set, so sets can be added after it. The quick editor can't, and points to Edit Full Plan.
- **Keep / Reset:** Keep carries the edited plan. The dialog also says "Check the warm-up weights after switching." when fixed warm-up weights would carry over. Reset is unchanged.
- **Tests:** `SessionPlanEditingTests` (5 new for the draft, 23 in all); new `LogUITests/PlanEditorTests` (5) with a Debug-Simulator-only fixture, `--ui-test-plan-editor`.
- **Seen on screen** (iPhone Simulator, disposable stores):
  - Cancel, then Save of sets, effort progression, a warm-up step and a technique; a later quick edit keeping them; reopening; cold resume; "RIR 2 → 1.5" in History after Finish;
  - a cardio segment added and shown in the checklist;
  - the set, warm-up and drop-set limits with their messages;
  - the Keep / Reset dialog, the result of Keep and the result of Reset.
- **Tests only, not seen on screen:** the "Can’t Save This Plan" alert (the disabled controls prevent it), per-set custom targets, tempo and notes, and warm-ups and techniques in the finished record (History doesn't display them).
- **Remaining:**
  - An open editor's draft is lost if the app is killed before Save.
  - Weights in the plan are warm-up weights only; the prescription has no working-set weight field.
  - Save Routine Changes still offers only the quick fields (P8).
  - "Add Segment" opens only from its label, not from the empty part of its row. This is in the unchanged shared cardio editor.
  - Not installed on a device.

### P5 slice 1 notes: layout and navigation, no controls (2026-12-25)

- **Representation** (`Log/Services/SessionLayout.swift`): in memory, `WorkoutPlan.blocks` is the session order. `SessionLayout` in `AppState.sessionLayoutJSON` stores the workout's ID, the ordered blocks of `routineSlotID`s, the current slot and the skipped slots. No SwiftData schema change. The old block/exercise indices are still written, for sessions without a layout.
- **When it is stored:** at session start or resume (in the existing "session active" save), after a move or a skip, and when the current exercise changes (where the position was already saved). Ordinary set logging adds no write.
- **Cold resume:** `WorkoutResumeService.rebuildPlan` applies the stored order to the rebuilt plan, so every caller gets it, the Routine Editor's Start New included. A routine reordered during a workout no longer reorders that workout.
- **Reading is tolerant:** a missing or unreadable layout, or one from another workout, leaves the routine's order as before. A damaged entry costs only itself. Unknown slots are ignored, and exercises the layout doesn't list follow the listed ones. Applying a layout never adds, removes or splits exercises.
- **Reorder:** `WorkoutPlan.moveUnit` moves a single exercise or a whole superset. After the routine is deleted (one block per exercise), superset members still move together.
- **Navigation:** the screen tracks the current slot, not indices. Next and Back walk the session order through superset members, skipped exercises included. `jump(to:)` goes to any exercise; `jump(toBlock:)` goes to a superset's current round.
- **Skip:** reversible, kept in place, sets kept. A skipped superset member sits out the rounds: it neither blocks the others' sets nor holds back the round's rest. History's status still comes only from logged sets.
- **Rest:** moving, jumping and skipping never touch the timer. Calculations use the logged exercise, not the one on screen, so a set that completes after the user has moved on is handled correctly.
  - **Changed:** the last set of the final exercise now starts its rest when earlier, unskipped exercises still have sets to do. It used to have none, whatever was left.
- **Finish:** `requestFinish()` works from any exercise. The finalizer follows the session order (`sessionOrder`); routine order is never written. Finish and Discard clear the layout.
- **Failed layout save:** shown by the existing unsaved banner and retried with the session plans. The latest layout stays in memory (`ActiveWorkoutGuard.sessionLayout`).
- **Seen on screen** (disposable Simulators, temporary buttons calling the real functions):
  - jump and move with the rest still running and the same exercise on screen; Next and Back in the new order;
  - superset rounds with their round rest, then a jump back and a set whose own rest replaced it;
  - a skipped member not blocking the superset; order, skip and current exercise after a relaunch; unskip;
  - Finish from the first exercise, and History in the session's order.
- **Tests only:** failed saves, routines edited or deleted mid-session, malformed layouts, the Routine Editor finish.
- **Left for slice 2, now done:** the controls, unskipping when a set is logged, the banner's wording, and exercises removed from the routine.
- **Remaining:**
  - Switching a superset member after unskipping another can remove sets logged ahead of it. The existing confirmation states the count first.
  - Not installed on a device.

### P5 slice 2 notes: controls, save feedback, removed exercises (2026-12-25)

- **Merge:** both slices merged into `main` with `--no-ff` as `bafe468` (base `d3d8107`) and pushed 2026-12-25. The merged tree is identical to the tested `19dff5d`, so tests were not re-run.
- **Controls** (`SessionExerciseSheets.swift`): one menu beside the exercise title, on every exercise: Jump to Exercise, Reorder Exercises, Skip / Unskip Exercise, Finish Workout. Nothing adds or removes exercises.
  - **Jump** lists the session in order with logged counts and "Skipped". Tapping goes there; swiping skips or unskips without going there. A superset also has Go to Current Round.
  - **Reorder** is its own drag-and-drop sheet with Cancel and Save, working on a copy. A superset is one row.
  - **Finish Workout** opens the usual confirmation or Save Routine Changes sheet. Next still becomes Finish on the last exercise.
- **Skip:** the title shows "Skipped". Jumping leaves it skipped. Logging any set (working, timed, warm-up or drop) unskips it, with one extra save only then.
- **Menu and rest timer:** the screen redraws every second during a rest. In one UI run a tap on the open menu was lost, probably because the menu was rebuilt under it. The menu now updates only when its own values change; 12 of 12 taps registered during a rest afterwards.
- **Save feedback:** `SessionPlanSaveState` tracks the plans and the layout separately. The banner names what is unsaved (plan, exercise list, or both) and Retry saves exactly that. Unsaved layout changes stop Save & Exit with the existing "Couldn’t Save Workout" alert. "Plan Changes Not Saved" / Exit Anyway stays for plans that can't be encoded, and the layout is stored even then.
- **Exercises removed from the routine during a workout:**
  - **Cause:** cold resume rebuilds the session from the routine, so a slot missing there was missing from the session.
  - **Reach:** the app locks the active routine's editing and deletion, so this isn't normally reachable from the UI.
  - **Fix:** the layout JSON now also records each block's superset and rest settings and each slot's exercise. `SessionLayout.restoreMissing` rebuilds what is gone, taking a logged or switched exercise from its `WorkoutItem` and the prescription from the frozen session plan. This covers single exercises, superset members and a deleted routine. No SwiftData schema change.
  - **Routine untouched:** a restored exercise has `isInRoutine == false`, so Save Routine Changes doesn't offer it.
  - **Limit:** an exercise deleted from the library can't be shown again. Its logged sets stay in the workout.
- **Seen on screen** (disposable Simulators):
  - dragging a superset; Cancel; the same exercise, its set and its rest kept after Save, and the order after a relaunch;
  - skip, unskip, jumping to a skipped exercise, skip surviving a relaunch, logging unskipping it;
  - skipping a member from the list, Go to Current Round, and the round's rest not waiting for it;
  - Finish from the first exercise, and the order in History.
- **Tests only:** the unsaved banner and alerts (a save failure can't be forced in the running app), and restoring removed exercises.
- **Remaining:**
  - Sessions stored by slice 1 (never released) have no block details; removed exercises aren't restored for them.
  - An unsaved change of the current exercise alone also shows the "Exercise list changes" banner.
  - Not installed on a device.

### P6 slice 1 notes: session-only exercises, no UI (2026-12-25)

- **Representation** (`SessionAddedExercise.swift`): an added exercise is an ordinary `PlanExercise` with a new slot ID, `isAdded == true` and no routine link. `PlanExercise.routineExerciseID` is now optional: nil means the routine has no such slot (added, or removed from the routine during the workout), and Save Routine Changes builds no request for it. No `RoutineExercise` is created, and there is no SwiftData schema change. Each addition gets its own slot, so the same exercise can be added more than once.
- **Persistence:** the P5 layout JSON records the slot, position, exercise and `isAdded`; `SessionPlan.basePlan` holds its complete plan. `isAdded` is written only for added exercises, and older layouts read as having none.
- **Defaults:** those of Reset Plan, which match a slot newly added to a routine (pinned by a test for strength, timed and cardio). A complete plan can be passed instead and goes through the prepared-alternative path, which leaves out what the exercise can't use.
- **Insertion:** `WorkoutPlan.insert` adds a block of its own, after the current exercise or its superset by default, or at any position. It never lands inside a superset. The exercise on screen stays unless the caller asks to go to the new one (`addExercise(goTo:)`).
- **Everything else is shared:** logging, drafts, last-performance prefill, rest, Edit Plan, the full editor, switching, skip, reorder and jump are all keyed by slot. Set logging has no new writes.
- **Resume:** `restoreMissing` rebuilds added exercises as it does ones the routine lost. If the layout is missing or unreadable, a slot that has a `WorkoutItem` is still shown, at the end. This also covers older sessions whose exercise had been removed from the routine.
- **Finish / Discard:** the finalizer needed no change: every added exercise gets an item, its final plan, status, order and set sequence, even with no sets. Discard removes only the workout.
- **Failed saves:** the exercise stays in memory, the unsaved banner names what is unsaved, Retry stores it, and Save & Exit is blocked meanwhile.
- **Related fix:** switching an exercise no longer unlocks the replaced one in the library while another slot still uses it.
- **Seen on screen** (disposable Simulators, temporary buttons calling the real `addExercise`):
  - defaults, the exercise on screen kept, a logged set with the exercise's own rest;
  - the same exercise added twice as separate slots; order and sets after a relaunch;
  - the full editor and a Keep switch on an added exercise, kept after a relaunch;
  - Finish, and History with order, "Partially Completed" and "Skipped".
- **Tests only:** complete plans and cardio segments, failed saves, damaged data, Discard.
- **P8 must:** offer `isAdded` exercises for the routine, not merely those with no routine link.
- **Remaining:**
  - If the layout data is damaged, an added exercise with nothing logged is lost, and a logged one returns at the end.
  - An added exercise deleted from the library can't be shown again after a relaunch (as for any exercise); its logged sets stay in the workout.
  - Not installed on a device.

### P6 slice 2 notes: Add Exercise and removing additions (2026-12-25)

- **Merge:** both slices merged into `main` with `--no-ff` as `5800841` (base `b6764af`) and pushed 2026-12-25. The merged tree is identical to the tested `f3ea7f5`, so tests were not re-run.
- **Add Exercise** (exercise menu → `AddExerciseSheet`): the library list, then the position, then Add. Cancel, Back or a swipe down changes nothing.
  - **Position:** "At the Beginning", or after any exercise. A superset is one row, "After Row + Curl", so there is no position inside it. After the current exercise or its superset is preselected and labeled "Current exercise".
  - **After adding:** the new exercise is shown. "Edit Plan After Adding" (off by default) opens the full editor on it directly. Otherwise the Plan card does, as for any exercise.
  - **Picker:** `ExercisePickerList` is the search list taken out of `ExercisePickerSingle`, which still wraps it for Switch Exercise and alternatives.
- **Removing** (approved exception, section 2.1): only an added exercise with no logged set of any kind.
  - **Where:** Remove Exercise in the menu, with a confirmation, or a swipe in Jump to Exercise. The routine's exercises don't offer it. With logged sets it is disabled and says "Undo its logged sets first."
  - **How:** `SessionAddedExercise.remove` checks the stored sets again, then in one save deletes the slot from the layout, its plan, and the empty `WorkoutItem` that a switch or an undone set leaves. The library exercise and the routine aren't touched.
  - **Selection:** the exercise on screen stays. If it is the one removed, the next one is shown, or the previous one at the end.
  - **Failure:** everything is rolled back and "Couldn’t Remove Exercise" says it is still in the workout. Trying again is the retry. A failed addition keeps the exercise in memory with the unsaved banner and Retry.
- **Related fix:** Save in the full plan editor now stores the plan at once. It used to wait until the sheet had finished closing, so an app killed right after Save lost the edit. Found by the new UI test; it applied to P4's Edit Full Plan too.
- **Seen on screen** (disposable Simulators): adding from inside a superset with the rest still running, editing the plan, and both after a relaunch; Cancel; the same exercise added again; menu and swipe removal; no Remove for the routine's exercise, and a disabled one after logging; History without the removed exercises.
- **Tests only:** failed additions and removals, and their alert and banner.
- **Observed, not part of P6:** after a relaunch the workout often doesn't open by itself; Resume workout opens it. Merged `main` (`b6764af`) behaves the same (7 relaunches each: none opened by itself, all resumed by tapping). Once, during a slow launch, tapping Resume did nothing either; it didn't recur in 15 more relaunches. Worth a separate look at `RootTabView` / `RoutinesView` resume navigation.
- **Remaining:** not installed on a device.

### P7 notes: unfinished-workout confirmation (2026-12-26)

- **Merge:** merged into `main` with `--no-ff` as `32e2189` (base `b3ed1a6`) and pushed 2026-12-26. The merged tree is identical to the tested `7a364d8`, so tests were not re-run.
- **Counting** (`WorkoutFinalizer.unfinished`): each exercise of the session goes through the same `status` function Finish uses, over the same stored sets and effective set count. The tests compare the counts with the statuses Finish then records. The status rules are unchanged: an explicit skip doesn't matter, warm-ups alone are partial, and drops never count as working sets. It only reads.
- **Alert:** "Some exercises are unfinished", with the numbers of partially completed and skipped exercises, **Return to Workout** and **Finish Anyway** (en/ko). It is an alert, not a confirmation dialog, because iOS 26 hides a dialog's Cancel button.
- **Order** (`nextFinishStep`):
  - nothing unfinished → as before: the Save Routine Changes sheet if there are changes, else "Finish this workout?";
  - unfinished → the alert; Finish Anyway then opens the sheet if there are changes, else finishes without asking a second time.
- **Presentation:** Finish Anyway only records the choice; the next step runs on a later main-actor turn, as the finish itself already did. Cancelling the sheet returns to the workout, and the next Finish starts again with the alert.
- **Entry points:** Next/Finish on the last exercise, and Finish Workout in the exercise menu. **Routine Editor → Start New is deliberately unchanged:** it ends the workout after its own general alert, without counts.
- **Unchanged:** the finish save, its failure alert and retry, the routine-change selection, the SwiftData schema, and set logging (no new saves).
- **Seen on screen** (disposable Simulators):
  - the counts from the first exercise with a rest running and an explicitly skipped exercise; Return to Workout keeping the exercise, its set, the skip, the order and the rest;
  - the sheet following the alert four times in a row, Cancel each of the first three times, then Finish This Workout Only with the routine unchanged;
  - Finish Anyway without routine changes, and the exercises in History;
  - a completed workout, supersets included, with only the old dialog.
- **Tests only:** a failed Finish and its retry (a save failure can't be forced in the running app), warm-up-only and drop-set counts, and the Korean text.
- **Remaining:**
  - An exercise deleted from the library during the workout isn't counted: History can't record it if it has no sets, and after a relaunch the user can't go back to it.
  - `MainThreadStallMonitorTests` run on their own hung twice in Debug before starting ("The test runner hung before establishing connection"). They pass within the full suite. Cause not investigated.
  - Not installed on a device.
- **P8 must:** routine changes are saved before the workout's own finish save, so a Finish that fails and is retried applies them again. That is harmless for today's changes, but would add an added exercise to the routine twice.

### P8 slice 1 notes: one save, whole plans, order and additions, no new UI (2026-12-26)

- **One save:** `RoutineTemplateUpdate.prepare` finds every routine object (the only step that can throw early, changing nothing). `WorkoutLifecycleService.finish(…, routineUpdate:)` then writes the History record, the completion, the AppState clear and the routine changes in its single `ModelContextSave.atomically`. Edits already pending before Finish are still saved first, as before.
  - **Failure:** everything rolls back, the workout stays active with "Couldn’t Finish Workout", and a retry writes it all once. Before, the routine was saved first and could stay changed without the workout finishing.
  - **"Routine Not Updated"** now only means the routine no longer had anything the changes apply to. The workout is finished in that case.
- **Plan merge** (`RoutinePlanMerge.swift`): what changed between the plan the session started with and its final effective plan is written over the routine's plan as it is now.
  - **Sections:** sets and targets, rest, effort, tempo, warm-ups, techniques, cardio plan, notes. A slot without a section choice saves all its changes.
  - **Granularity:** sets, reps, duration, distance and rest are written value by value; the others whole. A changed effort mode replaces all effort values; in the same mode, stored values of the other modes stay.
  - **Valid combinations** (`validSelection`): saving a technique on a set the routine doesn't have also saves the sets, and fewer sets also save the techniques that moved. Per-set targets are fitted to the set count. Ranges can't cross.
- **Order** (`RoutineStructureUpdate.swift`): whole blocks, found by `slotID`, trade places among themselves. Blocks added to the routine meanwhile keep their place, removed ones aren't brought back, and members never move. An order the session didn't change is never written.
- **Added exercises:** each chosen one becomes a block of its own with its final plan and final exercise, after the block it follows in the session (or before the next one, if first). It keeps its session slot ID, so an ID the routine already has is never added again.
- **Selection:** `RoutineTemplateUpdate.Selection`. Order and additions are off unless chosen, so nothing in the app saves them yet.
- **Visible now, without new UI:** the existing "plan changes" row (checked, as before) also appears for, and saves, changes made only in the full editor. P4 held those back.
- **Seen on screen:** Save Selected Changes finishing the workout, with the next workout using the saved sets; Finish This Workout Only leaving the routine unchanged.
- **Tests only:** failures and retries (two in a row, and in a context that had loaded nothing), sections, order, additions, duplicates, cold resume, and routine edits, a deleted routine or a deleted exercise mid-session.
- **Slice 2 must:**
  - offer Exercise Order when `SessionStructure.hasOrderChange`, and `SessionStructure.added`, both unchecked;
  - offer sections from `SlotRequest.changedSections`, showing what `validSelection` adds as chosen;
  - pass a `Selection` through `FinishRequest`, which still carries only the plan and replacement rows.
- **Remaining:**
  - If the session and the routine changed the same value or section, the chosen session value wins (slice 2 says so in the sheet). The app locks the active routine, so this isn't normally reachable.
  - ~~Saving the techniques section removes techniques the exercise can't use.~~ Fixed in slice 2.
  - ~~Some, but not all, chosen changes no longer applying to the routine isn't reported.~~ Fixed in slice 2.
  - In one UI run the first launch after installing showed neither the start nor the resume row, so the test failed in its setup. It passed on a rerun; cause not established.
  - Test runs often hang at launch ("The test runner hung before establishing connection") and pass when started again.
  - Not installed on a device.

### P8 slice 2 notes: the sheet and its safeguards (2026-12-26)

- **Merge:** both slices merged into `main` with `--no-ff` as `dc1e067` (base `963b485`) and pushed 2026-12-26. The merged tree is identical to the tested `50052c6`, so tests were not re-run.
- **Sheet** (`RoutineChangesSheet.swift`): substitutions and plan changes start checked, Exercise Order and added exercises unchecked. No row changes another. It now also opens when only the order changed or exercises were added. Finish This Workout Only saves nothing, whatever is checked.
  - **Plan rows** expand to the changed sections, with the unchanged ones named in one line. The parent box shows all, some or none; tapping it when some are checked checks all.
  - **Linked sections:** techniques that need the new set count bring Sets and Targets with them, and unchecking that takes them out again. The row says so. What is shown as checked is what is saved.
  - **Exercise Order** lists the resulting routine, and **added exercises** say where they would go. Both follow what else is checked. `RoutineOutline.arranged` computes the preview and the write, so they can't differ.
  - An exercise added first in the session goes first in the routine (slice 1 put it before the next known block).
- **Safeguard 1, changes that no longer apply:** `RoutineTemplateUpdate.review` checks each change against the routine when the sheet opens. One that can't be saved is listed, unchecked and disabled, with the reason. If the routine still changes before the save, `Prepared.skipped` names what was left out and "Some Changes Not Saved" lists it. Slice 1 also wrote plan changes to a slot that meanwhile had another exercise; that is now refused.
- **Safeguard 2, techniques:** slice 1 did delete techniques the exercise can't use, because the session never had them. They are now kept, after the saved ones.
- **Safeguard 3, order:** the app creates one block per ordinary exercise, so each moves on its own, between and around supersets; tests save several orders exactly. Only a hand-edited import file can hold several exercises in an ordinary block. The Routine Editor and the session move that as one row too, so it stays together.
- **Safeguard 4, conflicts:** only a value changed in both places, to different things, counts. The row stays checked, as the defaults require, and says in orange that saving replaces the routine's value; unchecking that section keeps the routine's. The same goes for the order.
- **Seen on screen** (disposable Simulators): the defaults; a partly checked plan; order and one of two additions with their previews; saving them after the unfinished alert, and the next workout having exactly those; Save Selected Changes, Cancel and Finish This Workout Only.
- **Rendered from the real sheet, not reached by tapping:** a conflict, an unavailable row and large text. The app locks the active routine, so the first two can't normally happen.
- **Tests only:** failed saves and retries, skipped changes and their alert, deleted routines and exercises, kept techniques, Korean text.
- **Remaining:**
  - A plan change to an exercise that was removed from the routine before a relaunch isn't offered or mentioned.
  - A generic switch (Keep / Reset) to an exercise that is already a prepared alternative still replaces or removes that alternative when saved, as before P8.
  - Test runs still sometimes hang at launch and pass when started again.
  - Not installed on a device.

### Milestone 2 integration notes (2026-12-26)

- **Merge:** `feature/m2-integration-verification` merged into `main` with `--no-ff` as `e6b425a` (base `0d18e8b`) and pushed 2026-12-26. The merged tree is identical to the tested `a2a8e19`, so tests were not re-run. It holds four fixes: opening the workout after a relaunch (`e525b51`), a switched exercise's sets after a relaunch (`2e78fd9`), sets that fail to save (`80c36ba`), and disconnected set records (`0233fe3`). The last two have their own notes below.

Simulator only (iPhone 17 / iOS 26.5, disposable devices). No schema change and no failure-injection code in the app.

- **Evidence:**
  - `WorkoutIntegrationTests` (new, 7 UI tests): the running app, checked against its store file.
  - `MilestoneTwoIntegrationTests` (new, 2 unit tests): one workout through every stage, with two relaunches and a failed Finish.
  - Full `LogTests`: 3,057 tests, 1 opt-in skip, 0 failures in Debug and with `-O`, run one after the other. All 28 UI tests pass. Debug and Release Simulator builds succeed.
- **Fixed: a switched exercise looked unlogged after a relaunch.**
  - `rehydrateFromWorkoutIfPresent` skipped every switched slot, as if its sets were the replaced exercise's. A switch already replaces the slot's `WorkoutItem`, so they are the new one's.
  - Nothing was lost from the store. But the screen showed 0 sets, and what relies on that count (the warning before a switch deletes logged sets, the edit limits, superset rounds) didn't know about them.
  - It predates Milestone 1. Unlogged typed values of a switched exercise are still not restored, because the replaced exercise's may be in the draft store.
- **Fixed: the workout didn't open by itself after a relaunch.**
  - `RootTabView` sets the resume trigger before `RoutinesView` first appears, and `onChange` doesn't report a change from before that. Logged on every launch: 0 of 11 opened at normal timing, 13 of 13 with the check delayed by 20 ms or more.
  - `onChange(initial: true)`: 12 of 12. Opening by itself was the intent since `f766dbe`.
- **Still open: a tap on Resume workout that did nothing** (seen once in P6). 11 further taps after a relaunch all worked, including the earliest XCUITest can make. A tap was lost once, on Start, when a system notification banner slid in on a new Simulator; the app never received it. That may explain the first case, but isn't proof. With the fix the row is rarely needed.
- **Saves that fail, for real:** the UI tests add a trigger to the Simulator's store file, so SQLite rejects the write.
  - Plan and layout: the banner names what is unsaved, Retry while failing changes nothing, Save & Exit is refused, a later Retry saves, and it is there after a relaunch.
  - Finish with routine changes, failed twice: nothing changed in the workout, History or the routine; the third try saved everything once.
  - Removing an added exercise, Discard and deleting from History: each says so and keeps every record.
  - The first version of the trigger raised a constraint error, on which Core Data itself traps. That is particular to the trigger, not to a full disk or an I/O error.
- **Set logging:** a set writes the set and never the session's plans or layout (`test_loggingASetDoesNotRewriteTheSession`). Main thread blocked per logged set, optimized Simulator builds, 22 samples each: median 291 ms at `84bb75a`, 299 ms now, with overlapping ranges. This says nothing about the phone.
- **Seen on screen:** the banners and alerts above, the full editor, Jump and Reorder, Skipped, Add Exercise, the unfinished alert, Save Routine Changes, and History with Skipped and Partially Completed.
- **Test runs hanging at launch** ("The test runner hung before establishing connection"): a workout left running by an earlier UI test keeps a Live Activity, and the system launches the app in the background for it. Deleting the app from the Simulator first cleared it, after five hangs in a row; the cause is inferred from the system log.
- **Remaining:**
  - ~~Saving a logged set still uses `try? save()`: a failure isn't shown.~~ Fixed, see the next notes.
  - "Some Changes Not Saved", "Plan Changes Not Saved" and "Couldn’t End Workout" were verified by unit tests only.
  - Not installed on a device. The first install also runs the P1 migration: back up first.

### Set logging save failures (2026-12-26)

- **Before:** logging, undoing and drops saved with `try? save()`. After a failure the set stayed pending in the context, with the usual green check, and what was typed for it had already been deleted from the draft store. Save & Exit or Finish was the first to say anything.
- **Retrying such a save is not safe.** With SQLite really rejecting the insert, SwiftData kept a copy of the pending rows for every failed attempt, and the save that worked wrote them all: 11 sets and 6 items instead of 2 and 1, the extra ones attached to nothing. Failures injected in tests never showed this.
- **Now** (`SetLogWriter.swift`): every logged or undone set, drop and warm-up goes through one find-or-add writer, in one `ModelContextSave.atomically` save.
  - **On failure** the change is taken back in memory, then rolled back, then one row is fetched. All three are needed: rolling back first leaves discarded objects in `workout.items`, which trap when read, and without a fetch the rejected rows survive into the next save. Nothing is looked up while the change is being made, for the same reason.
  - **The values wait** in `PendingSets` (`SessionPlanSaveState`, mirrored in `ActiveWorkoutGuard`), oldest first, one per row, with the time they were logged.
  - **They are written again** by Retry, by the next set, when the app goes to the background, and before Save & Exit and Finish. Finding or adding the row makes a duplicate impossible.
- **What the user sees:** "Not saved" in place of the check, the existing banner ("Logged sets not saved") with Retry, and the rejected haptic. The rest runs as always, but its full screen doesn't open over the message.
- **Leaving:** Save & Exit and Finish are refused while a set waits, with the existing alerts. So is Start New in the Routine Editor. Discard is allowed. Switching the exercise forgets its waiting sets, as it deletes its stored ones.
- **If the app is closed first:** the set is unlogged again, as the banner says, but its reps, weight or duration are still filled in. Keeping the set itself would need a second store beside SwiftData; not done.
- **Also fixed:** a set whose exercise no longer exists, and so can't be recorded, was shown as logged.
- **Tests:** full `LogTests` (3,071 tests, 1 opt-in skip): 0 failures in Debug and with `-O`; all 31 UI tests pass; Debug and Release Simulator builds succeed. `SetSaveFailureTests` (new, 14), on a store on disk with SQLite rejecting the write and every row counted. `WorkoutIntegrationTests`: 3 new UI tests with the same kind of failure.
- **Latency:** still one save for a set that works. Main thread blocked per logged set, optimized Simulator builds, 22 samples each, alternating: median 302 ms at `068460d`, 291 ms now, same range. Unchanged within noise; this says nothing about the phone.
- **Remaining:**
  - Not kept when the app is closed before a retry: drop reps, and typed values of a switched exercise.
  - ~~Undoing a stored set still leaves its `SetLog` row in the store, attached to nothing.~~ Fixed, see the next notes.
  - Other `try? save()` calls that insert (switching an exercise, routine editing) could still leave stray rows after a real failure.

### Disconnected set records (2026-12-26)

- **Cause, confirmed in the running app before the fix:** taking a record out of its parent's list only detaches it. The cascade rules act when the parent is deleted. Three operations did only that:
  - **Undo** of a set, drop or warm-up left the set.
  - **Switching an exercise** left the replaced entry, with its sets and plan snapshot. A superset partner's sets cleared by the switch were left as well.
- **Fix:** `SetLogWriter.delete` detaches and deletes; Undo, the switch and the superset clean-up use it. Undo is still one save. When it fails, the set is back in memory and still in the store, and the Undo waits like any other unsaved set.
- **Checked and already right:** removing an added exercise, Discard, deleting from History (each deletes the parent, and the cascade does the rest), and Finish, which replaces plan snapshots.
- **Existing disconnected records are untouched:** no clean-up runs, and nothing looks for them. The backup had 5 entries, with 1 set and 1 snapshot each, and 207 sets.
  - What is established: Undo produces lone sets like the 207, and a switch entries like the 5. Both operations did so before Milestone 1.
  - What isn't: that these records came from there. A failed save followed by a retry also leaves lone rows, and the records say nothing about their origin.
- **Evidence:** `SetSaveFailureTests`, now 20 tests, on a store on disk, counts every row and asks SQLite for disconnected ones after Undo of each kind, failed Undo and retries, a context that loaded nothing, Undo then Finish or Discard, and switching; an older workout with the same exercise and slot stays unchanged. `WorkoutIntegrationTests`: 2 new UI tests, which failed before the fix, and the same check at the end of three existing ones. Full `LogTests` (3,077 tests, 1 opt-in skip): 0 failures in Debug and with `-O`. UI tests: 32 of 33 passed in the full run; `test_skippingIsReversibleAndLoggingUnskips` lost a tap on its open menu, which has nothing to do with this change, and passed 3 of 3 when run again. Debug and Release Simulator builds succeed.
- **Remaining:** a switch that can't be saved and is retried leaves one empty, disconnected entry per failed attempt, without sets or plan. That is the copying of rejected inserts described above, not this defect. Fixing it means letting whole switches wait as sets do.

## 8. Agent handoff rules

1. Read this document at the beginning of each coding or audit session, alongside current source code. Do not infer implementation status from the roadmap alone.
2. Work only on the explicitly assigned phase. Preserve requirements from future phases while avoiding their implementation until authorized.
3. On finishing a phase, update only its status, verified evidence, implementation notes and newly identified blockers; do not delete earlier decisions or silently mark other phases complete.
4. If source code requires a deviation from an approved requirement, flag it and request approval rather than rewriting the plan.
5. Changes to this document should be committed alongside the code changes for the corresponding phase, but merging or pushing remains subject to user approval.
