// Proves the local database still reads, and writes, what users already have.
//
// test/fixtures/hive_2_2_3/ holds boxes written by the app's real adapters on
// Hive 2.2.3 (the package the app shipped with before hive_ce). These tests
// open copies of them with whatever Hive the project now depends on and assert
// every value equals what was written, then do the reverse: write with the
// current Hive, close, reopen, and compare.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
import 'package:gymapp/services/block_program.dart';
import 'package:gymapp/services/exercise_catalog.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/workout_today.dart';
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

/// Boxes whose types gained Hive fields after the 2.2.3 fixtures were taken
/// (pending sets, plan guidance, supersets, progression, load modes, block
/// programs). Their frames can't match the 2.2.3 bytes: a frame written now
/// also carries the new fields, as nulls, so its field count, length and CRC
/// differ. [_expectGrownBoxesMatch] checks them as closely as that allows.
const _grownSince223 = {'workout_plans', 'workout_sessions'};

/// One frame of a box file, as bytes: its key, and either its whole bytes (a
/// delete) or the typeId byte its value starts with.
List<String> _frames(Uint8List bytes) {
  final data = ByteData.sublistView(bytes);
  final frames = <String>[];
  var offset = 0;
  while (offset < bytes.length) {
    final length = data.getUint32(offset, Endian.little);
    final keyLength = bytes[offset + 4] == 0 ? 5 : 2 + bytes[offset + 5];
    final keyEnd = offset + 4 + keyLength;
    final key = bytes.sublist(offset + 4, keyEnd).join(',');
    frames.add(
      length == 4 + keyLength + 4
          ? 'delete $key: ${bytes.sublist(offset, offset + length).join(',')}'
          : 'put $key: type ${bytes[keyEnd]}',
    );
    offset += length;
  }
  expect(offset, bytes.length, reason: 'a frame runs past the end');
  return frames;
}

/// A model object as its adapter wrote it: field index to raw value.
class _Raw<M> {
  final int typeId;
  final Map<int, Object?> fields;
  const _Raw(this.typeId, this.fields);
}

/// Reads any generated adapter's frame without the model class, so two files
/// can be compared field by field.
class _RawAdapter<M> extends TypeAdapter<_Raw<M>> {
  @override
  final int typeId;
  const _RawAdapter(this.typeId);

  @override
  _Raw<M> read(BinaryReader reader) {
    final count = reader.readByte();
    return _Raw(typeId, {
      for (var i = 0; i < count; i++) reader.readByte(): reader.read(),
    });
  }

  @override
  void write(BinaryWriter writer, _Raw<M> obj) =>
      throw UnsupportedError('read only');
}

/// [value] as plain, comparable data. Doubles and DateTimes are kept exact.
Object? _plain(Object? value) => switch (value) {
  _Raw(:final typeId, :final fields) => {
    'typeId': typeId,
    for (final e in fields.entries) 'field ${e.key}': _plain(e.value),
  },
  final List list => [for (final v in list) _plain(v)],
  final Map map => {
    for (final e in map.entries)
      '${e.key.runtimeType}:${e.key}': _plain(e.value),
  },
  final double d => 'double:${(ByteData(8)..setFloat64(0, d)).getUint64(0)}',
  final DateTime t => 'dt:${t.microsecondsSinceEpoch}${t.isUtc ? 'Z' : ''}',
  final other => other,
};

/// [now] without the fields [then] never had and [now] holds as null: what a
/// grown adapter adds to a value that predates its new fields.
Object? _withoutNewNulls(Object? now, Object? then) {
  if (now is Map && then is Map) {
    final isModel = now.containsKey('typeId');
    return {
      for (final e in now.entries)
        if (!(isModel &&
            e.key.toString().startsWith('field ') &&
            e.value == null &&
            !then.containsKey(e.key)))
          e.key: _withoutNewNulls(e.value, then[e.key]),
    };
  }
  if (now is List && then is List && now.length == then.length) {
    return [
      for (var i = 0; i < now.length; i++) _withoutNewNulls(now[i], then[i]),
    ];
  }
  return now;
}

