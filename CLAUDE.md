# CLAUDE.md

@AGENTS.md

AGENTS.md (imported above) holds the commands, code style and release
procedure. This file holds what spans several files: how data is written, and
which mistakes lose or corrupt a user's training log. The UI rules are in
`docs/ui-rules.md`; `.claude/rules/ui.md` links to it, so they load on their own
once you open a UI file. Read them first when planning UI work.

## Finding context

`DESIGN.md` is about 2,700 lines, so read the section you need, not the whole
file.

| Working on | Read |
| --- | --- |
| Blocks, weeks, a plan's progress | DESIGN: *Training blocks and progress* |
| The workout screen, sets, supersets, block programs | DESIGN: *Logging a workout*, *Logging cost* |
| Sync, conflicts, migrations on the server | DESIGN: *Cloud Sync*; `supabase/tests/training_blocks/README.md` |
| Sign-in, sign-out, local-only use | DESIGN: *Accounts On This Device* |
| Startup recovery, old installs | DESIGN: *Migrations And Recovery On This Device* |
| Exercise names, renames, merges | `docs/exercises.md` |
| Stats, records | `docs/statistics-design.md`; DESIGN: *Records* |
| The Coach | `docs/coach.md` |
| How a screen looks, reads and moves | `docs/ui-rules.md`; DESIGN: *UI Design*, *Accessibility*, *Motion* |

## Startup and gating

`main()` reads the intro flag and theme, runs `HiveService.init()`,
`SupabaseService.init()` and `LocalOnlyMode.load()` in parallel, then
`AdoptLocalData.prepareLocal()`. That last step is offline-only: it gives the
on-device cache to the current owner, so one account never sees another's data.
A failure shows a recovery screen (`DataPreparationFailure` or
`UnreadableLedgerScreen`) instead of the app.

```text
first run:  IntroScreen
otherwise:  AuthGate -> TrainingDataGate -> Navigator -> AuthenticatedHome -> AppShell
```

- The gates sit in `MaterialApp.builder`, above the Navigator, so login and
  recovery cover pushed routes. An account change replaces the navigator key,
  which discards the previous user's routes.
- `AppShell` is an `IndexedStack`: Dashboard (index 0, wide layouts only), Home,
  History, Stats, Settings. Tabs stay alive, and `TabGate` stops the hidden ones
  rebuilding.
- The Supabase URL and *publishable* key in `SupabaseService` are deliberate
  defaults, and RLS is the security boundary. Don't blank or "fix" them.
  Overriding either with an empty `--dart-define` makes an offline-only build
  (`SupabaseService.isConfigured`).
- `--dart-define=OPENGYM_PREVIEW_UPDATE=true` shows the update dialog with sample
  notes in a debug build, without network or an install.

## Writing data

Screens → Providers → `HiveService` or a repository → Hive, which `SyncService`
reconciles with Supabase. Hive is the source of truth, and the UI never waits on
the network.

- **Everything is split-scoped except the exercise catalog.** Plans, sessions,
  blocks, stats, records and progression lookups filter by `splitId`; exercise
  definitions belong to the account. A new query needs the filter too.
- **An owner can be null.** Local-only use and offline-only builds have no
  account, and the whole app works there. Take `String? owner`, and don't gate a
  feature on being signed in unless it needs the server.
- **Edit with `upsert*` and `softDelete*`, never `put*Raw`.** The first two
  stamp `updatedAt` and `dirty`. The raw writers don't, because they exist for
  sync, migration and recovery, so an edit saved through one never uploads.
  `HiveService` never schedules a sync itself: after any edit, the caller runs
  `SyncService.instance.scheduleSync()`.
- **Deletes are tombstones** (`deletedAt`), never hard deletes. Normal reads hide
  them; `getAll*Raw` includes them.
- **Stamp synced edits with `SyncClock.now()`**, which is corrected to the
  server's clock and decides conflicts. Workout dates, timers and anything shown
  to the user keep `DateTime.now()`.
- **Several writes that belong together run in
  `SyncService.instance.runExclusiveLocalMutation`**, the gate that keeps a sync
  from interleaving. A running sync gives way to it, but only while the rows here
  are whole: a sync step that alters rows other than through `_applyRow` must
  clear `_whole`. Pass `syncNow(givesWay: true)` only where nobody waits for the
  result. The gate is not re-entrant. Calling it again inside, or awaiting
  `syncNow()` or `syncBeforeReplacing()` there, deadlocks. Inside the gate use the
  `...UnderGate` variants, and check whether a `HiveService` method takes the gate
  itself (`softDeletePlan` and `createPlan` do).
