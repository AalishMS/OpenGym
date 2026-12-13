// Proves the local database still reads, and writes, what users already have.
//
// test/fixtures/hive_2_2_3/ holds boxes written by the app's real adapters on
// Hive 2.2.3 (the package the app shipped with before hive_ce). These tests
// open copies of them with whatever Hive the project now depends on and assert
// every value equals what was written, then do the reverse: write with the
// current Hive, close, reopen, and compare.
import 'dart:io';

import 'package:flutter/services.dart';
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
import 'package:gymapp/services/exercise_catalog.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/hive_fixture_data.dart';

const _fixtures = 'test/fixtures/hive_2_2_3';

void _registerAdapters() {
  void register<T>(TypeAdapter<T> adapter) {
    if (!Hive.isAdapterRegistered(adapter.typeId)) {
      Hive.registerAdapter<T>(adapter);
    }
  }

  register<Set>(SetAdapter());
  register<Exercise>(ExerciseAdapter());
  register<ExerciseTemplate>(ExerciseTemplateAdapter());
  register<WorkoutPlan>(WorkoutPlanAdapter());
  register<WorkoutSession>(WorkoutSessionAdapter());
  register<SetTemplate>(SetTemplateAdapter());
  register<Split>(SplitAdapter());
  register<SplitPreference>(SplitPreferenceAdapter());
  register<TrainingBlock>(TrainingBlockAdapter());
  register<TrainingWeek>(TrainingWeekAdapter());
  register<WorkoutProgress>(WorkoutProgressAdapter());
}

void _copyBoxes(String from, String to) {
  Directory(to).createSync(recursive: true);
  for (final f in Directory(
    from,
  ).listSync().whereType<File>().where((f) => f.path.endsWith('.hive'))) {
    f.copySync('$to/${f.uri.pathSegments.last}');
  }
}

/// Every box the app opens, with what the fixture says it must hold.
/// Boxes whose types gained Hive fields after the 2.2.3 fixtures were taken.
const _grownSince223 = {'workout_plans', 'workout_sessions'};

Map<String, Map<Object, Object?>> _expected() => {
  'splits': finalState(HiveFixtureData.splitOps()),
  'split_preferences': finalState(HiveFixtureData.splitPreferenceOps()),
  'workout_plans': finalState(HiveFixtureData.planOps()),
  'workout_sessions': finalState(HiveFixtureData.sessionOps()),
  'training_blocks': finalState(HiveFixtureData.blockOps()),
  'training_weeks': finalState(HiveFixtureData.weekOps()),
  'workout_progress': finalState(HiveFixtureData.progressOps()),
  'exercise_definitions': finalState(HiveFixtureData.exerciseDefinitionOps()),
  'training_operations': finalState(HiveFixtureData.operationOps()),
};

Future<void> _openAll() async {
  await Hive.openBox<Split>('splits');
  await Hive.openBox<SplitPreference>('split_preferences');
  await Hive.openBox<WorkoutPlan>('workout_plans');
  await Hive.openBox<WorkoutSession>('workout_sessions');
  await Hive.openBox<TrainingBlock>('training_blocks');
  await Hive.openBox<TrainingWeek>('training_weeks');
  await Hive.openBox<WorkoutProgress>('workout_progress');
  await Hive.openBox<dynamic>('exercise_definitions');
  await Hive.openBox<dynamic>('training_operations');
}

/// Applies [ops] to [box] the way the app does: put, or delete.
Future<void> _write<V>(Box<V> box, List<FixtureOp<V>> ops) async {
  for (final (key, value) in ops) {
    if (value == null) {
      await box.delete(key);
    } else {
      await box.put(key, value);
    }
  }
}

