import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/split_preference.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/repositories/training_block_repository.dart';
import 'package:gymapp/services/exercise_catalog.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/supabase_service.dart';
import 'package:gymapp/services/sync_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/replica_api.dart';

const _sessionId = '00000000-0000-4000-8000-0000000000a1';
const _exerciseId = '00000000-0000-4000-8000-0000000000e1';

/// Every open screen reads its data again when a sync announces a change, so
/// it announces one only when this device's data really is different.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final storage = HiveTestHarness();
  late ReplicaApi api;
  late StreamSubscription<void> changes;
  late StreamSubscription<void> statuses;
  var announced = 0;
  var statusChanges = 0;
  var waited = Duration.zero;

  WorkoutSession workout({double weight = 60}) => WorkoutSession(
    id: _sessionId,
    date: DateTime(2026, 5, 1, 18),
    startedAt: DateTime(2026, 5, 1, 18),
    planName: 'Push',
    planId: planId,
    splitId: splitId,
    userId: owner,
    trainingWeekId: HiveService.getAllTrainingWeeksRaw().first.id,
    weekNumber: 1,
    exercises: [
      Exercise(name: 'Bench', sets: [gym.Set(reps: 8, weight: weight)]),
    ],
  );

  /// Syncs and says how often it announced a change. As in the app, an upload
  /// arrives a couple of seconds after the edit.
  Future<int> sync() async {
    waited += const Duration(seconds: 2);
    announced = statusChanges = 0;
    await SyncService.instance.syncNow();
    await Future<void>.delayed(Duration.zero);
    return announced;
  }

  Map<String, dynamic> stored(String table, [String? id]) => api.tables[table]!
      .firstWhere((row) => id == null || (row['id'] ?? row['user_id']) == id);

  /// Another device changes [row] on the server.
  void edited(Map<String, dynamic> row, Map<String, dynamic> change) {
    final at = api.nextSequence();
    row
      ..addAll(change)
      ..addAll({'updated_at': at, 'accepted_at': at, 'server_seq': at});
  }

  setUpAll(() async {
    SyncService.requirePreparedAccount = false;
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
      httpClient: MockClient((request) async {
        final response = await api.handle(request);
        return http.Response(
          response.body,
          response.statusCode,
          headers: {'content-type': 'application/json', ...response.headers},
          request: request,
        );
      }),
    );
  });
  tearDownAll(() => Supabase.instance.dispose());

  setUp(() async {
    api =
        ReplicaApi()
          ..serverSchema = 5
          ..judgesEditTimes = true
          ..clockAfterWrites = true
          ..serverNow = () => DateTime.now().add(waited);
    waited = Duration.zero;
    SyncClock.reset();
    SyncService.instance.forgetNegotiatedSchemas();
    SharedPreferences.setMockInitialValues({});
    await storage.open(includeSplits: true);
    await HiveService.putSplitRaw(
      Split(
        id: splitId,
        name: 'A',
        userId: owner,
        createdAt: stamp,
        updatedAt: stamp,
        dirty: true,
      ),
    );
    await HiveService.putPlanRaw(
      WorkoutPlan(
        id: planId,
        name: 'Push',
        splitId: splitId,
        userId: owner,
        updatedAt: stamp,
        dirty: true,
        exercises: [],
      ),
    );
    await TrainingBlockMigration().normalize(ownerId: owner);
    await SupabaseService.auth.getSessionFromUrl(
      Uri.parse(
        'io.opengym.app://callback/#access_token=test&refresh_token=test&expires_in=3600&token_type=bearer&type=signup',
      ),
    );
    changes = SyncService.instance.changes.listen((_) => announced++);
    statuses = SyncService.instance.statusChanges.listen((_) {
      statusChanges++;
    });
    await HiveService.upsertSession(workout());
    await HiveService.putSplitPreference(
      SplitPreference(
        userId: owner,
        activeSplitId: splitId,
        updatedAt: stamp,
        dirty: true,
      ),
    );
    // Two, so that what the first one uploads has also come back.
    await sync();
    await sync();
    expect(SyncService.instance.status, SyncStatus.synced);
  });
  tearDown(() async {
    api.intercept = null;
    await changes.cancel();
    await statuses.cancel();
    await SupabaseService.signOut();
    await storage.close();
    SyncClock.reset();
  });

  test('a sync with nothing new announces only its status', () async {
    expect(await sync(), 0);
    expect(statusChanges, greaterThan(0));
    expect(SyncService.instance.status, SyncStatus.synced);
  });

  test('uploading a saved set announces only its status', () async {
    await HiveService.upsertSession(workout(weight: 62.5));
    expect(await sync(), 0);
    expect(statusChanges, greaterThan(0));
    final sent = stored('workout_sessions');
    expect(sent['data'].toString(), contains('62.5'));
    final held = HiveService.getSessionById(_sessionId)!;
    expect(held.dirty, isFalse);
    expect(held.exercises.single.sets.single.weight, 62.5);
  });

  test('uploading a plan, a split, a block and an exercise does too', () async {
    await HiveService.upsertPlan(
      HiveService.getPlanById(planId)!.copyWith(
        name: 'Push A',
        exercises: [ExerciseTemplate(name: 'Sled zigzag', sets: 3)],
      ),
    );
    await HiveService.upsertSplit(
      HiveService.getSplitById(splitId)!.copyWith(name: 'Mine'),
    );
    final block = HiveService.getAllTrainingBlocksRaw().first;
    await TrainingBlockRepository(
      ownerId: () => owner,
    ).renameBlock(splitId, block.id, 'Strength');
    expect(await sync(), 0);
    expect(stored('workout_plans')['name'], 'Push A');
    expect(stored('splits', splitId)['name'], 'Mine');
    expect(stored('training_blocks', block.id)['name'], 'Strength');
    expect(
      api.tables['exercise_definitions'].toString(),
      contains('Sled zigzag'),
    );
    expect(HiveService.getPlanById(planId)!.dirty, isFalse);
  });

  test(
    'a sync that fails before it reads anything announces no change',
    () async {
      await HiveService.upsertSession(workout(weight: 65));
      api.intercept = (_) async => api.failure(503, '503', 'Unavailable');
      expect(await sync(), 0);
      expect(statusChanges, greaterThan(0));
      expect(HiveService.getSessionById(_sessionId)!.dirty, isTrue);
    },
  );

  group('a change made on another device is announced:', () {
    test('a workout', () async {
      final row = stored('workout_sessions');
      final data = {...row['data'] as Map<String, dynamic>, 'planName': 'Pull'};
      edited(row, {'data': data, 'plan_name': 'Pull'});
      expect(await sync(), greaterThan(0));
      expect(HiveService.getSessionById(_sessionId)!.planName, 'Pull');
    });

    test('a new workout', () async {
      const id = '00000000-0000-4000-8000-0000000000a2';
      final first = stored('workout_sessions');
      final row = {
        ...first,
        'id': id,
        'data': {...first['data'] as Map<String, dynamic>, 'id': id},
      };
      edited(row, {});
      api.tables['workout_sessions']!.add(row);
      expect(await sync(), greaterThan(0));
      expect(HiveService.getSessionById(id), isNotNull);
    });

    test('a deleted workout', () async {
      edited(stored('workout_sessions'), {'deleted_at': api.nextSequence()});
      expect(await sync(), greaterThan(0));
      expect(HiveService.getSessions(), isEmpty);
    });

    test('a plan', () async {
      final row = stored('workout_plans');
      final data = {...row['data'] as Map<String, dynamic>, 'name': 'Chest'};
      edited(row, {'data': data, 'name': 'Chest'});
      expect(await sync(), greaterThan(0));
      expect(HiveService.getPlanById(planId)!.name, 'Chest');
    });

    test('a split', () async {
      edited(stored('splits', splitId), {'name': 'B'});
      expect(await sync(), greaterThan(0));
      expect(HiveService.getSplitById(splitId)!.name, 'B');
    });

    test('a block', () async {
      final row = stored('training_blocks');
      edited(row, {'name': 'Strength'});
      expect(await sync(), greaterThan(0));
      expect(
        HiveService.getAllTrainingBlocksRaw().map((b) => b.name),
        contains('Strength'),
      );
    });

    test('the length of a block', () async {
      final row = stored('training_blocks');
      final held = HiveService.getAllTrainingBlocksRaw().firstWhere(
        (b) => b.id == row['id'],
      );
      final longer = held.plannedWeekCount! + 3;
      final at = api.nextSequence();
      edited(row, {
        'planned_week_count': longer,
        'planned_week_count_updated_at': at,
        'planned_week_count_accepted_at': at,
      });
      expect(await sync(), greaterThan(0));
      expect(
        HiveService.getAllTrainingBlocksRaw()
            .firstWhere((b) => b.id == row['id'])
            .plannedWeekCount,
        longer,
      );
    });

    test('a week', () async {
      final row = stored('training_weeks');
      edited(row, {'deleted_at': api.nextSequence()});
      expect(await sync(), greaterThan(0));
    });

    test('progress through a plan', () async {
      final row = stored('workout_progress');
      edited(row, {'revision': _sessionId});
      expect(await sync(), greaterThan(0));
      expect(
        HiveService.getWorkoutProgressById(row['id'] as String)!.revision,
        _sessionId,
      );
    });

    test('an exercise', () async {
      final row = {
        'id': _exerciseId,
        'user_id': owner,
        'deleted_at': null,
        'data': {
          'id': _exerciseId,
          'name': 'Sled drag',
          'aliases': <String>[],
          'category': 'Custom',
          'builtIn': false,
        },
      };
      edited(row, {});
      api.tables.putIfAbsent('exercise_definitions', () => []).add(row);
      expect(await sync(), greaterThan(0));
      expect(ExerciseCatalog.label('Sled drag', _exerciseId), 'Sled drag');
    });

    test('the split in use', () async {
      const other = '00000000-0000-4000-8000-0000000000b2';
      final split = {...stored('splits', splitId), 'id': other, 'name': 'C'};
      edited(split, {});
      api.tables['splits']!.add(split);
      await sync();
      expect(await sync(), 0);
      edited(stored('split_preferences', owner), {'active_split_id': other});
      expect(await sync(), greaterThan(0));
      expect(
        HiveService.getAllSplitPreferencesRaw().single.activeSplitId,
        other,
      );
    });
  });

  test('what the last download brings in is announced and tidied up', () async {
    // It lands after everything was read once, between the uploads and the
    // last read, with a week this device has never heard of.
    const id = '00000000-0000-4000-8000-0000000000a3';
    await HiveService.upsertSession(workout(weight: 70));
    var arrived = false;
    api.intercept = (request) async {
      if (!arrived &&
          request.method == 'POST' &&
          request.url.path.endsWith('/workout_sessions')) {
        arrived = true;
        final first = stored('workout_sessions');
        final row = {
          ...first,
          'id': id,
          'data': {...first['data'] as Map<String, dynamic>, 'id': id},
        };
        edited(row, {});
        api.tables['workout_sessions']!.add(row);
      }
      return null;
    };
    expect(await sync(), greaterThan(0));
    expect(arrived, isTrue);
    expect(HiveService.getSessionById(id), isNotNull);
    expect(HiveService.getSessionById(_sessionId)!.dirty, isFalse);
  });

  test('a change the server starts or stops refusing is announced', () async {
    final split = HiveService.getSplitById(splitId)!;
    await HiveService.upsertSplit(split.copyWith(name: 'Refused'));
    api.intercept = (request) async {
      return request.method == 'POST' && request.url.path.endsWith('/splits')
          ? api.failure(400, '23514', 'violates check constraint')
          : null;
    };
    expect(await sync(), greaterThan(0));
    expect(SyncService.instance.rejectedRows, isNotEmpty);
    // Refused again: nothing is different.
    expect(await sync(), 0);
    api.intercept = null;
    expect(await sync(), greaterThan(0));
    expect(SyncService.instance.rejectedRows, isEmpty);
    expect(stored('splits', splitId)['name'], 'Refused');
  });
}