- **Change blocks, weeks and progress through `TrainingBlockRepository` and
  `WorkoutProgressionService`**, and replace a whole graph (import, clear, preset
  install) through `TrainingBlockRestore`. They journal their steps so an
  interrupted write finishes at the next launch. A week's identity is its ID; its
  number is a label that can change.
- **An exercise's identity is its `exerciseId`, never its name.** Match with
  `ExerciseCatalog.identity(name, exerciseId)` and display with
  `ExerciseCatalog.label(name, exerciseId)`.
- **Logging a set must not read history.** Autosaving a draft does no full session
  scan. Read live workouts from `HiveService.liveSessionIndex()`, use
  `context.select` rather than watching a whole provider, and derive summaries
  with `Memo`. `test/logging_rebuilds_test.dart` counts scans and rebuilds.
- App settings live in SharedPreferences (`SettingsProvider`), not Hive. The
  Coach's API key lives only in secure storage.

## Sync

`SyncService` is a last-write-wins singleton working on whole rows. It pushes
parents before children and pulls by the server-assigned `server_seq`. A row the
server refuses is set aside and retried while the rest sync.

- The conflict rules exist in three places that must agree: the SQL functions,
  `SyncService` (`_editTime` and the pull's decision) and the fake server in
  `test/support/replica_api.dart`. The Dart and SQL tests both run the cases in
  `supabase/tests/conflict_cases.json`; add new ones there.
- Never edit an applied migration. Add a new one.
- Older app versions keep syncing the same rows, so a change they would
  misread needs the training schema gate (`x-opengym-training-schema`).

## Changing a stored model

1. Add the field under a new `@HiveField` index, run `build_runner`, and commit
   the generated files.
2. Update `copyWith`, `toJson` and `fromJson`. Backups use these too.
3. For a plan or session, `toJson` is the row's `data` column. Put the field at
   the top level and write it even when null: the server keeps any key an upload
   leaves out, so an omitted null never clears the old value.
4. Splits, blocks, weeks, progress and exercise definitions are mapped field by
   field in `SyncService` (`_blockRow` and its neighbours). Update both
   directions, and add a migration for a new column.
5. If older backups need different handling, bump `BackupService.currentVersion`
   and cover it in `test/backup_import_test.dart`. Every past version must still
   import.

## Checks

CI runs `flutter analyze`, `flutter test` and the SQL tests on every pull request
and on `main`, except for a change to nothing but Markdown and screenshots. It
splits the test files over several machines and takes about two minutes, so run
the tests your change touches here and leave the full suite to CI. A release runs
the analyzer and the Flutter tests again beside its builds.

- `test/support/hive_test_harness.dart` opens real Hive boxes in a temp folder.
  Use `open(includeSplits: true)` for split-aware code and `prepareTraining(...)`
  to give fixtures blocks and weeks.
- Widget tests run on fake time, so `pumpAndSettle` can't finish real Hive I/O.
  Use `pumpWithStorage(tester)`, and `closeStorageWithFrames` to close the boxes.
- Wait for the result, never for a time: `pumpUntil(tester, () => condition)`.
  A fixed delay passes here and fails on a slow CI runner. For the same reason,
  don't assert elapsed time or build fixtures from local wall-clock times.
- Add a test when a failure would hurt a user (lost or wrong training data, a
  wrong figure, a broken main path) and no other test would catch it. Don't test
  animation, pixel layout, wording, or the same rule at a second level.
- Fonts come from `test/support/test_fonts.dart`. `loadTestFonts()` draws every
  letter as a square, for widget tests that count on that; `loadBundledFonts()`
  loads the real Manrope and JetBrains Mono, for tests of what fits or clips.
  With neither, Flutter's own test font stands in.
- A pure `test()` can't call `buildTheme`; use `deriveColorScheme` for colour
  assertions.
- `theme_contrast_test`, `theme_typography_test` and `motion_test` scan the source
  for broken UI rules. Fix the code, not the scan.
- `tool/previews/` renders screens to PNGs for a person to look at. It runs only
  when named: `flutter test --dart-define=SHEETS_PREVIEW=true tool/previews/<file>`.
- `test/integration/` is skipped unless `OPENGYM_LOCAL_API_TESTS=true` is defined
  and the local SQL stack is running.
