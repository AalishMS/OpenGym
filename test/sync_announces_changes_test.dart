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
  var announced = 0;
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
    announced = 0;
    await SyncService.instance.syncNow();
    await Future<void>.delayed(Duration.zero);
    return announced;
  }

  Map<String, dynamic> onServer(String table, [String? id]) => api
      .tables[table]!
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
    await SupabaseService.signOut();
    await storage.close();
    SyncClock.reset();
  });

  test(
    'a sync that only uploads a saved set, or nothing, announces no change',
    () async {
      expect(await sync(), 0);
      expect(SyncService.instance.status, SyncStatus.synced);
      await HiveService.upsertSession(workout(weight: 62.5));
      expect(await sync(), 0);
      final sent = onServer('workout_sessions');
      expect(sent['data'].toString(), contains('62.5'));
      final held = HiveService.getSessionById(_sessionId)!;
      expect(held.dirty, isFalse);
      expect(held.exercises.single.sets.single.weight, 62.5);
    },
  );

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
    expect(onServer('workout_plans')['name'], 'Push A');
    expect(onServer('splits', splitId)['name'], 'Mine');
    expect(onServer('training_blocks', block.id)['name'], 'Strength');
    expect(
      api.tables['exercise_definitions'].toString(),
      contains('Sled zigzag'),
    );
    expect(HiveService.getPlanById(planId)!.dirty, isFalse);
  });

  /// [row] with [change] in the `data` this app reads.
  Map<String, dynamic> withData(
    Map<String, dynamic> row,
    Map<String, dynamic> change,
  ) => {
    'data': {...row['data'] as Map<String, dynamic>, ...change},
  };

  for (final (what, change, stored)
      in <(String, void Function(), bool Function())>[
        (
          'a workout',
          () {
            final row = onServer('workout_sessions');
            edited(row, {
              ...withData(row, {'planName': 'Pull'}),
              'plan_name': 'Pull',
            });
          },
          () => HiveService.getSessionById(_sessionId)!.planName == 'Pull',
        ),
        (
          'a deleted workout',
          () => edited(onServer('workout_sessions'), {
            'deleted_at': api.nextSequence(),
          }),
          () => HiveService.getSessions().isEmpty,
        ),
        (
          'a plan',
          () {
            final row = onServer('workout_plans');
            edited(row, {
              ...withData(row, {'name': 'Chest'}),
              'name': 'Chest',
            });
          },
          () => HiveService.getPlanById(planId)!.name == 'Chest',
        ),
        (
          'a split',
          () => edited(onServer('splits', splitId), {'name': 'B'}),
          () => HiveService.getSplitById(splitId)!.name == 'B',
        ),
        (
          'a block',
          () => edited(onServer('training_blocks'), {'name': 'Strength'}),
          () => HiveService.getAllTrainingBlocksRaw().any(
            (block) => block.name == 'Strength',
          ),
        ),
        (
          'progress through a plan',
          () => edited(onServer('workout_progress'), {'revision': _sessionId}),
          () =>
              HiveService.progressForPlan(splitId, planId)!.revision ==
              _sessionId,
        ),
        (
          'an exercise',
          () {
            final row = <String, dynamic>{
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
          },
          () => ExerciseCatalog.getById(_exerciseId)?.name == 'Sled drag',
        ),
      ]) {
    test('$what changed on another device is stored and announced', () async {
      change();
      expect(await sync(), greaterThan(0));
      expect(stored(), isTrue);
    });
  }

  test(
    'the split in use changed on another device is stored and announced',
    () async {
      const other = '00000000-0000-4000-8000-0000000000b2';
      final split = {...onServer('splits', splitId), 'id': other, 'name': 'C'};
      edited(split, {});
      api.tables['splits']!.add(split);
      await sync();
      expect(await sync(), 0);
      edited(onServer('split_preferences', owner), {'active_split_id': other});
      expect(await sync(), greaterThan(0));
      expect(
        HiveService.getAllSplitPreferencesRaw().single.activeSplitId,
        other,
      );
    },
  );
}
