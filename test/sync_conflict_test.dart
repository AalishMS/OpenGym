import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/repositories/training_block_repository.dart';
import 'package:gymapp/services/backup_service.dart';
import 'package:gymapp/services/block_program.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/supabase_service.dart';
import 'package:gymapp/services/sync_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/services/training_block_restore.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/replica_api.dart';

/// One write in a [ConflictCase]. Times are minutes on the server's clock
/// from the first sync.
class ConflictWrite {
  ConflictWrite.fromJson(Map<String, dynamic> json)
    : madeAt = Duration(minutes: json['madeAt'] as int),
      arrivesAt = Duration(
        minutes: (json['arrivesAt'] ?? json['madeAt']) as int,
      ),
      clockSkew = Duration(minutes: json['clockSkew'] as int? ?? 0),
      olderApp = switch (json['app'] ?? 'current') {
        'current' => false,
        'older' => true,
        final app => throw FormatException('Unknown app $app.'),
      },
      deletes = json['deletes'] as bool? ?? false;

  final Duration madeAt;
  final Duration arrivesAt;

  /// How far the writer's clock is off. A current app corrects it on the
  /// server's clock before stamping; an older app stamps with it.
  final Duration clockSkew;
  final bool olderApp;
  final bool deletes;

  /// The edit time the write sends.
  Duration get stamp => olderApp ? madeAt + clockSkew : madeAt;
}

/// One conflict over the plan row, from `supabase/tests/conflict_cases.json`,
/// which the server suite (`test_sync_conflicts.py`) runs as well. [first]
/// is stored on the server when [second] arrives. A [second] from a current
/// app is this device's edit; one from an older app is another device's
/// upload, which this device then pulls.
class ConflictCase {
  ConflictCase.fromJson(Map<String, dynamic> json)
    : name = json['name'] as String,
      first = ConflictWrite.fromJson(
        Map<String, dynamic>.from(json['first'] as Map),
      ),
      second = ConflictWrite.fromJson(
        Map<String, dynamic>.from(json['second'] as Map),
      ),
      winner = json['winner'] as String;

  final String name;
  final ConflictWrite first;
  final ConflictWrite second;

  /// 'first' or 'second': whose version both the server and this device end
  /// up with.
  final String winner;

  ConflictWrite get winning => winner == 'first' ? first : second;
}

final conflicts = [
  for (final dynamic c
      in (jsonDecode(
                File('supabase/tests/conflict_cases.json').readAsStringSync(),
              )
              as Map)['cases']
          as List)
    ConflictCase.fromJson(Map<String, dynamic>.from(c as Map)),
];

const _minute = Duration(minutes: 1);
const _hour = Duration(hours: 1);