/// Every box named [names] in [dir], read raw, by key.
Future<Map<String, Object?>> _readRaw(
  String dir,
  Iterable<String> names,
) async {
  Hive.init(dir);
  final out = <String, Object?>{};
  for (final name in names) {
    final box = await Hive.openBox<dynamic>(name);
    out[name] = _plain(box.toMap());
  }
  await Hive.close();
  return out;
}

/// Asserts the boxes [names] written into [written] are the 2.2.3 files in
/// [fixtures] in everything but the new fields: the same frames in the same
/// order (keys and deletes byte for byte, each value of the same type), and
/// every value holding every field it held, with the same value, plus only
/// new fields left null.
Future<void> _expectGrownBoxesMatch(
  String written,
  String fixtures,
  Iterable<String> names,
) async {
  for (final name in names) {
    expect(
      _frames(File('$written/$name.hive').readAsBytesSync()),
      _frames(File('$fixtures/$name.hive').readAsBytesSync()),
      reason: '$name.hive frames differ from the Hive 2.2.3 file',
    );
  }
  final scratch = await Directory.systemTemp.createTemp('opengym_hive_raw_');
  try {
    _copyBoxes(fixtures, scratch.path);
    // The grown models, each read raw under its own typeId.
    Hive
      ..registerAdapter(_RawAdapter<Set>(0), override: true)
      ..registerAdapter(_RawAdapter<Exercise>(1), override: true)
      ..registerAdapter(_RawAdapter<ExerciseTemplate>(2), override: true)
      ..registerAdapter(_RawAdapter<WorkoutPlan>(3), override: true)
      ..registerAdapter(_RawAdapter<WorkoutSession>(4), override: true)
      ..registerAdapter(_RawAdapter<SetTemplate>(5), override: true);
    final then = await _readRaw(scratch.path, names);
    final now = await _readRaw(written, names);
    for (final name in names) {
      expect(then[name], isNotEmpty, reason: name);
      expect(
        _withoutNewNulls(now[name], then[name]),
        equals(then[name]),
        reason: '$name values differ from the Hive 2.2.3 file',
      );
    }
  } finally {
    await Hive.close();
    Hive
      ..registerAdapter(SetAdapter(), override: true)
      ..registerAdapter(ExerciseAdapter(), override: true)
      ..registerAdapter(ExerciseTemplateAdapter(), override: true)
      ..registerAdapter(WorkoutPlanAdapter(), override: true)
      ..registerAdapter(WorkoutSessionAdapter(), override: true)
      ..registerAdapter(SetTemplateAdapter(), override: true);
    scratch.deleteSync(recursive: true);
  }
}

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

      final session =
          Hive.box<WorkoutSession>('workout_sessions').get('session-full')!;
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

    test(
      'write the same bytes on disk for the same writes as Hive 2.2.3',
      () async {
        // The strongest compatibility statement: replay the fixture's writes with
        // the current Hive and compare the files byte for byte. Frames embed a
        // CRC, so equality means the encoding, key frames and ordering match.
        Hive.init(temp.path);
        await _openAll();
        await _writeFixtureData();
        await Hive.close();

        for (final name in _expected().keys) {
          if (_grownSince223.contains(name)) continue;
          expect(
            File('${temp.path}/$name.hive').readAsBytesSync(),
            File('$_fixtures/$name.hive').readAsBytesSync(),
            reason: '$name.hive differs from the Hive 2.2.3 file',
          );
        }
        await _expectGrownBoxesMatch(temp.path, _fixtures, _grownSince223);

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
        await _expectGrownBoxesMatch(
          legacy.path,
          '$_fixtures/legacy_int_keys',
          ['workout_plans', 'workout_sessions'],
        );
      },
    );

    test('leave a 2.2.3 file byte for byte as it was when only read', () async {
      _copyBoxes(_fixtures, temp.path);
      _copyBoxes('$_fixtures/legacy_int_keys', '${temp.path}/legacy');
      Hive.init(temp.path);
      await _openAll();
      _expectBoxesMatch(_expected());
      await Hive.close();
      Hive.init('${temp.path}/legacy');
      await Hive.openBox<WorkoutPlan>('workout_plans');
      await Hive.openBox<WorkoutSession>('workout_sessions');
      await Hive.close();

      for (final name in _expected().keys) {
        expect(
          File('${temp.path}/$name.hive').readAsBytesSync(),
          File('$_fixtures/$name.hive').readAsBytesSync(),
          reason: 'reading rewrote $name.hive',
        );
      }
      for (final name in ['workout_plans', 'workout_sessions']) {
        expect(
          File('${temp.path}/legacy/$name.hive').readAsBytesSync(),
          File('$_fixtures/legacy_int_keys/$name.hive').readAsBytesSync(),
          reason: 'reading rewrote legacy $name.hive',
        );
      }
    });

    test('keep every field added since 2.2.3 across a reopen', () async {
      final program = BlockProgram(
        weeks: BlockProgram.buildAndDeload(3).weeks,
        startLoadPercent: 2.5,
        repeatOf: 'block-1',
      );
      final swappedOut = Exercise(
        name: 'Bench Press',
        exerciseId: 'ex-bench',
        sets: [Set(reps: 8, weight: 80, done: true)],
        supersetGroup: 'a',
        loadMode: 'weight',
      );
      final plan = WorkoutPlan(
        id: 'plan-new',
        name: 'Push',
        splitId: 'split',
        exercises: [
          ExerciseTemplate(
            name: 'Bench Press',
            exerciseId: 'ex-bench',
            sets: 3,
            setTargets: [
              SetTemplate(reps: 8, weight: 80, rpe: 8, repsMin: 6, repsMax: 10),
            ],
            prescription: '3 x 6-10',
            effort: 'RIR 2',
            rest: '2-3 min',
            supersetGroup: 'a',
            progression: const {
              'model': 'double',
              'repsMin': 6,
              'repsMax': 10,
              'increment': 2.5,
            },
            loadMode: 'assisted',
          ),
        ],
        blockPrograms: {'block-2': program.toMap()},
      );
      final session = WorkoutSession(
        id: 'session-new',
        date: kLocalStamp,
        planName: 'Push',
        planId: 'plan-new',
        weekNumber: 1,
        exercises: [
          Exercise(
            name: 'Dip',
            exerciseId: 'ex-dip',
            sets: [Set(reps: 10, weight: -20, done: true)],
            unperformed: [Set(reps: 10, weight: -20, done: false)],
            supersetGroup: 'a',
            loadMode: 'assisted',
            adjustments: {
              TodayAdjustments.swappedFrom: WorkoutToday.snapshot(swappedOut),
              TodayAdjustments.deferredFrom: 0,
              TodayAdjustments.unlinked: true,
              TodayAdjustments.progression: 'applied',
            },
          ),
        ],
      );
      final planJson = jsonEncode(plan.toJson());
      final sessionJson = jsonEncode(session.toJson());

      Hive.init(temp.path);
      await _openAll();
      await Hive.box<WorkoutPlan>('workout_plans').put(plan.id, plan);
      await Hive.box<WorkoutSession>(
        'workout_sessions',
      ).put(session.id, session);
      await Hive.close();

      Hive.init(temp.path);
      await _openAll();
      final readPlan = Hive.box<WorkoutPlan>('workout_plans').get('plan-new')!;
      final readSession =
          Hive.box<WorkoutSession>('workout_sessions').get('session-new')!;
      expect(jsonEncode(readPlan.toJson()), planJson);
      expect(jsonEncode(readSession.toJson()), sessionJson);

      // Typed reads of the nested maps, which Hive hands back untyped.
      final readProgram = BlockProgram.of(readPlan, 'block-2');
      expect(readProgram.repeatOf, 'block-1');
      expect(readProgram.startLoadPercent, 2.5);
      expect(readProgram.toMap(), program.toMap());
      final template = readPlan.exercises.single;
      expect(template.setTargets!.single.repsMin, 6);
      expect(template.setTargets!.single.repsMax, 10);
      expect(template.progression!['increment'], 2.5);
      final exercise = readSession.exercises.single;
      expect(exercise.sets.single.done, isTrue);
      expect(exercise.unperformed!.single.done, isFalse);
      final restored = WorkoutToday.restore(readSession).exercises.single;
      expect(restored.name, 'Bench Press');
      expect(restored.exerciseId, 'ex-bench');
      expect(restored.sets.single.done, isTrue);
      expect(restored.adjustments, isNull);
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
