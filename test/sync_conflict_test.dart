import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/backup_service.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/supabase_service.dart';
import 'package:gymapp/services/sync_clock.dart';
import 'package:gymapp/services/sync_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/replica_api.dart';

/// One conflict over the plan row between this device and another one, an
/// older app that stamps edits with its own clock. Times are true time from
/// the first sync; skews are how far each device's clock is off. Plain data,
/// so the server suite (`test_sync_conflicts.py`) can share the cases.
class ConflictCase {
  final String name;
  final Duration deviceSkew;
  final Duration localEditAt;
  final bool localDeletes;
  final Duration remoteEditAt;
  final Duration remoteSkew;
  final Duration? remoteArrivesAt;
  final bool remoteDeletes;

  /// 'local' or 'remote': whose version both the server and this device end
  /// up with.
  final String winner;

  const ConflictCase(
    this.name, {
    this.deviceSkew = Duration.zero,
    required this.localEditAt,
    this.localDeletes = false,
    required this.remoteEditAt,
    this.remoteSkew = Duration.zero,
    this.remoteArrivesAt,
    this.remoteDeletes = false,
    required this.winner,
  });
}

const _minute = Duration(minutes: 1);
const _hour = Duration(hours: 1);

final conflicts = [
  ConflictCase(
    'this phone an hour fast does not beat a later edit',
    deviceSkew: _hour,
    localEditAt: _minute * 10,
    remoteEditAt: _minute * 20,
    winner: 'remote',
  ),
  ConflictCase(
    'this phone an hour slow still beats an earlier edit',
    deviceSkew: -_hour,
    localEditAt: _minute * 20,
    remoteEditAt: _minute * 10,
    winner: 'local',
  ),
  ConflictCase(
    'a late offline edit loses to a later edit that synced first',
    localEditAt: _minute * 5,
    remoteEditAt: _minute * 10,
    winner: 'remote',
  ),
  ConflictCase(
    'an older app an hour fast does not beat a later edit here',
    localEditAt: _minute * 20,
    remoteEditAt: _minute * 10,
    remoteSkew: _hour,
    winner: 'local',
  ),
  ConflictCase(
    'an older app far in the future does not either',
    localEditAt: _minute * 20,
    remoteEditAt: _minute * 10,
    remoteSkew: const Duration(days: 1000),
    winner: 'local',
  ),
  ConflictCase(
    'an edit made after an older app synced its late offline one wins',
    localEditAt: _minute * 20,
    remoteEditAt: _minute * 5,
    remoteArrivesAt: _minute * 15,
    winner: 'local',
  ),
  ConflictCase(
    'an older tombstone beats a newer edit here',
    localEditAt: _minute * 20,
    remoteEditAt: _minute * 5,
    remoteDeletes: true,
    winner: 'remote',
  ),
  ConflictCase(
    'a tombstone here beats a newer edit elsewhere',
    localEditAt: _minute * 5,
    localDeletes: true,
    remoteEditAt: _minute * 20,
    winner: 'local',
  ),
];

void main() {
  final storage = HiveTestHarness();
  late ReplicaApi api;
  final firstSync = DateTime.utc(2026, 11, 20, 9);
  late DateTime serverClock;

  setUpAll(() async {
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

  /// Writes [row] as another device's upload arriving at [at].
  void remoteWrite(String table, Map<String, dynamic> row, DateTime at) {
    final saved = serverClock;
    serverClock = at;
    final rows = api.tables.putIfAbsent(table, () => []);
    rows.removeWhere((r) => r['id'] == row['id']);
    rows.add({...row, 'server_seq': api.nextSequence()});
    serverClock = saved;
  }

  Iterable<http.Request> posts(String table) => api.requests.where(
    (r) => r.method == 'POST' && r.url.path.endsWith('/$table'),
  );

  group('conflicts follow when each edit was made', () {
    for (final c in conflicts) {
      test(c.name, () async {
        SyncClock.deviceNow = () => serverClock.add(c.deviceSkew);
        await SyncService.instance.syncNow();
        expect(SyncService.instance.status, SyncStatus.synced);

        serverClock = firstSync.add(c.localEditAt);
        final plan = HiveService.getPlanById(planId)!;
        if (c.localDeletes) {
          await HiveService.softDeletePlan(planId);
        } else {
          await HiveService.upsertPlan(plan.copyWith(name: 'Local'));
        }

        final remote = Map<String, dynamic>.from(
          serverRow('workout_plans', planId),
        );
        final claim = firstSync.add(c.remoteEditAt).add(c.remoteSkew);
        remoteWrite('workout_plans', {
          ...remote,
          'name': 'Remote',
          'data': {...remote['data'] as Map, 'name': 'Remote'},
          'updated_at': claim.toIso8601String(),
          'deleted_at': c.remoteDeletes ? claim.toIso8601String() : null,
        }, firstSync.add(c.remoteArrivesAt ?? c.remoteEditAt));

        serverClock = firstSync.add(_hour);
        await SyncService.instance.syncNow();
        await SyncService.instance.syncNow();

        final stored = serverRow('workout_plans', planId);
        final local = HiveService.getPlanById(planId)!;
        if (c.localDeletes || c.remoteDeletes) {
          expect(stored['deleted_at'], isNotNull);
          expect(local.deletedAt, isNotNull);
        } else {
          final expected = c.winner == 'local' ? 'Local' : 'Remote';
          expect(stored['name'], expected);
          expect(local.name, expected);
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
}
