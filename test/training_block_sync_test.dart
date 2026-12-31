import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise_definition.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/training_week.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/repositories/training_block_repository.dart';
import 'package:gymapp/services/exercise_catalog.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/supabase_service.dart';
import 'package:gymapp/services/sync_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/services/workout_progression_service.dart';
import 'package:gymapp/utils/training_block_identity.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/replica_api.dart';

void main() {
  final storage = HiveTestHarness();
  late ReplicaApi api;
  setUpAll(() async {
    // These tests sync an account without preparing its cache first.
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
    api = ReplicaApi();
    SyncService.instance.forgetNegotiatedSchemas();
    SharedPreferences.setMockInitialValues({});
    await storage.open(includeSplits: true);
    await SupabaseService.auth.getSessionFromUrl(
      Uri.parse(
        'io.opengym.app://callback/#access_token=test&refresh_token=test&expires_in=3600&token_type=bearer&type=signup',
      ),
    );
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
    api.requests.clear();
  });
  tearDown(() async {
    api.intercept = null;
    await SupabaseService.signOut();
    await storage.close();
  });

  test('a newer unmerged pull cannot erase a pending exercise merge', () async {
    const id = '11111111-1111-4111-8111-111111111111';
    final merged = ExerciseDefinition(
      id: id,
      name: 'DB Press',
      mergedIntoId: 'builtin:dumbbell-press',
      userId: owner,
      updatedAt: stamp,
      dirty: true,
    );
    await ExerciseCatalog.put(merged);
    api.tables['exercise_definitions'] = [
      {
        'id': id,
        'user_id': owner,
        'updated_at': stamp.add(const Duration(days: 10)).toIso8601String(),
        'server_seq': stamp.add(const Duration(days: 11)).toIso8601String(),
        'data': {...merged.toJson(), 'mergedIntoId': null},
      },
    ];
    await SyncService.instance.syncNow();
    expect(ExerciseCatalog.canonicalId(id), 'builtin:dumbbell-press');
    expect(ExerciseCatalog.getById(id)!.dirty, isFalse);
    expect(
      (api.tables['exercise_definitions']!.single['data']
          as Map)['mergedIntoId'],
      'builtin:dumbbell-press',
    );
  });

  test('a remote merge wins over a newer local unmerged name edit', () async {
    const id = '11111111-1111-4111-8111-111111111111';
    final local = ExerciseDefinition(
      id: id,
      name: 'My press',
      userId: owner,
      updatedAt: stamp.add(const Duration(days: 10)),
      dirty: true,
    );
    await ExerciseCatalog.put(local);
    api.tables['exercise_definitions'] = [
      {
        'id': id,
        'user_id': owner,
        'updated_at': stamp.toIso8601String(),
        'server_seq': stamp.add(const Duration(days: 11)).toIso8601String(),
        'data': {...local.toJson(), 'mergedIntoId': 'builtin:dumbbell-press'},
      },
    ];
    await SyncService.instance.syncNow();
    expect(ExerciseCatalog.canonicalId(id), 'builtin:dumbbell-press');
    expect(ExerciseCatalog.getById(id)!.dirty, isFalse);
  });

  test(
    'a block length and the weeks a plan has reached come back on a new device',
    () async {
      final repo = TrainingBlockRepository(ownerId: () => owner);
      final block = await repo.createBlock(
        splitId: splitId,
        name: 'Build',
        weekCount: 4,
      );
      final first = repo.weeksForBlock(splitId, block.id).single;
      final progress = repo.progressForPlan(splitId, planId)!;
      await HiveService.putWorkoutProgressRaw(
        progress.copyWith(activeWeekId: first.id, availableWeekIds: [first.id]),
      );
      await HiveService.putSessionRaw(
        WorkoutSession(
          id: 'lazy-log',
          planId: planId,
          planName: 'Push',
          splitId: splitId,
          userId: owner,
          trainingWeekId: first.id,
          date: stamp,
          isCompleted: false,
          startedAt: stamp,
          durationSeconds: 60,
          exercises: [],
        ),
      );
      await WorkoutProgressionService(
        ownerId: () => owner,
      ).complete('lazy-log');
      final weeks = repo.weeksForBlock(splitId, block.id);
      await SyncService.instance.syncNow(fullReconciliation: true);
      expect(SyncService.instance.status, SyncStatus.synced);
      final row = api.tables['training_blocks']!.singleWhere(
        (r) => r['id'] == block.id,
      );
      expect(row['planned_week_count'], 4);
      expect(api.tables['workout_progress']!.single['available_week_ids'], [
        first.id,
        weeks.last.id,
      ]);
      await HiveService.clearTrainingData();
      await SyncService.instance.syncNow(fullReconciliation: true);
      expect(HiveService.getTrainingBlockById(block.id)!.plannedWeekCount, 4);
      expect(repo.progressForPlan(splitId, planId)!.availableWeekIds, [
        first.id,
        weeks.last.id,
      ]);
    },
  );

  test(
    'a split whose name is taken on the server is renamed and uploaded',
    () async {
      var rejected = false;
      api.intercept = (r) async {
        if (r.method == 'POST' && r.url.path.endsWith('/splits') && !rejected) {
          rejected = true;
          return http.Response(
            '{"code":"23505","message":"duplicate split name"}',
            409,
          );
        }
        return null;
      };
      await SyncService.instance.syncNow();
      expect(HiveService.getSplitById(splitId)!.name, 'A (2)');
      expect(HiveService.getSplitById(splitId)!.dirty, isFalse);
    },
  );

  test(
    'a workout edited while it uploads stays marked to upload again',
    () async {
      final week = HiveService.getAllTrainingWeeksRaw().single;
      await HiveService.putSessionRaw(
        WorkoutSession(
          id: '00000000-0000-4000-8000-000000000004',
          date: stamp,
          planName: 'Push',
          planId: planId,
          splitId: splitId,
          userId: owner,
          trainingWeekId: week.id,
          exercises: [],
          updatedAt: stamp,
          dirty: true,
        ),
      );
      var edited = false;
      api.intercept = (r) async {
        if (!edited &&
            r.method == 'POST' &&
            r.url.path.endsWith('/workout_sessions')) {
          edited = true;
          final current = HiveService.getAllSessionsRaw().single;
          await HiveService.upsertSession(
            current.copyWith(durationSeconds: 99),
          );
        }
        return null;
      };
      await SyncService.instance.syncNow();
      expect(edited, isTrue);
      expect(HiveService.getAllSessionsRaw().single.durationSeconds, 99);
      expect(HiveService.getAllSessionsRaw().single.dirty, isTrue);
    },
  );

  Map<String, dynamic> remoteSession(String id, {String? sequence}) {
    final week = HiveService.getAllTrainingWeeksRaw().first;
    final value = WorkoutSession(
      id: id,
      date: stamp,
      planName: 'Push',
      planId: planId,
      splitId: splitId,
      userId: owner,
      trainingWeekId: week.id,
      exercises: [],
      updatedAt: stamp,
    );
    return {
      'id': id,
      'user_id': owner,
      'split_id': splitId,
      'plan_id': planId,
      'training_week_id': value.trainingWeekId,
      'plan_name': 'Push',
      'week_number': week.number,
      'date': stamp.toIso8601String(),
      'updated_at': stamp.toIso8601String(),
      'deleted_at': null,
      'server_seq':
          sequence ?? stamp.add(const Duration(days: 2)).toIso8601String(),
      'data': value.toJson(),
    };
  }

  test('more than a page of workouts with one timestamp all arrive', () async {
    await SyncService.instance.syncNow();
    api.tables['workout_sessions'] = List.generate(
      1003,
      (i) => remoteSession(
        '10000000-0000-4000-8000-${i.toString().padLeft(12, '0')}',
      ),
    );
    await SyncService.instance.syncNow();
    expect(HiveService.getAllSessionsRaw(), hasLength(1003));
  });

  test('a full sync finds a workout behind the cursor', () async {
    await SyncService.instance.syncNow();
    final frontier = remoteSession(
      'frontier',
      sequence: stamp.add(const Duration(days: 4)).toIso8601String(),
    );
    api.tables['workout_sessions'] = [frontier];
    await SyncService.instance.syncNow();
    api.tables['workout_sessions']!.add(
      remoteSession(
        'late',
        sequence: stamp.add(const Duration(days: 3)).toIso8601String(),
      ),
    );
    await SyncService.instance.syncNow();
    expect(HiveService.getSessionById('late'), isNull);
    await SyncService.instance.syncNow(fullReconciliation: true);
    expect(HiveService.getSessionById('late'), isNotNull);
  });

  test(
    'an answer that arrives after the account changed is not stored',
    () async {
      await SyncService.instance.syncNow();
      final started = Completer<void>();
      final response = Completer<void>();
      api.intercept = (r) async {
        if (r.method == 'GET' && r.url.path.endsWith('/splits')) {
          started.complete();
          await response.future;
          return http.Response(
            jsonEncode([
              {
                'id': 'stale-account-split',
                'user_id': owner,
                'name': 'Stale',
                'created_at': stamp.toIso8601String(),
                'updated_at': stamp.toIso8601String(),
                'server_seq': stamp.toIso8601String(),
              },
            ]),
            200,
          );
        }
        return null;
      };
      final cycle = SyncService.instance.syncNow();
      await started.future;
      api.userId = '00000000-0000-4000-8000-000000000099';
      await SupabaseService.auth.getSessionFromUrl(
        Uri.parse(
          'io.opengym.app://callback/#access_token=other&refresh_token=other&expires_in=3600&token_type=bearer&type=signup',
        ),
      );
      response.complete();
      await cycle;
      expect(HiveService.getSplitById('stale-account-split'), isNull);
    },
  );

  test(
    'a week added here moves up when another device added the same number',
    () async {
      await SyncService.instance.syncNow();
      final block = HiveService.getAllTrainingBlocksRaw().single;
      final local = await TrainingBlockRepository(
        ownerId: () => owner,
      ).appendWeek(splitId, block.id);
      await HiveService.putSessionRaw(
        WorkoutSession(
          id: 'local-draft',
          planId: planId,
          splitId: splitId,
          userId: owner,
          planName: 'Push',
          trainingWeekId: local.id,
          weekNumber: 2,
          date: stamp,
          exercises: [],
          isCompleted: false,
          startedAt: stamp,
          durationSeconds: 75,
          updatedAt: stamp,
          dirty: true,
        ),
      );
      api.tables['training_weeks']!.add({
        ...api.tables['training_weeks']!.first,
        'id': 'remote-append',
        'number': 2,
        'updated_at': stamp.toIso8601String(),
      });
      await SyncService.instance.syncNow(fullReconciliation: true);
      expect(SyncService.instance.status, SyncStatus.synced);
      expect(HiveService.getTrainingWeekById(local.id)!.number, 3);
      expect(HiveService.getTrainingWeekById('remote-append')!.number, 2);
      final draft = HiveService.getSessionById('local-draft')!;
      expect(draft.trainingWeekId, local.id);
      expect(draft.weekNumber, 3);
      expect(draft.startedAt, stamp);
      expect(draft.durationSeconds, 75);
    },
  );

  test(
    'a week the server refuses as a duplicate moves up with its workouts',
    () async {
      await SyncService.instance.syncNow();
      final block = HiveService.getAllTrainingBlocksRaw().single;
      final week = await TrainingBlockRepository(
        ownerId: () => owner,
      ).appendWeek(splitId, block.id);
      await HiveService.putSessionRaw(
        WorkoutSession(
          id: 'local-log',
          date: stamp,
          planName: 'Push',
          planId: planId,
          splitId: splitId,
          userId: owner,
          trainingWeekId: week.id,
          weekNumber: 2,
          exercises: [],
          dirty: true,
          updatedAt: stamp,
        ),
      );
      var attempts = 0;
      api.intercept = (r) async {
        if (r.method == 'POST' &&
            r.url.path.endsWith('/training_weeks') &&
            (jsonDecode(r.body) as Map)['id'] == week.id) {
          attempts++;
          if (attempts < 3) {
            api.tables['training_weeks']!.add({
              ...api.tables['training_weeks']!.first,
              'id': 'competing-$attempts',
              'number': attempts + 1,
            });
            return http.Response(
              '{"code":"23505","message":"week conflict"}',
              409,
            );
          }
        }
        return null;
      };
      await SyncService.instance.syncNow();
      expect(attempts, 3);
      expect(
        HiveService.getAllTrainingWeeksRaw()
            .firstWhere((w) => w.id == week.id)
            .number,
        4,
      );
      expect(HiveService.getSessionById('local-log')!.trainingWeekId, week.id);
      expect(HiveService.getSessionById('local-log')!.weekNumber, 4);
    },
  );

  test('a new device never moves the place a plan has reached', () async {
    await SyncService.instance.syncNow();
    final block = HiveService.getAllTrainingBlocksRaw().single;
    final second = await TrainingBlockRepository(
      ownerId: () => owner,
    ).appendWeek(splitId, block.id);
    final progress = HiveService.getAllWorkoutProgressRaw().single;
    await HiveService.putWorkoutProgressRaw(
      progress.copyWith(
        activeWeekId: second.id,
        updatedAt: DateTime.utc(2030),
        dirty: true,
      ),
    );
    await SyncService.instance.syncNow();
    expect(
      HiveService.getAllWorkoutProgressRaw().single.activeWeekId,
      progress.activeWeekId,
    );
  });

  test(
    'at the limit of five splits, a replacement uploads once the old ones are deleted',
    () async {
      for (var i = 0; i < 4; i++) {
        await HiveService.putSplitRaw(
          Split(
            id: 'old-$i',
            name: 'Old $i',
            userId: owner,
            createdAt: stamp,
            updatedAt: stamp,
            dirty: true,
          ),
        );
      }
      await SyncService.instance.syncNow();
      final old = HiveService.getSplitById(splitId)!;
      final replacement = old.copyWith(
        id: 'replacement',
        name: 'Imported',
        dirty: true,
        updatedAt: DateTime.now(),
      );
      await HiveService.putSplitRaw(replacement);
      await HiveService.setActiveSplit(owner, replacement.id);
      for (final value in HiveService.getSplits().where(
        (s) => s.id != replacement.id,
      )) {
        await HiveService.putSplitRaw(
          value.copyWith(deletedAt: DateTime.now(), dirty: true),
        );
      }
      var rejected = false;
      api.intercept = (request) async {
        if (request.method == 'POST' &&
            request.url.pathSegments.last == 'splits') {
          final row = jsonDecode(request.body) as Map;
          if (row['id'] == replacement.id &&
              api.tables['splits']!
                      .where((r) => r['deleted_at'] == null)
                      .length >=
                  5) {
            rejected = true;
            return http.Response(
              '{"code":"23514","message":"A user can have at most 5 active splits"}',
              400,
            );
          }
        }
        return null;
      };
      await SyncService.instance.syncNow();
      expect(rejected, isTrue);
      expect(HiveService.getSplitById(replacement.id)!.dirty, isFalse);
      expect(
        api.tables['splits']!.singleWhere(
          (r) => r['id'] == splitId,
        )['deleted_at'],
        isNotNull,
      );
    },
  );

  test('a split deleted elsewhere takes its blocks and weeks along', () async {
    await SyncService.instance.syncNow();
    final server = api.tables['splits']!.single;
    server['deleted_at'] = stamp.add(const Duration(days: 2)).toIso8601String();
    server['updated_at'] = stamp.add(const Duration(days: 2)).toIso8601String();
    final block = HiveService.getAllTrainingBlocksRaw().single;
    await HiveService.putTrainingBlockRaw(
      block.copyWith(updatedAt: DateTime.utc(2030), dirty: true),
    );
    await SyncService.instance.syncNow();
    expect(HiveService.blocksForSplit(splitId), isEmpty);
    expect(
      HiveService.getAllTrainingWeeksRaw()
          .where((w) => w.splitId == splitId)
          .every((w) => w.deletedAt != null),
      isTrue,
    );
  });

  test('a block renamed elsewhere keeps its name on a new device', () async {
    final localBlock = HiveService.getAllTrainingBlocksRaw().single;
    final localSplit = HiveService.getSplitById(splitId)!;
    await HiveService.putSplitRaw(
      localSplit.copyWith(
        name: 'Offline split edit',
        updatedAt: DateTime.utc(2030),
        dirty: true,
      ),
    );
    await HiveService.clearTrainingData();
    await TrainingBlockMigration().normalize(ownerId: owner);
    api.tables['splits'] = [
      {
        'id': splitId,
        'user_id': owner,
        'name': 'A',
        'created_at': stamp.toIso8601String(),
        'updated_at': stamp.toIso8601String(),
        'deleted_at': null,
        'server_seq': stamp.toIso8601String(),
      },
    ];
    api.tables['training_blocks'] = [
      {
        'id': localBlock.id,
        'user_id': owner,
        'split_id': splitId,
        'name': 'Renamed by device A',
        'position': 4,
        'created_at': stamp.toIso8601String(),
        'updated_at': stamp.add(const Duration(days: 1)).toIso8601String(),
        'deleted_at': null,
        'server_seq': stamp.toIso8601String(),
      },
    ];
    await SyncService.instance.syncNow();
    final saved = HiveService.getTrainingBlockById(localBlock.id)!;
    expect(saved.name, 'Renamed by device A');
    expect(saved.position, 4);
    expect(HiveService.getSplitById(splitId)!.name, 'Offline split edit');
  });

  List<String> writeOrder() =>
      api.requests
          .where((r) => r.method == 'POST')
          .map((r) => r.url.pathSegments.last)
          .toList();
  Future<void> expectNothingToSend() async {
    api.requests.clear();
    await SyncService.instance.syncNow(fullReconciliation: true);
    expect(writeOrder().where((w) => w != 'activate_training_schema'), isEmpty);
  }

  Iterable<http.Request> activations() => api.requests.where(
    (r) => r.url.path.endsWith('/rpc/activate_training_schema'),
  );
  Iterable<http.Request> restRequests() =>
      api.requests.where((r) => r.url.path.startsWith('/rest/'));
  Map<String, dynamic> serverBlock(String id) =>
      api.tables['training_blocks']!.singleWhere((r) => r['id'] == id);
  TrainingBlock localBlock(String id) => HiveService.getTrainingBlockById(id)!;
  final tServer = DateTime.utc(2026, 11, 16, 12);
  void serverDeletes(String blockId) {
    for (final row in [
      ...api.tables['training_blocks']!.where((r) => r['id'] == blockId),
      ...api.tables['training_weeks']!.where((r) => r['block_id'] == blockId),
    ]) {
      row['deleted_at'] = tServer.toIso8601String();
      row['updated_at'] = tServer.toIso8601String();
      row['server_seq'] = '2026-11-16T12:00:01.000Z';
    }
  }

  group('the training schema level', () {
    String? level(http.Request request) =>
        request.headers['x-opengym-training-schema'];

    test('the highest level the server takes is asked for, and every request '
        'after it carries that level', () async {
      for (final (server, asked) in [
        (3, ['5', '4', '3']),
        (4, ['5', '4']),
        (5, ['5']),
      ]) {
        api.serverSchema = server;
        api.accountSchema = null;
        SyncService.instance.forgetNegotiatedSchemas();
        api.requests.clear();
        await SyncService.instance.syncNow();
        expect(SyncService.instance.status, SyncStatus.synced);
        expect(activations().map(level), asked);
        expect(
          restRequests().skip(asked.length).map(level),
          everyElement('$server'),
        );
        expect(api.accountSchema, server);
        expect(
          SyncService.instance.blockLifecycleAvailable(owner),
          server >= 4,
        );
      }
    });

    test('an account that needs a newer app than this one still reports '
        'upgrade required, and uploads nothing', () async {
      api.serverSchema = 6;
      api.accountSchema = 6;
      await SyncService.instance.syncNow();
      expect(SyncService.instance.status, SyncStatus.upgradeRequired);
      expect(activations().map(level), ['5', '4', '3']);
      expect(
        writeOrder().where((w) => w != 'activate_training_schema'),
        isEmpty,
      );
      expect(SyncService.instance.blockLifecycleAvailable(owner), isFalse);
    });

    test('reaching 5 reads every row again once, so settings an older app on '
        'this phone dropped come back before they can be erased', () async {
      api.serverSchema = 4;
      await SyncService.instance.syncNow();
      // Another phone's settings, as an older app here left them: on the
      // server under the stamps this copy already has, behind the cursor.
      final row = api.tables['workout_plans']!.single;
      row['server_seq'] = '2025-01-01T00:00:00.000Z';
      row['data'] = {
        ...row['data'] as Map<String, dynamic>,
        'exercises': [
          {
            'name': 'Bench Press',
            'exerciseId': 'builtin:bench-press',
            'sets': 1,
            'setTargets': null,
            'note': null,
            'supersetGroup': 'A',
          },
        ],
      };
      String? group() =>
          HiveService.getPlanById(planId)!.exercises.firstOrNull?.supersetGroup;
      await SyncService.instance.syncNow();
      expect(group(), isNull, reason: 'an incremental pull passes it over');

      api.serverSchema = 5;
      // A first try that fails halfway must not use the chance up.
      api.intercept =
          (r) async =>
              r.method == 'GET' && r.url.path.endsWith('/workout_plans')
                  ? http.Response('{"message":"offline","code":"OFFLINE"}', 503)
                  : null;
      await SyncService.instance.syncNow();
      expect(SyncService.instance.status, SyncStatus.retryableError);
      api.intercept = null;
      await SyncService.instance.syncNow();
      expect(SyncService.instance.status, SyncStatus.synced);
      expect(group(), 'A');
    });

    test('losing the connection does not lower the level', () async {
      api.intercept =
          (r) async =>
              r.url.path.endsWith('/rpc/activate_training_schema')
                  ? http.Response('{"message":"offline","code":"OFFLINE"}', 503)
                  : null;
      await SyncService.instance.syncNow();
      expect(SyncService.instance.status, SyncStatus.retryableError);
      expect(activations(), hasLength(1));
    });
  });

  group('a block length changed on two devices', () {
    final c0 = DateTime.utc(2026, 3, 1);
    final c1 = DateTime.utc(2026, 4, 1);
    final c2 = DateTime.utc(2026, 5, 1);
    late TrainingBlockRepository repo;
    late TrainingBlock block;

    Future<void> migratedWithBlock({int count = 4}) async {
      api.serverSchema = 4;
      repo = TrainingBlockRepository(ownerId: () => owner);
      block = await repo.createBlock(
        splitId: splitId,
        name: 'Block',
        weekCount: count,
      );
      await HiveService.putTrainingBlockRaw(
        localBlock(block.id).copyWith(plannedWeekCountUpdatedAt: c0),
      );
      await SyncService.instance.syncNow(fullReconciliation: true);
    }

    void serverSets(
      int? count,
      DateTime? clock, {
      required DateTime updatedAt,
      String? name,
    }) {
      final row = serverBlock(block.id);
      row['planned_week_count'] = count;
      row['planned_week_count_updated_at'] = clock?.toIso8601String();
      if (name != null) row['name'] = name;
      row['updated_at'] = updatedAt.toIso8601String();
      row['server_seq'] = '2026-12-01T00:00:00.000Z';
    }

    test('a rename here keeps a length set elsewhere', () async {
      await migratedWithBlock();
      await HiveService.putTrainingBlockRaw(
        localBlock(block.id).copyWith(
          name: 'Renamed',
          updatedAt: DateTime.utc(2026, 11, 1),
          dirty: true,
        ),
      );
      serverSets(6, c1, name: 'Remote', updatedAt: DateTime.utc(2026, 10, 1));
      await SyncService.instance.syncNow(fullReconciliation: true);
      final saved = localBlock(block.id);
      expect(saved.name, 'Renamed');
      expect(saved.plannedWeekCount, 6);
      expect(saved.plannedWeekCountUpdatedAt, c1);
      expect(serverBlock(block.id)['name'], 'Renamed');
      expect(serverBlock(block.id)['planned_week_count'], 6);
      expect(saved.dirty, isFalse);
    });

    test('a rename elsewhere keeps a length set here', () async {
      await migratedWithBlock();
      await HiveService.putTrainingBlockRaw(
        localBlock(block.id).copyWith(
          plannedWeekCount: 6,
          plannedWeekCountUpdatedAt: c1,
          updatedAt: DateTime.utc(2026, 10, 1),
          dirty: true,
        ),
      );
      serverSets(4, c0, name: 'Remote', updatedAt: DateTime.utc(2026, 11, 1));
      await SyncService.instance.syncNow(fullReconciliation: true);
      final saved = localBlock(block.id);
      expect(saved.name, 'Remote');
      expect(saved.plannedWeekCount, 6);
      expect(saved.plannedWeekCountUpdatedAt, c1);
      expect(serverBlock(block.id)['planned_week_count'], 6);
      expect(saved.dirty, isFalse);
    });

    test('a tie keeps the larger count on both sides', () async {
      await migratedWithBlock();
      await HiveService.putTrainingBlockRaw(
        localBlock(block.id).copyWith(
          plannedWeekCount: 6,
          plannedWeekCountUpdatedAt: c1,
          updatedAt: DateTime.utc(2026, 11, 1),
          dirty: true,
        ),
      );
      serverSets(4, c1, updatedAt: DateTime.utc(2026, 10, 1));
      await SyncService.instance.syncNow(fullReconciliation: true);
      expect(localBlock(block.id).plannedWeekCount, 6);
      expect(serverBlock(block.id)['planned_week_count'], 6);
      expect(localBlock(block.id).dirty, isFalse);
      // The other way round: the remote holds the larger tie.
      serverSets(8, c1, updatedAt: DateTime.utc(2026, 12, 1));
      await SyncService.instance.syncNow(fullReconciliation: true);
      expect(localBlock(block.id).plannedWeekCount, 8);
    });

    test(
      'a partly uploaded block (null remote count) keeps the local value',
      () async {
        await migratedWithBlock();
        serverSets(null, null, updatedAt: DateTime.utc(2030));
        await SyncService.instance.syncNow(fullReconciliation: true);
        expect(localBlock(block.id).plannedWeekCount, 4);
        expect(serverBlock(block.id)['planned_week_count'], 4);
      },
    );

    test('a block shortened elsewhere stays long enough for the weeks it has '
        'here', () async {
      await migratedWithBlock(count: 6);
      for (var n = 2; n <= 5; n++) {
        await repo.appendWeek(splitId, block.id);
      }
      // appendWeek keeps the count at 6 (it only grows), so allocate the
      // weeks and push them first.
      await SyncService.instance.syncNow(fullReconciliation: true);
      expect(repo.weeksForBlock(splitId, block.id), hasLength(5));
      serverSets(4, c2, updatedAt: DateTime.utc(2030));
      await SyncService.instance.syncNow(fullReconciliation: true);
      final saved = localBlock(block.id);
      expect(saved.plannedWeekCount, 5);
      expect(saved.plannedWeekCountUpdatedAt, c2);
      expect(serverBlock(block.id)['planned_week_count'], 5);
      expect(saved.dirty, isFalse);
    });
  });

  group('a block deleted on another device', () {
    late TrainingBlockRepository repo;
    late TrainingBlock x;
    late TrainingWeek xWeek;

    Future<void> setUpBlocks() async {
      repo = TrainingBlockRepository(ownerId: () => owner);
      x = await repo.createBlock(splitId: splitId, name: 'X', weekCount: 4);
      await repo.createBlock(splitId: splitId, name: 'Y', weekCount: 3);
      await SyncService.instance.syncNow(fullReconciliation: true);
      xWeek = repo.weeksForBlock(splitId, x.id).single;
    }

    /// This replica, offline, moves the plan into X and logs a workout there.
    Future<void> useBlockXOffline() async {
      final progress = HiveService.getAllWorkoutProgressRaw().single;
      await HiveService.putWorkoutProgressRaw(
        progress.copyWith(
          activeWeekId: xWeek.id,
          availableWeekIds: [...?progress.availableWeekIds, xWeek.id],
          revision: 'moved-into-x',
          updatedAt: DateTime.utc(2026, 11, 10),
          dirty: true,
        ),
      );
      await HiveService.putSessionRaw(
        WorkoutSession(
          id: 'logged-in-x',
          date: DateTime.utc(2026, 11, 10),
          planName: 'Push',
          planId: planId,
          splitId: splitId,
          userId: owner,
          trainingWeekId: xWeek.id,
          weekNumber: 1,
          isCompleted: false,
          updatedAt: DateTime.utc(2026, 11, 10),
          dirty: true,
          exercises: [],
        ),
      );
    }

    test('work done offline in it is rescued into a new block', () async {
      api.serverSchema = 4;
      await setUpBlocks();
      await useBlockXOffline();
      serverDeletes(x.id);
      api.requests.clear();
      await SyncService.instance.syncNow();
      expect(SyncService.instance.status, SyncStatus.synced);

      final successor = rescuedTrainingBlockId(x.id);
      final rescued = localBlock(successor);
      expect(rescued.deletedAt, isNull);
      expect(rescued.name, 'X');
      expect(rescued.plannedWeekCount, 4);
      expect(rescued.dirty, isFalse);
      expect(localBlock(x.id).deletedAt, isNotNull);
      final week =
          HiveService.getTrainingWeekById(
            lazyTrainingWeekId(splitId, successor, 1),
          )!;
      expect(week.deletedAt, isNull);
      expect(
        HiveService.getSessionById('logged-in-x')!.trainingWeekId,
        week.id,
      );
      expect(HiveService.getSessionById('logged-in-x')!.deletedAt, isNull);
      expect(
        HiveService.getAllWorkoutProgressRaw().single.activeWeekId,
        week.id,
      );
      expect(
        HiveService.readTrainingGraph(ownerId: owner).validate,
        returnsNormally,
      );

      // The server has the successor, its week, and the relinked work.
      expect(serverBlock(successor)['deleted_at'], isNull);
      expect(serverBlock(successor)['planned_week_count'], 4);
      final session = api.tables['workout_sessions']!.singleWhere(
        (r) => r['id'] == 'logged-in-x',
      );
      expect(session['training_week_id'], week.id);
      expect(api.tables['workout_progress']!.single['active_week_id'], week.id);
      expect(serverBlock(x.id)['deleted_at'], isNotNull);

      // Nothing is left to do, and nothing else was lost.
      await expectNothingToSend();
      expect(HiveService.getSessionById('logged-in-x')!.deletedAt, isNull);
    });

    test('a delete that lands between this replica\'s pull and push is retried '
        'and then rescued', () async {
      api.serverSchema = 4;
      await setUpBlocks();
      await useBlockXOffline();
      var raced = false;
      api.intercept = (r) async {
        if (!raced &&
            r.method == 'POST' &&
            r.url.path.endsWith('/workout_progress')) {
          raced = true;
          serverDeletes(x.id);
          return http.Response(
            '{"code":"23514","message":"week is deleted"}',
            400,
          );
        }
        return null;
      };
      await SyncService.instance.syncNow();
      // The rejected progress row is set aside and tried again next sync.
      expect(SyncService.instance.status, SyncStatus.notAllSynced);
      api.intercept = null;
      await SyncService.instance.syncNow();
      expect(SyncService.instance.status, SyncStatus.synced);
      final successor = rescuedTrainingBlockId(x.id);
      expect(localBlock(successor).deletedAt, isNull);
      expect(
        HiveService.getSessionById('logged-in-x')!.trainingWeekId,
        lazyTrainingWeekId(splitId, successor, 1),
      );
      expect(
        api.tables['workout_progress']!.single['active_week_id'],
        isNot(xWeek.id),
      );
    });

    Map<String, dynamic> serverRow(String table, String id) =>
        api.tables[table]!.singleWhere((r) => r['id'] == id);

    test('a workout the server still has live in the deleted block moves to '
        'the new one', () async {
      api.serverSchema = 4;
      await setUpBlocks();
      final week2 = await repo.appendWeek(splitId, x.id);
      const id = '00000000-0000-4000-8000-0000000000a1';
      final at = DateTime.utc(2026, 11, 9);
      await HiveService.putSessionRaw(
        WorkoutSession(
          id: id,
          date: at,
          planName: 'Push',
          planId: planId,
          splitId: splitId,
          userId: owner,
          trainingWeekId: xWeek.id,
          weekNumber: 1,
          completionTransition: {
            'expectedRevision': '00000000-0000-4000-8000-0000000000e1',
            'sourceWeekId': xWeek.id,
            'nextWeekId': week2.id,
            'resultRevision': id,
            'committedAt': at.toIso8601String(),
          },
          updatedAt: at,
          dirty: true,
          exercises: [],
        ),
      );
      await SyncService.instance.syncNow();
      expect(SyncService.instance.status, SyncStatus.synced);
      final before = serverRow('workout_sessions', id)['updated_at'];
      // A restore elsewhere tombstoned the block and its weeks without
      // touching this session, which stays live on the server.
      serverDeletes(x.id);
      await SyncService.instance.syncNow();
      expect(SyncService.instance.status, SyncStatus.synced);
      final successor = rescuedTrainingBlockId(x.id);
      final to1 = lazyTrainingWeekId(splitId, successor, 1);
      final to2 = lazyTrainingWeekId(splitId, successor, 2);
      final row = serverRow('workout_sessions', id);
      expect(row['deleted_at'], isNull);
      expect(row['training_week_id'], to1);
      expect(row['updated_at'], before);
      final evidence = (row['data'] as Map)['completionTransition'] as Map;
      expect(evidence['sourceWeekId'], to1);
      expect(evidence['nextWeekId'], to2);
      expect(evidence['resultRevision'], id);
      expect(HiveService.getSessionById(id)!.dirty, isFalse);
      expect(HiveService.getSessionById(id)!.trainingWeekId, to1);
    });

    test('a workout edited elsewhere before its block was deleted keeps that '
        'edit when it is rescued', () async {
      api.serverSchema = 4;
      await setUpBlocks();
      final successor = rescuedTrainingBlockId(x.id);
      final t2 = DateTime.utc(2026, 11, 12);
      const id = '00000000-0000-4000-8000-0000000000a2';
      await HiveService.putSessionRaw(
        WorkoutSession(
          id: id,
          date: DateTime.utc(2026, 11, 10),
          planName: 'Push',
          planId: planId,
          splitId: splitId,
          userId: owner,
          trainingWeekId: xWeek.id,
          weekNumber: 1,
          isCompleted: true,
          durationSeconds: 100,
          updatedAt: DateTime.utc(2026, 11, 10),
          dirty: true,
          exercises: [],
        ),
      );
      await SyncService.instance.syncNow();
      final stored = serverRow('workout_sessions', id);
      stored['data'] = {...(stored['data'] as Map), 'durationSeconds': 777};
      stored['updated_at'] = t2.toIso8601String();
      // Behind this device's cursor, so its pull never delivers it.
      stored['server_seq'] = '2025-12-01T00:00:00.000Z';
      serverDeletes(x.id);

      await SyncService.instance.syncNow();
      await SyncService.instance.syncNow();
      final week = lazyTrainingWeekId(splitId, successor, 1);
      final server = serverRow('workout_sessions', id);
      expect(server['training_week_id'], week);
      expect((server['data'] as Map)['durationSeconds'], 777);
      expect(DateTime.parse(server['updated_at'] as String), t2);
      final local = HiveService.getSessionById(id)!;
      expect(local.durationSeconds, 777);
      expect(local.trainingWeekId, week);
      expect(local.deletedAt, isNull);
      expect(local.dirty, isFalse);
      await expectNothingToSend();
    });

    test(
      'a workout logged offline survives Clear All Data on another device',
      () async {
        api.serverSchema = 4;
        await setUpBlocks();
        await useBlockXOffline();
        // Clear All Data on another device: every row is tombstoned and a fresh
        // block takes over.
        for (final table in [
          'training_blocks',
          'training_weeks',
          'workout_plans',
          'workout_progress',
          'workout_sessions',
        ]) {
          for (final row
              in api.tables[table] ?? const <Map<String, dynamic>>[]) {
            row['deleted_at'] = tServer.toIso8601String();
            row['updated_at'] = tServer.toIso8601String();
            row['server_seq'] = '2026-11-16T12:00:01.000Z';
          }
        }
        const fresh = '00000000-0000-4000-8000-0000000000f1';
        api.tables['training_blocks']!.add({
          'id': fresh,
          'user_id': owner,
          'split_id': splitId,
          'name': 'Block 1',
          'position': 0,
          'planned_week_count': 4,
          'created_at': tServer.toIso8601String(),
          'updated_at': tServer.toIso8601String(),
          'deleted_at': null,
          'server_seq': '2026-11-16T12:00:02.000Z',
        });
        api.tables['training_weeks']!.add({
          'id': '00000000-0000-4000-8000-0000000000f2',
          'user_id': owner,
          'split_id': splitId,
          'block_id': fresh,
          'number': 1,
          'created_at': tServer.toIso8601String(),
          'updated_at': tServer.toIso8601String(),
          'deleted_at': null,
          'server_seq': '2026-11-16T12:00:02.000Z',
        });
        await SyncService.instance.syncNow();
        expect(SyncService.instance.status, SyncStatus.synced);
        final successor = rescuedTrainingBlockId(x.id);
        final week = lazyTrainingWeekId(splitId, successor, 1);
        final saved = HiveService.getSessionById('logged-in-x')!;
        expect(saved.deletedAt, isNull);
        expect(saved.trainingWeekId, week);
        expect(saved.dirty, isFalse);
        expect(
          serverRow('workout_sessions', 'logged-in-x')['deleted_at'],
          isNull,
        );
        expect(serverBlock(successor)['deleted_at'], isNull);
        expect(
          HiveService.readTrainingGraph(ownerId: owner).validate,
          returnsNormally,
        );
        await expectNothingToSend();
      },
    );

    test('Clear All Data on this device brings nothing back', () async {
      api.serverSchema = 4;
      await setUpBlocks();
      await useBlockXOffline();
      await SyncService.instance.syncNow();
      expect(SyncService.instance.status, SyncStatus.synced);
      await HiveService.softDeleteAllWorkoutData();
      await SyncService.instance.syncNow();
      expect(SyncService.instance.status, SyncStatus.synced);
      expect(
        HiveService.getAllTrainingBlocksRaw().map((b) => b.id),
        isNot(contains(rescuedTrainingBlockId(x.id))),
      );
      expect(HiveService.getSessionById('logged-in-x')!.deletedAt, isNotNull);
      expect(
        serverRow('workout_sessions', 'logged-in-x')['deleted_at'],
        isNotNull,
      );
      expect(
        api.tables['training_blocks']!.map((b) => b['id']),
        isNot(contains(rescuedTrainingBlockId(x.id))),
      );
    });
  });

  group('deleting a block through the server', () {
    late TrainingBlockRepository repo;
    late TrainingBlock x;
    late TrainingWeek xWeek;

    Future<void> setUpBlocks() async {
      api.serverSchema = 4;
      repo = TrainingBlockRepository(ownerId: () => owner);
      x = await repo.createBlock(splitId: splitId, name: 'X', weekCount: 4);
      await repo.createBlock(splitId: splitId, name: 'Y', weekCount: 3);
      await SyncService.instance.syncNow(fullReconciliation: true);
      xWeek = repo.weeksForBlock(splitId, x.id).single;
    }

    String snapshot() => jsonEncode({
      'blocks':
          HiveService.getAllTrainingBlocksRaw().map((b) => b.toJson()).toList(),
      'weeks':
          HiveService.getAllTrainingWeeksRaw().map((w) => w.toJson()).toList(),
      'dirty': [
        ...HiveService.getAllTrainingBlocksRaw().map((b) => b.dirty),
        ...HiveService.getAllTrainingWeeksRaw().map((w) => w.dirty),
      ],
    });
    Iterable<http.Request> deleteCalls() => api.requests.where(
      (r) => r.url.path.endsWith('/rpc/delete_training_block'),
    );
    Matcher refused(TrainingBlockDeletionReason reason) =>
        isA<TrainingBlockDeletionException>().having(
          (e) => e.reason,
          'reason',
          reason,
        );

    test('removes the block and its weeks here and on the server', () async {
      await setUpBlocks();
      api.requests.clear();
      await repo.deleteBlock(splitId: splitId, blockId: x.id);
      expect(jsonDecode(deleteCalls().single.body), {'target': x.id});
      expect(deleteCalls().single.headers['x-opengym-training-schema'], '4');
      final gone = localBlock(x.id);
      expect(gone.deletedAt, tServer);
      expect(gone.dirty, isFalse);
      expect(HiveService.getTrainingWeekById(xWeek.id)!.deletedAt, tServer);
      expect(HiveService.getTrainingWeekById(xWeek.id)!.dirty, isFalse);
      expect(serverBlock(x.id)['deleted_at'], isNotNull);
      expect(
        repo.blocksForSplit(splitId).map((b) => b.id),
        isNot(contains(x.id)),
      );
      expect(SyncService.instance.status, SyncStatus.synced);
      api.requests.clear();
      await SyncService.instance.syncNow();
      expect(
        writeOrder().where((w) => w != 'activate_training_schema'),
        isEmpty,
      );
    });

    test(
      'is refused when another device logged a workout in the block',
      () async {
        await setUpBlocks();
        // Another device logged into X after this one last looked: the sessions
        // table (not pulled before the RPC check) has a live row.
        api.intercept = (r) async {
          if (r.url.path.endsWith('/rpc/delete_training_block')) {
            api.tables['workout_sessions'] = [
              {
                'id': 'elsewhere',
                'user_id': owner,
                'training_week_id': xWeek.id,
                'deleted_at': null,
              },
            ];
          }
          return null;
        };
        final before = snapshot();
        await expectLater(
          repo.deleteBlock(splitId: splitId, blockId: x.id),
          throwsA(refused(TrainingBlockDeletionReason.inUse)),
        );
        expect(snapshot(), before);
        expect(serverBlock(x.id)['deleted_at'], isNull);
      },
    );

    test('every refusal says why and leaves local data untouched', () async {
      await setUpBlocks();
      final before = snapshot();
      for (final (status, detail, reason) in [
        (409, 'last_block', TrainingBlockDeletionReason.lastBlock),
        (409, 'split_deleted', TrainingBlockDeletionReason.splitDeleted),
        (409, 'something_new', TrainingBlockDeletionReason.inUse),
        (426, null, TrainingBlockDeletionReason.updateRequired),
      ]) {
        api.intercept =
            (r) async =>
                r.url.path.endsWith('/rpc/delete_training_block')
                    ? api.failure(status, 'PT$status', 'refused', detail)
                    : null;
        await expectLater(
          repo.deleteBlock(splitId: splitId, blockId: x.id),
          throwsA(refused(reason)),
        );
        expect(snapshot(), before);
      }
    });

    test('a delete call that never answers fails and leaves local data alone, '
        'and a later sync brings the deletion if the server made it', () async {
      final (timeout, delay) = (
        SyncService.blockDeleteTimeout,
        SyncService.syncDelay,
      );
      addTearDown(() {
        SyncService.blockDeleteTimeout = timeout;
        SyncService.syncDelay = delay;
      });
      SyncService.syncDelay = const Duration(minutes: 5);
      await setUpBlocks();
      SyncService.blockDeleteTimeout = const Duration(milliseconds: 200);
      api.intercept =
          (r) =>
              r.url.path.endsWith('/rpc/delete_training_block')
                  ? Completer<http.Response?>().future
                  : Future.value();
      final before = snapshot();
      await expectLater(
        repo.deleteBlock(splitId: splitId, blockId: x.id),
        throwsA(isA<TimeoutException>()),
      );
      expect(snapshot(), before);
      // Other changes are not held up.
      await SyncService.instance.runExclusiveLocalMutation(() async {});
      api.intercept = null;
      serverDeletes(x.id);
      await SyncService.instance.syncNow(fullReconciliation: true);
      expect(SyncService.instance.status, SyncStatus.synced);
      expect(localBlock(x.id).deletedAt, tServer);
      expect(localBlock(x.id).dirty, isFalse);
    });
  });
}