/// An open box by name, whatever its type argument.
Box<dynamic> _box(String name) => switch (name) {
  'splits' => Hive.box<Split>(name),
  'split_preferences' => Hive.box<SplitPreference>(name),
  'workout_plans' => Hive.box<WorkoutPlan>(name),
  'workout_sessions' => Hive.box<WorkoutSession>(name),
  'training_blocks' => Hive.box<TrainingBlock>(name),
  'training_weeks' => Hive.box<TrainingWeek>(name),
  'workout_progress' => Hive.box<WorkoutProgress>(name),
  _ => Hive.box<dynamic>(name),
};

/// Writes the whole fixture data set, in the order the generator wrote it, to
/// the boxes [_openAll] opened: puts, overwrites, deletes, then compaction of
/// the sessions box.
Future<void> _writeFixtureData() async {
  await _write(Hive.box<Split>('splits'), HiveFixtureData.splitOps());
  await _write(
    Hive.box<SplitPreference>('split_preferences'),
    HiveFixtureData.splitPreferenceOps(),
  );
  await _write(
    Hive.box<WorkoutPlan>('workout_plans'),
    HiveFixtureData.planOps(),
  );
  final sessions = Hive.box<WorkoutSession>('workout_sessions');
  await _write(sessions, HiveFixtureData.sessionOps());
  await sessions.compact();
  await _write(
    Hive.box<TrainingBlock>('training_blocks'),
    HiveFixtureData.blockOps(),
  );
  await _write(
    Hive.box<TrainingWeek>('training_weeks'),
    HiveFixtureData.weekOps(),
  );
  await _write(
    Hive.box<WorkoutProgress>('workout_progress'),
    HiveFixtureData.progressOps(),
  );
  await _write(
    Hive.box<dynamic>('exercise_definitions'),
    HiveFixtureData.exerciseDefinitionOps(),
  );
  await _write(
    Hive.box<dynamic>('training_operations'),
    HiveFixtureData.operationOps(),
  );
}

