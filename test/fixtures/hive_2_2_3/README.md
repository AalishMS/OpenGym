# Hive 2.2.3 fixture boxes

Binary Hive boxes written by the app's real adapters on **Hive 2.2.3**, before
the move to `hive_ce`. They stand in for the data on users' phones.
**Never regenerate them with another Hive**: they would stop proving anything.

- Written by `generate_hive_2_2_3_fixture.dart` (run by hand, not part of
  `flutter test`), from the data set in `test/support/hive_fixture_data.dart`.
- Read by `test/hive_fixture_compat_test.dart`.

| File | Type | What it exercises |
| --- | --- | --- |
| `splits.hive` | `Split` | all fields set, all nullables null, a tombstone |
| `split_preferences.hive` | `SplitPreference` | set / null `updatedAt` and `dirty` |
| `workout_plans.hive` | `WorkoutPlan`, `ExerciseTemplate`, `SetTemplate` | overwritten and deleted keys left in the file (not compacted); negative target weights; null and empty `setTargets` |
| `workout_sessions.hive` | `WorkoutSession`, `Exercise`, `Set` | overwrites and deletes, then compacted; all 18 fields; `completionTransition` map; negative/zero/`-0.0`/extreme weights; ints beyond 32 bits |
| `training_blocks.hive` | `TrainingBlock` | with and without `plannedWeekCount` stamps |
| `training_weeks.hive` | `TrainingWeek` | |
| `workout_progress.hive` | `WorkoutProgress` | null, empty and populated `availableWeekIds` |
| `exercise_definitions.hive` | raw maps | the dynamic box behind `ExerciseCatalog`, with a deleted key |
| `training_operations.hive` | raw (dynamic) | the app's `weekRebase`, `boundary` and `create` intents, one entry per primitive/collection type (int, double, bool, null, String, List, Map, DateTime, Uint8List, typed lists), an int key and a deleted key |
| `legacy_int_keys/workout_plans.hive`, `legacy_int_keys/workout_sessions.hive` | `WorkoutPlan`, `WorkoutSession` | auto-increment int keys and no ids, as before ids became keys; `HiveService.init` re-keys them |

Each box is a `<name>.hive` file, the name the app opens it by. Settings do not
live in Hive (they are in SharedPreferences), so no settings box exists.