void main() {
  final storage = HiveTestHarness();
  late ReplicaApi api;
  final firstSync = DateTime.utc(2026, 11, 20, 9);
  late DateTime serverClock;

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
    serverClock = firstSync;
    api =
        ReplicaApi()
          ..serverSchema = 4
          ..judgesEditTimes = true
          ..serverNow = (() => serverClock);
    SyncClock.reset();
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
  });
  tearDown(() async {
    api.intercept = null;
    SyncClock.reset();
    await SupabaseService.signOut();
    await storage.close();
  });

  Map<String, dynamic> serverRow(String table, String id) =>
      api.tables[table]!.singleWhere((r) => r['id'] == id);

  /// Writes [row] as another device's upload, accepted at [at]. With
  /// [newLength] the block's length was part of that edit.
  void remoteWrite(
    String table,
    Map<String, dynamic> row,
    DateTime at, {
    bool newLength = false,
  }) {
    final saved = serverClock;
    serverClock = at;
    final rows = api.tables.putIfAbsent(table, () => []);
    rows.removeWhere((r) => r['id'] == row['id']);
    final seq = api.nextSequence();
    rows.add({
      ...{
        for (final e in row.entries)
          if (e.key != 'accepted_at' &&
              e.key != 'planned_week_count_accepted_at')
            e.key: e.value,
      },
      'server_seq': seq,
      'accepted_at': seq,
      if (newLength) 'planned_week_count_accepted_at': seq,
    });
    serverClock = saved;
  }

  /// Another device's upload of [row] at [at], through the replica's own
  /// rules (last-write-wins, acceptance times, no-op writes).
  Future<void> otherDeviceUploads(
    String table,
    Map<String, dynamic> row,
    DateTime at,
  ) async {
    final saved = serverClock;
    serverClock = at;
    final request =
        http.Request(
            'POST',
            Uri.parse('https://example.supabase.co/rest/v1/$table?select=*'),
          )
          ..headers['x-opengym-training-schema'] = '4'
          ..headers['Prefer'] = 'resolution=merge-duplicates'
          ..body = jsonEncode({
            for (final e in row.entries)
              if (e.key != 'server_seq' &&
                  e.key != 'accepted_at' &&
                  e.key != 'planned_week_count_accepted_at')
                e.key: e.value,
          });
    final response = await api.handle(request);
    serverClock = saved;
    expect(response.statusCode, lessThan(300), reason: response.body);
  }

  Iterable<http.Request> posts(String table) => api.requests.where(
    (r) => r.method == 'POST' && r.url.path.endsWith('/$table'),
  );

  group('conflicts follow when each edit was made', () {
    for (final c in conflicts) {
      test(c.name, () async {
        final second = c.second;
        final here = !second.olderApp;
        SyncClock.deviceNow =
            () => serverClock.add(here ? second.clockSkew : Duration.zero);
        await SyncService.instance.syncNow();
        expect(SyncService.instance.status, SyncStatus.synced);

        if (here) {
          serverClock = firstSync.add(second.madeAt);
          final plan = HiveService.getPlanById(planId)!;
          if (second.deletes) {
            await HiveService.softDeletePlan(planId);
          } else {
            await HiveService.upsertPlan(plan.copyWith(name: 'Second'));
          }
        }

        final synced = Map<String, dynamic>.from(
          serverRow('workout_plans', planId),
        );
        Map<String, dynamic> version(String name, ConflictWrite write) {
          final claim = firstSync.add(write.stamp).toIso8601String();
          return {
            ...synced,
            'name': name,
            'data': {...synced['data'] as Map, 'name': name},
            'updated_at': claim,
            'deleted_at': write.deletes ? claim : null,
          };
        }

        remoteWrite(
          'workout_plans',
          version('First', c.first),
          firstSync.add(c.first.arrivesAt),
        );
        if (here) {
          serverClock = firstSync.add(second.arrivesAt);
        } else {
          await otherDeviceUploads(
            'workout_plans',
            version('Second', second),
            firstSync.add(second.arrivesAt),
          );
          serverClock = firstSync.add(second.arrivesAt + _minute);
        }
        await SyncService.instance.syncNow();
        await SyncService.instance.syncNow();

        final stored = serverRow('workout_plans', planId);
        final local = HiveService.getPlanById(planId)!;
        if (c.winning.deletes) {
          expect(stored['deleted_at'], isNotNull);
          expect(local.deletedAt, isNotNull);
        } else {
          final expected = c.winner == 'first' ? 'First' : 'Second';
          expect(stored['name'], expected);
          expect(stored['deleted_at'], isNull);
          expect(local.name, expected);
          expect(local.deletedAt, isNull);
          expect(local.dirty, isFalse);
        }
        expect(SyncService.instance.status, SyncStatus.synced);
      });
    }
  });

  group('the sync clock', () {
    test(
      'edits are stamped on the server clock once it was measured',
      () async {
        SyncClock.deviceNow = () => serverClock.add(_hour);
        await SyncService.instance.syncNow();
        expect(SyncClock.offset, -_hour);
        expect(
          (await SharedPreferences.getInstance()).getInt(
            'sync_clock_offset_ms',
          ),
          -_hour.inMilliseconds,
        );
        serverClock = firstSync.add(_minute);
        await HiveService.upsertPlan(
          HiveService.getPlanById(planId)!.copyWith(name: 'Stamped'),
        );
        expect(
          HiveService.getPlanById(planId)!.updatedAt!.toUtc(),
          firstSync.add(_minute),
        );
      },
    );

    test('stamps never step back by a little', () async {
      var device = firstSync;
      SyncClock.deviceNow = () => device;
      final first = SyncClock.now();
      device = firstSync.subtract(const Duration(seconds: 3));
      expect(SyncClock.now().isAfter(first), isTrue);
      // A large step back is a clock being fixed, and is followed.
      device = firstSync.subtract(_hour);
      expect(SyncClock.now(), firstSync.subtract(_hour));
    });
  });

  test('a row uploaded late with an older stamp is still pulled', () async {
    await SyncService.instance.syncNow();
    serverClock = firstSync.add(_minute);
    // Another device uploads a plan it edited offline a week ago, after this
    // device's cursor has passed everything that existed.
    const late = '00000000-0000-4000-8000-0000000000aa';
    final old = firstSync.subtract(const Duration(days: 7));
    remoteWrite('workout_plans', {
      'id': late,
      'user_id': owner,
      'split_id': splitId,
      'name': 'Late',
      'plan_color': null,
      'data':
          WorkoutPlan(
            id: late,
            name: 'Late',
            splitId: splitId,
            exercises: [],
          ).toJson(),
      'updated_at': old.toIso8601String(),
      'deleted_at': null,
    }, serverClock);
    await SyncService.instance.syncNow();
    expect(HiveService.getPlanById(late)?.name, 'Late');
  });

  test('a split the server refuses holds back only its own rows', () async {
    await SyncService.instance.syncNow();
    const second = '00000000-0000-4000-8000-0000000000cc';
    await HiveService.putSplitRaw(
      Split(
        id: second,
        name: 'B',
        userId: owner,
        createdAt: firstSync,
        updatedAt: firstSync,
        dirty: true,
      ),
    );
    await TrainingBlockMigration().normalize(ownerId: owner);
    await HiveService.upsertPlan(
      HiveService.getPlanById(planId)!.copyWith(name: 'Still synced'),
    );
    api.intercept =
        (r) async =>
            r.method == 'POST' &&
                    r.url.path.endsWith('/splits') &&
                    r.body.contains(second)
                ? api.checkViolation('Split rejected')
                : null;
    api.requests.clear();
    await SyncService.instance.syncNow();
    expect(serverRow('workout_plans', planId)['name'], 'Still synced');
    expect(
      posts(
        'training_blocks',
      ).where((r) => (jsonDecode(r.body) as Map)['split_id'] == second),
      isEmpty,
    );
    expect(
      SyncService.instance.rejectedRows.keys,
      containsAll(['splits/$second']),
    );
    expect(
      HiveService.getAllTrainingBlocksRaw()
          .where((b) => b.splitId == second)
          .every((b) => b.dirty == true),
      isTrue,
    );
    expect(SyncService.instance.status, SyncStatus.notAllSynced);
  });

  group('fields cleared here', () {
    test(
      'a workout without a lineup sends null, which clears the old one',
      () async {
        final week = HiveService.getAllTrainingWeeksRaw().single;
        await HiveService.putSessionRaw(
          WorkoutSession(
            id: 'lineup',
            date: stamp,
            planName: 'Push',
            planId: planId,
            splitId: splitId,
            userId: owner,
            trainingWeekId: week.id,
            weekNumber: week.number,
            updatedAt: stamp,
            dirty: true,
            exercises: [],
          ),
        );
        await SyncService.instance.syncNow();
        final sent = jsonDecode(posts('workout_sessions').single.body) as Map;
        expect((sent['data'] as Map).containsKey('planExerciseIds'), isTrue);
        expect((sent['data'] as Map)['planExerciseIds'], isNull);
      },
    );

    test('a plan\'s last block program, once removed, stays removed', () async {
      final block = HiveService.getAllTrainingBlocksRaw().single;
      Future<void> save(BlockProgram program) => HiveService.upsertPlan(
        BlockProgram.store(HiveService.getPlanById(planId)!, block.id, program),
      );
      await save(BlockProgram(weeks: const [WeekProgram(focus: 'Build')]));
      await SyncService.instance.syncNow();
      Object? stored() =>
          (serverRow('workout_plans', planId)['data'] as Map)['blockPrograms'];
      expect(stored(), isNotNull);

      serverClock = firstSync.add(_minute);
      await save(BlockProgram.empty);
      await SyncService.instance.syncNow();
      expect(stored(), isNull);
      final plan = HiveService.getPlanById(planId)!;
      expect(plan.blockPrograms, isNull);
      expect(plan.dirty, isFalse);
    });
  });

  group('actions that replace data everywhere', () {
    const serverOnly = '00000000-0000-4000-8000-0000000000dd';

    Map<String, dynamic> planRow(String id, String name, DateTime at) => {
      'id': id,
      'user_id': owner,
      'split_id': splitId,
      'name': name,
      'plan_color': null,
      'data':
          WorkoutPlan(
            id: id,
            name: name,
            splitId: splitId,
            exercises: [],
          ).toJson(),
      'updated_at': at.toIso8601String(),
      'deleted_at': null,
    };

    test('clearing a split also clears rows only the server had', () async {
      await SyncService.instance.syncNow();
      serverClock = firstSync.add(_minute);
      remoteWrite(
        'workout_plans',
        planRow(serverOnly, 'Other device', serverClock),
        serverClock,
      );
      serverClock = firstSync.add(_minute * 2);
      await HiveService.softDeleteWorkoutDataForSplit(splitId);
      await SyncService.instance.syncNow();
      expect(serverRow('workout_plans', serverOnly)['deleted_at'], isNotNull);
      expect(serverRow('workout_plans', planId)['deleted_at'], isNotNull);
      expect(HiveService.getPlans(splitId: splitId), isEmpty);
    });

    test('clearing without the server changes nothing and says so', () async {
      await SyncService.instance.syncNow();
      api.intercept =
          (r) async =>
              r.url.path.startsWith('/rest/')
                  ? http.Response('{"message":"offline"}', 503)
                  : null;
      await expectLater(
        HiveService.softDeleteWorkoutDataForSplit(splitId),
        throwsA(isA<SyncRequiredException>()),
      );
      expect(HiveService.getPlanById(planId)!.deletedAt, isNull);
    });

    test('a restore brings back a plan another device deleted', () async {
      await SyncService.instance.syncNow();
      final backup = BackupService.exportData(
        sourceAccountId: owner,
        splits: HiveService.getAllSplitsRaw(),
        activeSplitId: splitId,
        plans: HiveService.getAllPlansRaw(),
        sessions: HiveService.getAllSessionsRaw(),
        blocks: HiveService.getAllTrainingBlocksRaw(),
        weeks: HiveService.getAllTrainingWeeksRaw(),
        progress: HiveService.getAllWorkoutProgressRaw(),
        settings: const {'themeMode': 0},
      );
      // Another device deletes the plan; this one has not pulled that yet.
      serverClock = firstSync.add(_minute);
      final stored = serverRow('workout_plans', planId);
      remoteWrite('workout_plans', {
        ...stored,
        'updated_at': serverClock.toIso8601String(),
        'deleted_at': serverClock.toIso8601String(),
      }, serverClock);
      serverClock = firstSync.add(_minute * 2);
      final imported = BackupService.importData(
        backup.jsonString,
        userId: owner,
      );
      expect(imported.success, isTrue, reason: imported.errorMessage);
      await HiveService.replaceAllWorkoutData(
        userId: owner,
        splits: imported.splits!,
        activeSplitId: imported.activeSplitId!,
        plans: imported.plans!,
        sessions: imported.sessions!,
        blocks: imported.blocks!,
        weeks: imported.weeks!,
        progress: imported.progress!,
        operationId: imported.operationId,
        settings: imported.settings!,
      );
      await SyncService.instance.syncNow();
      await SyncService.instance.syncNow();
      // Under a new identity: the server keeps the deleted one deleted.
      final live = HiveService.getPlans();
      expect(live.map((p) => p.name), ['Push']);
      expect(live.single.id, isNot(planId));
      expect(
        api.tables['workout_plans']!.where(
          (r) => r['name'] == 'Push' && r['deleted_at'] == null,
        ),
        hasLength(1),
      );
      expect(SyncService.instance.status, SyncStatus.synced);
    });
  });

  group('a block length', () {
    late String blockId;
    final repo = TrainingBlockRepository(ownerId: () => owner);
    Map<String, dynamic> block() => serverRow('training_blocks', blockId);

    Future<void> synced() async {
      SyncClock.deviceNow = () => serverClock;
      await SyncService.instance.syncNow();
      expect(SyncService.instance.status, SyncStatus.synced);
      blockId = HiveService.getAllTrainingBlocksRaw().single.id;
    }

    /// Another device sets the length to [count] at [at], on a correct clock.
    void lengthElsewhere(int count, DateTime at) => remoteWrite(
      'training_blocks',
      {
        ...block(),
        'planned_week_count': count,
        'planned_week_count_updated_at': at.toIso8601String(),
        'updated_at': at.toIso8601String(),
      },
      at,
      newLength: true,
    );

    /// The block as 1.0.27 on a phone a day fast leaves it: 8 weeks, its clock
    /// a day ahead, uploaded and marked synced. This app has no record of it.
    Future<void> staleFutureLength() async {
      final fast = firstSync.add(const Duration(days: 1));
      serverClock = firstSync.add(_minute);
      remoteWrite(
        'training_blocks',
        {
          ...block(),
          'planned_week_count': 8,
          'planned_week_count_updated_at': fast.toIso8601String(),
          'updated_at': fast.toIso8601String(),
        },
        serverClock,
        newLength: true,
      );
      await HiveService.putTrainingBlockRaw(
        HiveService.getTrainingBlockById(blockId)!.copyWith(
          plannedWeekCount: 8,
          plannedWeekCountUpdatedAt: fast,
          updatedAt: fast,
          dirty: false,
        ),
      );
      await (await SharedPreferences.getInstance()).remove(
        'sync_block_lengths_$owner',
      );
      SyncService.instance.forgetNegotiatedSchemas();
    }

    test('a length stamped in the future by a fast phone does not beat a '
        'later one', () async {
      await synced();
      await staleFutureLength();
      lengthElsewhere(4, firstSync.add(_hour * 2));
      serverClock = firstSync.add(_hour * 3);
      api.requests.clear();
      await SyncService.instance.syncNow();
      expect(block()['planned_week_count'], 4);
      final local = HiveService.getTrainingBlockById(blockId)!;
      expect(local.plannedWeekCount, 4);
      expect(local.plannedWeekCountUpdatedAt, firstSync.add(_hour * 2));
      expect(local.dirty, isFalse);
      expect(posts('training_blocks'), isEmpty);
      expect(SyncService.instance.status, SyncStatus.synced);
    });

    test('a length changed here after one elsewhere wins', () async {
      await synced();
      lengthElsewhere(3, firstSync.add(_minute * 30));
      serverClock = firstSync.add(_hour);
      await repo.updateBlock(
        splitId: splitId,
        blockId: blockId,
        name: HiveService.getTrainingBlockById(blockId)!.name,
        weekCount: 6,
      );
      serverClock = firstSync.add(_hour * 2);
      await SyncService.instance.syncNow();
      expect(block()['planned_week_count'], 6);
      expect(HiveService.getTrainingBlockById(blockId)!.plannedWeekCount, 6);
      expect(HiveService.getTrainingBlockById(blockId)!.dirty, isFalse);
    });

    test('a length changed here before one elsewhere loses', () async {
      await synced();
      serverClock = firstSync.add(_hour);
      await repo.updateBlock(
        splitId: splitId,
        blockId: blockId,
        name: HiveService.getTrainingBlockById(blockId)!.name,
        weekCount: 6,
      );
      lengthElsewhere(3, firstSync.add(_hour + _minute * 30));
      serverClock = firstSync.add(_hour * 2);
      await SyncService.instance.syncNow();
      await SyncService.instance.syncNow();
      expect(block()['planned_week_count'], 3);
      expect(HiveService.getTrainingBlockById(blockId)!.plannedWeekCount, 3);
      expect(SyncService.instance.status, SyncStatus.synced);
    });
  });

  group('rows from the server this device cannot apply', () {
    Map<String, dynamic> session(String id, {String? weekId, bool? deleted}) {
      final week = HiveService.getAllTrainingWeeksRaw().first;
      final value = WorkoutSession(
        id: id,
        date: firstSync,
        planName: 'Push',
        planId: planId,
        splitId: splitId,
        userId: owner,
        trainingWeekId: weekId ?? week.id,
        weekNumber: week.number,
        exercises: [],
      );
      return {
        'id': id,
        'user_id': owner,
        'split_id': splitId,
        'plan_id': planId,
        'training_week_id': value.trainingWeekId,
        'plan_name': 'Push',
        'week_number': week.number,
        'date': firstSync.toIso8601String(),
        'data': value.toJson(),
        'updated_at': serverClock.toIso8601String(),
        'deleted_at': deleted == true ? serverClock.toIso8601String() : null,
      };
    }

    test('a row that cannot be applied is held and retried while the rest '
        'sync', () async {
      await SyncService.instance.syncNow();
      serverClock = firstSync.add(_minute);
      // The server's copy of the plan cannot be applied here (its data names
      // another split than its row), but this device's copy is fine, and a
      // pending workout under it must still upload.
      final plan = serverRow('workout_plans', planId);
      remoteWrite('workout_plans', {
        ...plan,
        'data': {
          ...plan['data'] as Map,
          'splitId': '00000000-0000-4000-8000-0000000000ee',
        },
        'updated_at': serverClock.toIso8601String(),
      }, serverClock);
      remoteWrite(
        'workout_sessions',
        session('held', weekId: 'gone'),
        serverClock,
      );
      serverClock = firstSync.add(_minute * 2);
      remoteWrite('workout_sessions', session('applies'), serverClock);
      final week = HiveService.getAllTrainingWeeksRaw().single;
      await HiveService.putSessionRaw(
        WorkoutSession(
          id: 'mine',
          date: firstSync,
          planName: 'Push',
          planId: planId,
          splitId: splitId,
          userId: owner,
          trainingWeekId: week.id,
          weekNumber: week.number,
          updatedAt: serverClock,
          dirty: true,
          exercises: [],
        ),
      );
      serverClock = firstSync.add(_minute * 3);
      await SyncService.instance.syncNow();
      expect(serverRow('workout_sessions', 'mine')['deleted_at'], isNull);
      expect(HiveService.getSessionById('mine')!.dirty, isFalse);
      expect(HiveService.getSessionById('applies'), isNotNull);
      final prefs = await SharedPreferences.getInstance();
      expect(
        prefs.getString('sessions_last_pulled'),
        serverRow('workout_sessions', 'mine')['server_seq'],
      );
      expect(
        SyncService.instance.rejectedRows.keys,
        containsAll(['workout_sessions/held', 'workout_plans/$planId']),
      );
      expect(SyncService.instance.rejectedCount, 2);
      expect(SyncService.instance.status, SyncStatus.notAllSynced);

      // Both are fixed on the server without a newer server_seq.
      (serverRow('workout_plans', planId)['data'] as Map)['splitId'] = splitId;
      final fixed = session('held');
      serverRow('workout_sessions', 'held')
        ..['training_week_id'] = fixed['training_week_id']
        ..['data'] = fixed['data'];
      api.requests.clear();
      await SyncService.instance.syncNow();
      expect(HiveService.getSessionById('held'), isNotNull);
      expect(SyncService.instance.rejectedRows, isEmpty);
      expect(SyncService.instance.status, SyncStatus.synced);
      expect(
        api.requests.any(
          (r) => (r.url.queryParameters['id'] ?? '').startsWith('in.'),
        ),
        isTrue,
      );
    });

    test('restore and clear wait until they apply', () async {
      await SyncService.instance.syncNow();
      serverClock = firstSync.add(_minute);
      // Another device's deletion of a workout that cannot be applied here.
      remoteWrite(
        'workout_sessions',
        session('deleted-elsewhere', weekId: 'gone', deleted: true),
        serverClock,
      );
      final waits = throwsA(
        isA<SyncRequiredException>().having(
          (e) => e.reason,
          'reason',
          SyncRequiredReason.unappliedServerRows,
        ),
      );
      await expectLater(
        HiveService.softDeleteWorkoutDataForSplit(splitId),
        waits,
      );
      expect(HiveService.getPlanById(planId)!.deletedAt, isNull);
      await expectLater(
        HiveService.replaceAllWorkoutData(
          userId: owner,
          splits: HiveService.getAllSplitsRaw(),
          activeSplitId: splitId,
          plans: HiveService.getAllPlansRaw(),
          sessions: HiveService.getAllSessionsRaw(),
          blocks: HiveService.getAllTrainingBlocksRaw(),
          weeks: HiveService.getAllTrainingWeeksRaw(),
          progress: HiveService.getAllWorkoutProgressRaw(),
        ),
        waits,
      );
    });
  });

  test('a sync that cannot read the server clock stops', () async {
    await SyncService.instance.syncNow();
    expect(SyncService.instance.serverJudgesEditTimes, isTrue);
    api.intercept =
        (r) async =>
            r.url.path.endsWith('/rpc/sync_clock')
                ? http.Response('{"message":"unavailable"}', 503)
                : null;
    await SyncService.instance.syncNow();
    expect(SyncService.instance.status, SyncStatus.retryableError);
    expect(SyncService.instance.serverJudgesEditTimes, isTrue);
  });

  test('a restored row is stamped a little after now, even over a stored row '
      'stamped years ahead', () async {
    SyncClock.deviceNow = () => serverClock;
    await SyncService.instance.syncNow();
    await HiveService.putSplitRaw(
      HiveService.getSplitById(
        splitId,
      )!.copyWith(updatedAt: DateTime.utc(2030)),
    );
    final restored = TrainingBlockRestore.stampAfter(
      HiveService.readTrainingGraph(ownerId: owner),
    );
    expect(restored.isAfter(serverClock.add(SyncClock.tolerance)), isFalse);
  });

  test('a length changed while the block\'s first upload is in flight is '
      'kept', () async {
    SyncClock.deviceNow = () => serverClock;
    await SyncService.instance.syncNow();
    serverClock = firstSync.add(_minute * 10);
    final repo = TrainingBlockRepository(ownerId: () => owner);
    final block = await repo.createBlock(
      splitId: splitId,
      name: 'New',
      weekCount: 4,
    );
    var edited = false;
    api.intercept = (r) async {
      if (!edited &&
          r.method == 'POST' &&
          r.url.path.endsWith('/training_blocks') &&
          r.body.contains(block.id)) {
        edited = true;
        // The user sets six weeks while the four-week upload is on its way.
        serverClock = firstSync.add(_minute * 20);
        await HiveService.putTrainingBlockRaw(
          HiveService.getTrainingBlockById(block.id)!.copyWith(
            plannedWeekCount: 6,
            plannedWeekCountUpdatedAt: SyncClock.now(),
            updatedAt: SyncClock.now(),
            dirty: true,
          ),
        );
      }
      return null;
    };
    await SyncService.instance.syncNow();
    expect(edited, isTrue);
    expect(HiveService.getTrainingBlockById(block.id)!.plannedWeekCount, 6);
    serverClock = firstSync.add(_minute * 30);
    await SyncService.instance.syncNow();
    expect(serverRow('training_blocks', block.id)['planned_week_count'], 6);
    expect(HiveService.getTrainingBlockById(block.id)!.plannedWeekCount, 6);
    expect(HiveService.getTrainingBlockById(block.id)!.dirty, isFalse);
  });
}