void _expectBoxesMatch(Map<String, Map<Object, Object?>> expected) {
  for (final entry in expected.entries) {
    final box = _box(entry.key);
    expect(
      describeBox(box.toMap()),
      equals(describeBox(entry.value)),
      reason: 'box ${entry.key}',
    );
    expect(box.length, entry.value.length, reason: 'box ${entry.key}');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('opengym_hive_compat_');
    _registerAdapters();
  });

  tearDown(() async {
    await Hive.close();
    if (temp.existsSync()) temp.deleteSync(recursive: true);
  });

  group('boxes written by Hive 2.2.3', () {
    test(
      'open with the current Hive and hold every value that was written',
      () async {
        _copyBoxes(_fixtures, temp.path);
        Hive.init(temp.path);
        await _openAll();

        _expectBoxesMatch(_expected());
      },
    );

    test('typed access returns real model objects', () async {
      _copyBoxes(_fixtures, temp.path);
      Hive.init(temp.path);
      await _openAll();

      final session = Hive.box<WorkoutSession>('workout_sessions')
          .get('session-full')!;
      expect(session.isInBox, isTrue);
      expect(session.exercises.first.sets.first.weight, 102.5);
      expect(session.exercises.first.sets[2].weight, -22.5);
      expect(session.planExerciseIds, ['ex-bench-0001', 'ex-squat-0002', '']);
      expect(session.completionTransition!['nested'], isA<Map>());
      final plan = Hive.box<WorkoutPlan>('workout_plans').get('plan-full')!;
      expect(plan.planColor, kBigColor);
      expect(plan.exercises.first.setTargets![1].weight, -15.0);
    });

    test('keep each DateTime instant and its UTC flag', () async {
      _copyBoxes(_fixtures, temp.path);
      Hive.init(temp.path);
      await _openAll();

      final split = Hive.box<Split>('splits').get('split-full')!;
      expect(split.updatedAt!.isAtSameMomentAs(kUtcStamp), isTrue);
      expect(split.createdAt.isAtSameMomentAs(kLocalStamp), isTrue);
      // Hive 2.2.3 stores the UTC flag with the instant; a UTC stamp stays
      // UTC and a local one stays local.
      expect(split.updatedAt!.isUtc, isTrue);
      expect(split.createdAt.isUtc, isFalse);
    });

    test('accept writes after being opened, and survive reopening', () async {
      _copyBoxes(_fixtures, temp.path);
      Hive.init(temp.path);
      await _openAll();

      final sessions = Hive.box<WorkoutSession>('workout_sessions');
      final added = WorkoutSession(
        date: kLocalStamp,
        planName: 'Added after the move',
        exercises: [
          Exercise(name: 'Row', sets: [Set(reps: 10, weight: -12.5)]),
        ],
        id: 'session-added',
      );
      await sessions.put('session-added', added);
      await sessions.delete('session-negative');
      await Hive.box<WorkoutPlan>('workout_plans').delete('plan-clean');
      await Hive.box<dynamic>('training_operations').delete('create');
      await Hive.close();

      Hive.init(temp.path);
      await _openAll();

      final expected = _expected();
      expected['workout_sessions']!
        ..remove('session-negative')
        ..['session-added'] = added;
      expected['workout_plans']!.remove('plan-clean');
      expected['training_operations']!.remove('create');
      _expectBoxesMatch(expected);
    });

    test('compact, then reopen, without losing a value', () async {
      _copyBoxes(_fixtures, temp.path);
      Hive.init(temp.path);
      await _openAll();
      for (final name in _expected().keys) {
        await _box(name).compact();
      }
      await Hive.close();

      Hive.init(temp.path);
      await _openAll();
      _expectBoxesMatch(_expected());
    });

    test('are read by HiveService.init, the app\'s own startup path', () async {
      final documents = Directory('${temp.path}/documents')..createSync();
      _copyBoxes(_fixtures, documents.path);
      _mockDocumentsDirectory(documents.path);
      // The id-key migration has already run for these boxes.
      SharedPreferences.setMockInitialValues({'idkey_migration_v1_done': true});

      await HiveService.init();

      _expectBoxesMatch(_expected());
      expect(ExerciseCatalog.stored.map((d) => d.id).toSet(), {
        'ex-custom-1',
        'ex-builtin-override',
      });
      expect(HiveService.getPlanById('plan-full')!.name, 'Push day');
      expect(
        HiveService.getSplitById('split-full')!.name,
        'Push / Pull / Legs',
      );
      expect(
        HiveService.getTrainingBlockById('block-full')!.plannedWeekCount,
        6,
      );
    });

    test('with int keys are re-keyed by the id migration at startup', () async {
      final documents = Directory('${temp.path}/documents')..createSync();
      _copyBoxes('$_fixtures/legacy_int_keys', documents.path);
      _mockDocumentsDirectory(documents.path);
      SharedPreferences.setMockInitialValues({});

      await HiveService.init();

      final plans = Hive.box<WorkoutPlan>('workout_plans');
      expect(plans.keys.toSet(), {for (final p in plans.values) p.id});
      expect(plans.values.map((p) => p.name).toSet(), {'Push', 'Pull'});
      final push = plans.values.firstWhere((p) => p.name == 'Push');
      expect(push.planColor, 0xFF2196F3);
      expect(push.dirty, isTrue);
      expect(push.updatedAt, isNotNull);
      expect(push.exercises.map((e) => e.name), ['Bench Press', 'Dip']);
      expect(push.exercises.last.setTargets!.single.weight, -20.0);
      expect(plans.values.firstWhere((p) => p.name == 'Pull').position, 1);

      final sessions = Hive.box<WorkoutSession>('workout_sessions');
      expect(sessions.keys.toSet(), {for (final s in sessions.values) s.id});
      final bench = sessions.values.firstWhere((s) => s.planName == 'push');
      expect(bench.planId, push.id);
      expect(bench.weekNumber, 2);
      expect(bench.date.isAtSameMomentAs(kLocalStamp2), isTrue);
      expect(bench.exercises.single.sets.single.weight, 60.0);
      expect(
        sessions.values.firstWhere((s) => s.planName == 'Unknown plan').planId,
        isNull,
      );
    });
  });

  group('boxes written by the current Hive', () {
    test(
      'round-trip every value, including overwrites, deletes and compaction',
      () async {
        Hive.init(temp.path);
        await _openAll();
        await _writeFixtureData();
        // Read-your-writes before closing, then again from disk.
        _expectBoxesMatch(_expected());
        await Hive.close();

        Hive.init(temp.path);
        await _openAll();
        _expectBoxesMatch(_expected());
      },
    );

    test(
      'keep the microseconds of a DateTime that Hive 2.2.3 dropped',
      () async {
        // The one deliberate difference: hive_ce 2.21 stores a DateTime's
        // microseconds, where Hive 2.2.3 kept whole milliseconds. Old data is
        // unaffected (it has none to keep); new stamps now read back exactly.
        final local = DateTime(2026, 3, 14, 9, 26, 53, 589, 417);
        final utc = DateTime.utc(2026, 3, 14, 9, 26, 53, 589, 417);
        Hive.init(temp.path);
        final box = await Hive.openBox<dynamic>('training_operations');
        await box.put('local', local);
        await box.put('utc', utc);
        await box.put(
          'split',
          Split(id: 's', name: 'n', createdAt: local, updatedAt: utc),
        );
        await Hive.close();

        Hive.init(temp.path);
        final reopened = await Hive.openBox<dynamic>('training_operations');
        expect(reopened.get('local'), local);
        expect(reopened.get('utc'), utc);
        expect((reopened.get('utc') as DateTime).isUtc, isTrue);
        final split = reopened.get('split') as Split;
        expect(
          split.createdAt.microsecondsSinceEpoch,
          local.microsecondsSinceEpoch,
        );
        expect(split.updatedAt, utc);
      },
    );

    test('write the same bytes on disk for the same writes as Hive 2.2.3', () async {
      // The strongest compatibility statement: replay the fixture's writes with
      // the current Hive and compare the files byte for byte. Frames embed a
      // CRC, so equality means the encoding, key frames and ordering match.
      Hive.init(temp.path);
      await _openAll();
      await _writeFixtureData();
      await Hive.close();

      for (final name in _expected().keys) {
        // Plans and sessions have since gained fields (pending sets, plan
        // guidance, supersets, progression, load modes, block programs).
        // Their typeIds and existing field indexes are unchanged, so the
        // 2.2.3 files still read back (tested above), but a frame written
        // now carries the new fields and can't match byte for byte.
        if (_grownSince223.contains(name)) continue;
        expect(
          File('${temp.path}/$name.hive').readAsBytesSync(),
          File('$_fixtures/$name.hive').readAsBytesSync(),
          reason: '$name.hive differs from the Hive 2.2.3 file',
        );
      }

      // The boxes from before ids became keys: `add` with int keys.
      final legacy = await Directory('${temp.path}/legacy').create();
      Hive.init(legacy.path);
      final plans = await Hive.openBox<WorkoutPlan>('workout_plans');
      for (final plan in HiveFixtureData.legacyPlans()) {
        await plans.add(plan);
      }
      final sessions = await Hive.openBox<WorkoutSession>('workout_sessions');
      for (final session in HiveFixtureData.legacySessions()) {
        await sessions.add(session);
      }
      await Hive.close();
      // Both legacy boxes hold grown types; see above. They must still be
      // written and read back with int keys.
      for (final name in ['workout_plans', 'workout_sessions']) {
        expect(File('${legacy.path}/$name.hive').existsSync(), isTrue);
      }
    });
  });
}

void _mockDocumentsDirectory(String path) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/path_provider'),
        (call) async =>
            call.method == 'getApplicationDocumentsDirectory' ? path : null,
      );
  addTearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        ),
  );
}
