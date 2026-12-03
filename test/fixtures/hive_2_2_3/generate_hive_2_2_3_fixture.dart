// Records how the binary Hive boxes in this directory were written. It is NOT a
// *_test.dart file, so `flutter test` never runs it.
//
// The boxes were written once, by the app's real adapters on Hive 2.2.3, before
// the move to hive_ce. They stand in for what is on users' phones, so do not
// regenerate them with any other Hive: they would then prove nothing. This copy
// imports hive_ce so that it still compiles; run on hive_ce it would write
// hive_ce boxes, not Hive 2.2.3 ones.
//
// To reproduce the originals, check out the fixture commit (fcd1f73, "capture
// Hive 2.2.3 fixture boxes", the parent of the move to hive_ce), where this file
// imports `package:hive/hive.dart` and the project depends on `hive` 2.2.3, and
// run it there:
//
//   flutter test test/fixtures/hive_2_2_3/generate_hive_2_2_3_fixture.dart
//
// What the boxes must hold is defined in test/support/hive_fixture_data.dart.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/set_template.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/split_preference.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/training_week.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_progress.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:hive_ce/hive_ce.dart';

import '../../support/hive_fixture_data.dart';

const _out = 'test/fixtures/hive_2_2_3';

Future<void> _writeOps<V>(Box<V> box, List<FixtureOp<V>> ops) async {
  for (final (key, value) in ops) {
    if (value == null) {
      await box.delete(key);
    } else {
      await box.put(key, value);
    }
  }
}

void main() {
  test('write the Hive 2.2.3 fixture boxes', () async {
    Hive
      ..registerAdapter<Set>(SetAdapter())
      ..registerAdapter<Exercise>(ExerciseAdapter())
      ..registerAdapter<ExerciseTemplate>(ExerciseTemplateAdapter())
      ..registerAdapter<WorkoutPlan>(WorkoutPlanAdapter())
      ..registerAdapter<WorkoutSession>(WorkoutSessionAdapter())
      ..registerAdapter<SetTemplate>(SetTemplateAdapter())
      ..registerAdapter<Split>(SplitAdapter())
      ..registerAdapter<SplitPreference>(SplitPreferenceAdapter())
      ..registerAdapter<TrainingBlock>(TrainingBlockAdapter())
      ..registerAdapter<TrainingWeek>(TrainingWeekAdapter())
      ..registerAdapter<WorkoutProgress>(WorkoutProgressAdapter());

    // The current-schema boxes, under the names the app opens them by.
    final current = Directory(_out)..createSync(recursive: true);
    for (final f in current.listSync().whereType<File>().where(
      (f) => f.path.endsWith('.hive') || f.path.endsWith('.lock'),
    )) {
      f.deleteSync();
    }
    Hive.init(current.path);

    await _writeOps(
      await Hive.openBox<Split>('splits'),
      HiveFixtureData.splitOps(),
    );
    await _writeOps(
      await Hive.openBox<SplitPreference>('split_preferences'),
      HiveFixtureData.splitPreferenceOps(),
    );
    // Overwritten and deleted keys, left in the file: never compacted.
    final plans = await Hive.openBox<WorkoutPlan>('workout_plans');
    await _writeOps(plans, HiveFixtureData.planOps());
    // The same, then compacted: only live frames remain.
    final sessions = await Hive.openBox<WorkoutSession>('workout_sessions');
    await _writeOps(sessions, HiveFixtureData.sessionOps());
    await sessions.compact();
    await _writeOps(
      await Hive.openBox<TrainingBlock>('training_blocks'),
      HiveFixtureData.blockOps(),
    );
    await _writeOps(
      await Hive.openBox<TrainingWeek>('training_weeks'),
      HiveFixtureData.weekOps(),
    );
    await _writeOps(
      await Hive.openBox<WorkoutProgress>('workout_progress'),
      HiveFixtureData.progressOps(),
    );
    await _writeOps(
      await Hive.openBox<dynamic>('exercise_definitions'),
      HiveFixtureData.exerciseDefinitionOps(),
    );
    await _writeOps(
      await Hive.openBox<dynamic>('training_operations'),
      HiveFixtureData.operationOps(),
    );
    await Hive.close();

    // Boxes from before ids became keys: auto-increment int keys.
    final legacy = Directory('$_out/legacy_int_keys')
      ..createSync(recursive: true);
    for (final f in legacy.listSync().whereType<File>()) {
      f.deleteSync();
    }
    Hive.init(legacy.path);
    final legacyPlans = await Hive.openBox<WorkoutPlan>('workout_plans');
    for (final p in HiveFixtureData.legacyPlans()) {
      await legacyPlans.add(p);
    }
    final legacySessions = await Hive.openBox<WorkoutSession>(
      'workout_sessions',
    );
    for (final s in HiveFixtureData.legacySessions()) {
      await legacySessions.add(s);
    }
    await Hive.close();

    for (final dir in [current, legacy]) {
      for (final f in dir.listSync().whereType<File>().where(
        (f) => f.path.endsWith('.lock'),
      )) {
        f.deleteSync();
      }
    }
  });
}
