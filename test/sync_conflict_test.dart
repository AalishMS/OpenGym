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
    SyncService.heldRetryBatch = 100;
    api.intercept = null;
    SyncClock.reset();
    await SupabaseService.signOut();
    await storage.close();
  });

  Map<String, dynamic> serverRow(String table, String id) =>
      api.tables[table]!.singleWhere((r) => r['id'] == id);

  /// Writes [row] as another device's upload, accepted at [at]. With
  /// [newLength] the block's length was part of that edit. With
  /// [beforeMigration] the row looks as it would if stored before
  /// 20261203130000: no acceptance times, only `server_seq`.
  void remoteWrite(
    String table,
    Map<String, dynamic> row,
    DateTime at, {
    bool newLength = false,
    bool beforeMigration = false,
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
      if (!beforeMigration) 'accepted_at': seq,
      if (!beforeMigration && newLength) 'planned_week_count_accepted_at': seq,
    });
    serverClock = saved;
  }

  /// Another device's upload of [row] at [at], through the replica's own
  /// rules (last-write-wins, acceptance times, no-op writes).
  Future<Map<String, dynamic>> otherDeviceUploads(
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
    return Map<String, dynamic>.from(
      (jsonDecode(response.body) as List).single as Map,
    );
  }

  Iterable<http.Request> posts(String table) => api.requests.where(
    (r) => r.method == 'POST' && r.url.path.endsWith('/$table'),
  );

  group('conflicts follow when each edit was made', () {
    test('the shared cases are a timeline both suites can run', () {
      expect(conflicts, isNotEmpty);
      expect(conflicts.map((c) => c.name).toSet(), hasLength(conflicts.length));
      for (final c in conflicts) {
        expect(c.winner, anyOf('first', 'second'), reason: c.name);
        expect(c.first.arrivesAt, lessThan(c.second.arrivesAt), reason: c.name);
        for (final write in [c.first, c.second]) {
          expect(write.madeAt, greaterThan(Duration.zero), reason: c.name);
          expect(write.arrivesAt, greaterThanOrEqualTo(write.madeAt));
        }
        // A tombstone always wins, so a case with one names it.
        if (c.first.deletes || c.second.deletes) {
          expect(c.winning.deletes, isTrue, reason: c.name);
        }
      }
    });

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

    test(
      'a measurement within the tolerance leaves the offset alone',
      () async {
        SyncClock.deviceNow = () => serverClock.add(const Duration(seconds: 1));
        await SyncService.instance.syncNow();
        expect(SyncClock.offset, Duration.zero);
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

    test('against a server without the clock nothing is corrected and sync '
        'still completes', () async {
      api.judgesEditTimes = false;
      SyncClock.deviceNow = () => serverClock.add(_hour);
      await SyncService.instance.syncNow();
      expect(SyncService.instance.status, SyncStatus.synced);
      expect(SyncClock.offset, Duration.zero);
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
    api.requests.clear();
    await SyncService.instance.syncNow();
    expect(HiveService.getPlanById(late)?.name, 'Late');
    expect(
      api.requests.any(
        (r) =>
            r.method == 'GET' &&
            r.url.path.endsWith('/workout_plans') &&
            (r.url.queryParameters['server_seq'] ?? '').startsWith('gte.'),
      ),
      isTrue,
    );
  });

  group('one bad row', () {
    test('a row the server rejects is set aside and the rest upload', () async {
      await SyncService.instance.syncNow();
      const other = '00000000-0000-4000-8000-0000000000bb';
      await HiveService.upsertPlan(
        HiveService.getPlanById(planId)!.copyWith(name: 'Rejected'),
      );
      await HiveService.upsertPlan(
        WorkoutPlan(
          id: other,
          name: 'Accepted',
          splitId: splitId,
          userId: owner,
          exercises: [],
        ),
      );
      api.intercept =
          (r) async =>
              r.method == 'POST' &&
                      r.url.path.endsWith('/workout_plans') &&
                      r.body.contains('Rejected')
                  ? api.checkViolation('Invalid plan')
                  : null;
      await SyncService.instance.syncNow();
      expect(serverRow('workout_plans', other)['name'], 'Accepted');
      expect(HiveService.getPlanById(other)!.dirty, isFalse);
      expect(HiveService.getPlanById(planId)!.dirty, isTrue);
      expect(SyncService.instance.status, SyncStatus.notAllSynced);
      expect(
        SyncService.instance.rejectedRows['workout_plans/$planId'],
        contains('Invalid plan'),
      );

      // Every sync tries it again; once accepted the status clears.
      api.intercept = null;
      await SyncService.instance.syncNow();
      expect(serverRow('workout_plans', planId)['name'], 'Rejected');
      expect(SyncService.instance.status, SyncStatus.synced);
      expect(SyncService.instance.rejectedRows, isEmpty);
    });

    test('a set-aside split holds back only its own rows', () async {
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

    test('a failure that is not about one row still stops the sync', () async {
      await SyncService.instance.syncNow();
      await HiveService.upsertPlan(
        HiveService.getPlanById(planId)!.copyWith(name: 'Offline'),
      );
      api.intercept =
          (r) async =>
              r.method == 'POST' && r.url.path.endsWith('/workout_plans')
                  ? http.Response('{"message":"unavailable"}', 503)
                  : null;
      await SyncService.instance.syncNow();
      expect(SyncService.instance.status, SyncStatus.retryableError);
      expect(SyncService.instance.rejectedRows, isEmpty);
    });

    test('row-level codes are the data and constraint classes', () {
      bool rowLevel(String code) => SyncService.rejectsOnlyThisRow(
        PostgrestException(message: 'x', code: code),
      );
      expect(
        ['23514', '23503', '23505', '22P02', 'P0001', '42501'].every(rowLevel),
        isTrue,
      );
      expect(['PT426', 'PGRST301', '57014', '08006'].any(rowLevel), isFalse);
    });
  });

  group('fields a newer app writes', () {
    test('this app always sends the lineup, so null can clear it', () async {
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
    });

    test('a plan\'s last block program, once removed, stays removed', () async {
      final block = HiveService.getAllTrainingBlocksRaw().single;
      Future<void> save(BlockProgram program) => HiveService.upsertPlan(
        BlockProgram.store(
          HiveService.getPlanById(planId)!,
          block.id,
          program,
        ),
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

    test('a field this app does not know survives its edit, without '
        'uploading again', () async {
      await SyncService.instance.syncNow();
      final stored = serverRow('workout_plans', planId);
      remoteWrite('workout_plans', {
        ...stored,
        'data': {...stored['data'] as Map, 'fromANewerApp': true},
        'updated_at': firstSync.add(_minute).toIso8601String(),
      }, firstSync.add(_minute));
      serverClock = firstSync.add(_minute * 2);
      await SyncService.instance.syncNow();
      await HiveService.upsertPlan(
        HiveService.getPlanById(planId)!.copyWith(name: 'Edited here'),
      );
      serverClock = firstSync.add(_minute * 3);
      await SyncService.instance.syncNow();
      final saved = serverRow('workout_plans', planId);
      expect(saved['name'], 'Edited here');
      expect((saved['data'] as Map)['fromANewerApp'], isTrue);
      expect(HiveService.getPlanById(planId)!.dirty, isFalse);
      api.requests.clear();
      await SyncService.instance.syncNow();
      expect(posts('workout_plans'), isEmpty);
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

    test('a far-future clock left by an older app does not beat a later '
        'shorten elsewhere', () async {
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

    test('nor does a rename on that phone send the stale length', () async {
      await synced();
      await staleFutureLength();
      lengthElsewhere(4, firstSync.add(_hour * 2));
      serverClock = firstSync.add(_hour * 2 + _minute * 30);
      await repo.renameBlock(splitId, blockId, 'Renamed');
      serverClock = firstSync.add(_hour * 3);
      api.requests.clear();
      await SyncService.instance.syncNow();
      expect(block()['name'], 'Renamed');
      expect(block()['planned_week_count'], 4);
      expect(
        posts('training_blocks').every(
          (r) => !(jsonDecode(r.body) as Map).containsKey('planned_week_count'),
        ),
        isTrue,
      );
      expect(HiveService.getTrainingBlockById(blockId)!.plannedWeekCount, 4);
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

    test('a held row stops neither the cursor nor this device\'s uploads, '
        'and is retried by id until it applies', () async {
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

    test(
      'a full pull of an older held row never moves the cursor back',
      () async {
        serverClock = firstSync.add(_minute);
        remoteWrite('workout_sessions', session('first'), serverClock);
        await SyncService.instance.syncNow();
        final prefs = await SharedPreferences.getInstance();
        final cursor = prefs.getString('sessions_last_pulled');
        expect(cursor, isNotNull);
        // A row older than the cursor, which only a full pull reads.
        final old = session('old', weekId: 'gone');
        api.tables['workout_sessions']!.add({
          ...old,
          'server_seq': '2026-11-20T08:00:00.000000+00:00',
        });
        await SyncService.instance.syncNow(fullReconciliation: true);
        expect(prefs.getString('sessions_last_pulled'), cursor);
        expect(
          SyncService.instance.rejectedRows.keys,
          contains('workout_sessions/old'),
        );
      },
    );

    test('a row held in the first pull and applied in the second is '
        'forgotten', () async {
      await SyncService.instance.syncNow();
      serverClock = firstSync.add(_minute);
      remoteWrite(
        'workout_sessions',
        session('late', weekId: 'gone'),
        serverClock,
      );
      await HiveService.upsertPlan(
        HiveService.getPlanById(planId)!.copyWith(name: 'Edited'),
      );
      // The server's copy is repaired while this device uploads.
      api.intercept = (r) async {
        if (r.method == 'POST' && r.url.path.endsWith('/workout_plans')) {
          final fixed = session('late');
          serverRow('workout_sessions', 'late')
            ..['training_week_id'] = fixed['training_week_id']
            ..['data'] = fixed['data'];
        }
        return null;
      };
      serverClock = firstSync.add(_minute * 2);
      await SyncService.instance.syncNow();
      expect(HiveService.getSessionById('late'), isNotNull);
      expect(SyncService.instance.rejectedRows, isEmpty);
      expect(SyncService.instance.status, SyncStatus.synced);
    });

    test('restore and clear wait until they apply, and say why', () async {
      await SyncService.instance.syncNow();
      serverClock = firstSync.add(_minute);
      // Another device's deletion of a workout that cannot be applied here.
      remoteWrite(
        'workout_sessions',
        session('deleted-elsewhere', weekId: 'gone', deleted: true),
        serverClock,
      );
      Object? refusal;
      try {
        await HiveService.softDeleteWorkoutDataForSplit(splitId);
      } on SyncRequiredException catch (error) {
        refusal = error;
      }
      expect(
        (refusal as SyncRequiredException?)?.reason,
        SyncRequiredReason.unappliedServerRows,
      );
      expect(refusal!.message, contains('Retry'));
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
        throwsA(
          isA<SyncRequiredException>().having(
            (e) => e.reason,
            'reason',
            SyncRequiredReason.unappliedServerRows,
          ),
        ),
      );
    });
  });

  group('the server clock answer', () {
    test(
      'a passing failure stops the sync instead of comparing raw stamps',
      () async {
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
      },
    );

    test('the last answer survives a restart', () async {
      await SyncService.instance.syncNow();
      SyncService.instance.forgetNegotiatedSchemas();
      expect(SyncService.instance.serverJudgesEditTimes, isFalse);
      await SyncService.instance.restoreNegotiatedSchemas();
      expect(SyncService.instance.serverJudgesEditTimes, isTrue);
    });

    test('only a missing function means an older server', () async {
      api.judgesEditTimes = false;
      await SyncService.instance.syncNow();
      expect(SyncService.instance.status, SyncStatus.synced);
      expect(SyncService.instance.serverJudgesEditTimes, isFalse);
    });
  });

  group('a restore stamp', () {
    Future<DateTime> stampOverA2030Row() async {
      final split = HiveService.getSplitById(splitId)!;
      await HiveService.putSplitRaw(
        split.copyWith(updatedAt: DateTime.utc(2030)),
      );
      return TrainingBlockRestore.stampAfter(
        HiveService.readTrainingGraph(ownerId: owner),
      );
    }

    test(
      'stops a little after now when the server judges edit times',
      () async {
        SyncClock.deviceNow = () => serverClock;
        await SyncService.instance.syncNow();
        final restored = await stampOverA2030Row();
        expect(restored.isAfter(serverClock.add(SyncClock.tolerance)), isFalse);
      },
    );

    test('still passes every stamp against an older server', () async {
      SyncClock.deviceNow = () => serverClock;
      api.judgesEditTimes = false;
      await SyncService.instance.syncNow();
      final restored = await stampOverA2030Row();
      expect(restored.isAfter(DateTime.utc(2030)), isTrue);
    });
  });

  group('rows stored before the migration', () {
    test('a row keeps its time through an upload that loses', () async {
      SyncClock.deviceNow = () => serverClock;
      await SyncService.instance.syncNow();
      // 1.0.27 an hour fast saved the plan before the migration.
      final plan = serverRow('workout_plans', planId);
      remoteWrite(
        'workout_plans',
        {
          ...plan,
          'name': 'Fast',
          'data': {...plan['data'] as Map, 'name': 'Fast'},
          'updated_at': firstSync.add(_hour).toIso8601String(),
        },
        firstSync,
        beforeMigration: true,
      );
      final storedSeq = serverRow('workout_plans', planId)['server_seq'];
      serverClock = firstSync.add(_minute * 15);
      await HiveService.upsertPlan(
        HiveService.getPlanById(planId)!.copyWith(name: 'Here'),
      );
      // Another device's stale copy arrives and loses; it moves nothing.
      final stale = await otherDeviceUploads('workout_plans', {
        ...serverRow('workout_plans', planId),
        'name': 'Stale',
        'updated_at': firstSync.subtract(_hour).toIso8601String(),
      }, firstSync.add(_minute * 20));
      expect(stale['name'], 'Fast');
      expect(serverRow('workout_plans', planId)['server_seq'], storedSeq);
      expect(serverRow('workout_plans', planId)['accepted_at'], isNull);
      serverClock = firstSync.add(_minute * 30);
      await SyncService.instance.syncNow();
      expect(serverRow('workout_plans', planId)['name'], 'Here');
      expect(HiveService.getPlanById(planId)!.name, 'Here');
    });

    test('a length keeps its time through a rename elsewhere', () async {
      SyncClock.deviceNow = () => serverClock;
      await SyncService.instance.syncNow();
      final blockId = HiveService.getAllTrainingBlocksRaw().single.id;
      final ahead = firstSync.add(_hour).toIso8601String();
      remoteWrite(
        'training_blocks',
        {
          ...serverRow('training_blocks', blockId),
          'planned_week_count': 8,
          'planned_week_count_updated_at': ahead,
          'updated_at': ahead,
        },
        firstSync,
        beforeMigration: true,
      );
      serverClock = firstSync.add(_minute * 5);
      await SyncService.instance.syncNow();
      expect(HiveService.getTrainingBlockById(blockId)!.plannedWeekCount, 8);
      serverClock = firstSync.add(_minute * 10);
      await TrainingBlockRepository(ownerId: () => owner).updateBlock(
        splitId: splitId,
        blockId: blockId,
        name: HiveService.getTrainingBlockById(blockId)!.name,
        weekCount: 4,
      );
      // The phone an hour fast renames the block, echoing its length.
      final renamed = await otherDeviceUploads('training_blocks', {
        ...serverRow('training_blocks', blockId),
        'name': 'Renamed',
        'updated_at': firstSync.add(_hour + _minute * 20).toIso8601String(),
      }, firstSync.add(_minute * 20));
      expect(renamed['name'], 'Renamed');
      expect(
        renamed['planned_week_count_accepted_at'],
        serverRow('training_blocks', blockId)['planned_week_count_accepted_at'],
      );
      serverClock = firstSync.add(_minute * 30);
      await SyncService.instance.syncNow();
      await SyncService.instance.syncNow();
      expect(serverRow('training_blocks', blockId)['planned_week_count'], 4);
      expect(serverRow('training_blocks', blockId)['name'], 'Renamed');
      expect(HiveService.getTrainingBlockById(blockId)!.plannedWeekCount, 4);
      expect(SyncService.instance.status, SyncStatus.synced);
    });

    test('a pending block an older app synced takes the server\'s length, '
        'even once its fast stamp is in the past', () async {
      SyncClock.deviceNow = () => serverClock;
      await SyncService.instance.syncNow();
      final blockId = HiveService.getAllTrainingBlocksRaw().single.id;
      // 1.0.27 two hours fast set 8 weeks at first sync and synced it, then
      // renamed the block offline. Another device shortened it an hour
      // later. Two hours after that this phone, upgraded, syncs: its stamp
      // is now in the past but still later than the shorten.
      final ahead = firstSync.add(_hour * 2);
      remoteWrite(
        'training_blocks',
        {
          ...serverRow('training_blocks', blockId),
          'planned_week_count': 4,
          'planned_week_count_updated_at':
              firstSync.add(_hour).toIso8601String(),
          'updated_at': firstSync.add(_hour).toIso8601String(),
        },
        firstSync.add(_hour),
        newLength: true,
      );
      await HiveService.putTrainingBlockRaw(
        HiveService.getTrainingBlockById(blockId)!.copyWith(
          name: 'Renamed offline',
          plannedWeekCount: 8,
          plannedWeekCountUpdatedAt: ahead,
          updatedAt: ahead,
          dirty: true,
        ),
      );
      await (await SharedPreferences.getInstance()).remove(
        'sync_block_lengths_$owner',
      );
      SyncService.instance.forgetNegotiatedSchemas();
      serverClock = firstSync.add(_hour * 3);
      await SyncService.instance.syncNow();
      expect(serverRow('training_blocks', blockId)['planned_week_count'], 4);
      expect(serverRow('training_blocks', blockId)['name'], 'Renamed offline');
      expect(HiveService.getTrainingBlockById(blockId)!.plannedWeekCount, 4);
    });
  });

  group('pulled rows that cannot be applied, continued', () {
    Map<String, dynamic> session(
      String id, {
      String? weekId,
      Object? exercises,
    }) {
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
        'data': {
          ...value.toJson(),
          'exercises': ?exercises,
        },
        'updated_at': serverClock.toIso8601String(),
        'deleted_at': null,
      };
    }

    test(
      'a malformed row is held, and the rest of the sync still runs',
      () async {
        await SyncService.instance.syncNow();
        serverClock = firstSync.add(_minute);
        remoteWrite(
          'workout_sessions',
          session('malformed', exercises: 'not a list'),
          serverClock,
        );
        await HiveService.upsertPlan(
          HiveService.getPlanById(planId)!.copyWith(name: 'Uploaded'),
        );
        serverClock = firstSync.add(_minute * 2);
        await SyncService.instance.syncNow();
        expect(serverRow('workout_plans', planId)['name'], 'Uploaded');
        expect(HiveService.getSessionById('malformed'), isNull);
        expect(
          SyncService.instance.rejectedRows['workout_sessions/malformed'],
          contains('Unreadable row'),
        );
        expect(SyncService.instance.status, SyncStatus.notAllSynced);
      },
    );

    test('held rows are fetched again once per sync, a batch at a time, '
        'and every one comes round', () async {
      SyncService.heldRetryBatch = 2;
      await SyncService.instance.syncNow();
      serverClock = firstSync.add(_minute);
      for (final id in ['h1', 'h2', 'h3']) {
        remoteWrite(
          'workout_sessions',
          session(id, weekId: 'gone'),
          serverClock,
        );
      }
      await SyncService.instance.syncNow();
      expect(SyncService.instance.rejectedCount, 3);
      List<List<String>> retries() => [
        for (final r in api.requests)
          if (r.url.path.endsWith('/workout_sessions') &&
              (r.url.queryParameters['id'] ?? '').startsWith('in.'))
            r.url.queryParameters['id']!
                .substring(4, r.url.queryParameters['id']!.length - 1)
                .replaceAll('"', '')
                .split(','),
      ];
      api.requests.clear();
      await SyncService.instance.syncNow();
      expect(retries(), [
        ['h1', 'h2'],
      ]);
      api.requests.clear();
      await SyncService.instance.syncNow();
      expect(retries().single, contains('h3'));
      // Fixed on the server without a newer server_seq; it clears on its own.
      for (final id in ['h1', 'h2', 'h3']) {
        final fixed = session(id);
        serverRow('workout_sessions', id)
          ..['training_week_id'] = fixed['training_week_id']
          ..['data'] = fixed['data'];
      }
      for (var i = 0; i < 3; i++) {
        await SyncService.instance.syncNow();
      }
      expect(SyncService.instance.rejectedRows, isEmpty);
      expect(SyncService.instance.status, SyncStatus.synced);
    });

    test(
      'a full pull forgets a held row the server no longer returns',
      () async {
        await SyncService.instance.syncNow();
        final week = HiveService.getAllTrainingWeeksRaw().single;
        serverClock = firstSync.add(_minute);
        remoteWrite('training_weeks', {
          ...serverRow('training_weeks', week.id),
          'id': '00000000-0000-4000-8000-0000000000f1',
          'block_id': '00000000-0000-4000-8000-0000000000f2',
          'number': 9,
        }, serverClock);
        await SyncService.instance.syncNow();
        expect(
          SyncService.instance.rejectedRows.keys,
          contains('training_weeks/00000000-0000-4000-8000-0000000000f1'),
        );
        api.tables['training_weeks']!.removeWhere(
          (r) => r['id'] == '00000000-0000-4000-8000-0000000000f1',
        );
        await SyncService.instance.syncNow();
        expect(SyncService.instance.rejectedRows, isEmpty);
        expect(SyncService.instance.status, SyncStatus.synced);
      },
    );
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
