import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/training_block.dart';
import 'package:gymapp/models/training_week.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/supabase_service.dart';
import 'package:gymapp/services/sync_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/replica_api.dart';

/// Batched uploads and incremental pulls: what a sync costs for a large
/// history, and that it ends exactly where syncing row by row ends.
void main() {
  final storage = HiveTestHarness();
  late ReplicaApi api;
  final defaults = (
    rows: SyncService.uploadBatchRows,
    bytes: SyncService.uploadBatchBytes,
    isolate: SyncService.isolatePageRows,
  );

  Future<void> prepare() async {
    api = ReplicaApi()..clockAfterWrites = true;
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
    api.requests.clear();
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
    await prepare();
    await SupabaseService.auth.getSessionFromUrl(
      Uri.parse(
        'io.opengym.app://callback/#access_token=test&refresh_token=test&expires_in=3600&token_type=bearer&type=signup',
      ),
    );
  });
  tearDown(() async {
    api.intercept = null;
    SyncService.uploadBatchRows = defaults.rows;
    SyncService.uploadBatchBytes = defaults.bytes;
    SyncService.isolatePageRows = defaults.isolate;
    await SupabaseService.signOut();
    await storage.close();
  });

  /// Week 1 of the split's first block.
  TrainingWeek week() {
    final first = HiveService.getAllTrainingBlocksRaw()
        .where((b) => b.splitId == splitId)
        .reduce((a, b) => a.position <= b.position ? a : b);
    return HiveService.getAllTrainingWeeksRaw().singleWhere(
      (w) => w.blockId == first.id && w.number == 1,
    );
  }

  WorkoutSession session(
    int index, {
    DateTime? updated,
    bool dirty = true,
    String? weekId,
  }) => WorkoutSession(
    id: 'session-${index.toString().padLeft(4, '0')}',
    date: stamp.add(Duration(hours: index)),
    planName: 'Push',
    planId: planId,
    splitId: splitId,
    userId: owner,
    trainingWeekId: weekId ?? week().id,
    weekNumber: 1,
    updatedAt: updated ?? stamp,
    dirty: dirty,
    exercises: [
      Exercise(
        name: 'Bench',
        sets: [
          gym.Set(reps: 8, weight: 60.0 + index % 7),
          gym.Set(reps: 6, weight: 65),
        ],
      ),
    ],
  );

  Future<void> seedSessions(int count) => HiveService.putSessionsRaw({
    for (var i = 0; i < count; i++) session(i).id!: session(i),
  });

  /// A session as the server stores it.
  Map<String, dynamic> serverSession(WorkoutSession s, {DateTime? updated}) {
    final at = (updated ?? s.updatedAt ?? stamp).toUtc().toIso8601String();
    return {
      'id': s.id,
      'user_id': owner,
      'split_id': s.splitId,
      'plan_id': s.planId,
      'training_week_id': s.trainingWeekId,
      'plan_name': s.planName,
      'week_number': s.weekNumber,
      'date': s.date.toUtc().toIso8601String(),
      'data': s.toJson(),
      'updated_at': at,
      'deleted_at': null,
      'server_seq': api.nextSequence(),
    };
  }

  List<http.Request> posts(String table) =>
      api.requests
          .where(
            (r) => r.method == 'POST' && r.url.path.endsWith('/rest/v1/$table'),
          )
          .toList();

  List<http.Request> gets(String table) =>
      api.requests
          .where(
            (r) => r.method == 'GET' && r.url.path.endsWith('/rest/v1/$table'),
          )
          .toList();

  int ceilDiv(int a, int b) => (a + b - 1) ~/ b;

  group('uploads', () {
    test('1,000 dirty workouts upload in ceil(1000 / batch) requests, and '
        'every other table in ceil(rows / batch)', () async {
      // An up-to-date server takes the first schema level asked for.
      api.serverSchema = 5;
      await seedSessions(1000);
      await SyncService.instance.syncNow();

      expect(SyncService.instance.status, SyncStatus.synced);
      expect(SyncService.instance.rejectedRows, isEmpty);
      final batch = SyncService.uploadBatchRows;
      expect(posts('workout_sessions'), hasLength(ceilDiv(1000, batch)));
      for (final request in posts('workout_sessions')) {
        expect(jsonDecode(request.body), isA<List>());
      }
      // One split, block, week, plan and progress row: one request each.
      for (final table in [
        'splits',
        'training_blocks',
        'training_weeks',
        'workout_plans',
        'workout_progress',
      ]) {
        expect(posts(table), hasLength(1), reason: table);
      }
      expect(api.tables['workout_sessions'], hasLength(1000));
      expect(HiveService.getDirtySessions(), isEmpty);
      // Before batching this was one request per row: 1,000 for the
      // workouts alone.
      expect(
        api.requests.where((r) => r.method == 'POST').length,
        lessThan(20),
      );
    });

    test('a batch also stops at the byte cap; a row larger than the cap '
        'goes alone', () async {
      await seedSessions(30);
      // About four workouts fit.
      SyncService.uploadBatchBytes = 4 * 900;
      await SyncService.instance.syncNow();
      expect(HiveService.getDirtySessions(), isEmpty);
      final bodies = [
        for (final r in posts('workout_sessions')) jsonDecode(r.body),
      ];
      expect(bodies.length, greaterThan(ceilDiv(30, defaults.rows)));
      for (final body in bodies) {
        final bytes = utf8.encode(jsonEncode(body)).length;
        if (body is List && body.length > 1) {
          expect(bytes, lessThanOrEqualTo(SyncService.uploadBatchBytes));
        }
      }
      expect(api.tables['workout_sessions'], hasLength(30));

      SyncService.uploadBatchBytes = 10;
      await HiveService.putSessionsRaw({
        for (var i = 30; i < 33; i++) session(i).id!: session(i),
      });
      api.requests.clear();
      await SyncService.instance.syncNow();
      expect(posts('workout_sessions'), hasLength(3));
      expect(HiveService.getDirtySessions(), isEmpty);
    });

    test('a row the server refuses in the middle of a batch is set aside '
        'alone, and the rest upload', () async {
      await seedSessions(300);
      const bad = 'session-0150';
      var refusals = 0;
      api.intercept = (request) async {
        if (request.method == 'POST' &&
            request.url.path.endsWith('/workout_sessions') &&
            request.body.contains('"id":"$bad"')) {
          refusals++;
          // A trigger's refusal fails the whole statement.
          return api.failure(400, '23514', 'Invalid completion evidence');
        }
        return null;
      };
      await SyncService.instance.syncNow();

      expect(SyncService.instance.status, SyncStatus.notAllSynced);
      expect(SyncService.instance.rejectedRows.keys, ['workout_sessions/$bad']);
      expect(
        SyncService.instance.rejectedRows['workout_sessions/$bad'],
        contains('23514'),
      );
      final stored = {
        for (final r in api.tables['workout_sessions']!) r['id'] as String,
      };
      expect(stored, hasLength(299));
      expect(stored, isNot(contains(bad)));
      expect(HiveService.getDirtySessions().map((s) => s.id), [bad]);
      // The batch holding it is halved down to the row, which then goes
      // through its own upload once: a few requests, not one per row.
      final batch = SyncService.uploadBatchRows;
      expect(
        posts('workout_sessions').length,
        lessThanOrEqualTo(ceilDiv(300, batch) + 2 * 7 + 1),
      );
      expect(refusals, lessThanOrEqualTo(8));

      // Once the server takes it, the next sync uploads it alone.
      api.intercept = null;
      api.requests.clear();
      await SyncService.instance.syncNow();
      expect(SyncService.instance.status, SyncStatus.synced);
      expect(posts('workout_sessions'), hasLength(1));
      expect(api.tables['workout_sessions'], hasLength(300));
    });

    test('a batch that fails about the request itself stops the sync and '
        'sets nothing aside', () async {
      await seedSessions(250);
      api.intercept = (request) async {
        if (request.method == 'POST' &&
            request.url.path.endsWith('/workout_sessions')) {
          return api.failure(503, 'PGRST000', 'Database unavailable');
        }
        return null;
      };
      await SyncService.instance.syncNow();
      expect(SyncService.instance.status, SyncStatus.retryableError);
      expect(SyncService.instance.rejectedRows, isEmpty);
      expect(HiveService.getDirtySessions(), hasLength(250));
      // The first refusal ended it: nothing was bisected.
      expect(posts('workout_sessions'), hasLength(1));
    });

    test('an error only a batch can cause is split until each part goes '
        'through, and nothing is set aside', () async {
      await seedSessions(250);
      const first = 'session-0010';
      const second = 'session-0011';
      var conflicts = 0;
      api.intercept = (request) async {
        // A trigger on one row touches the other: in one statement Postgres
        // refuses the pair, alone each is fine.
        if (request.method == 'POST' &&
            request.url.path.endsWith('/workout_sessions') &&
            request.body.contains('"id":"$first"') &&
            request.body.contains('"id":"$second"')) {
          conflicts++;
          return api.failure(
            500,
            '21000',
            'ON CONFLICT DO UPDATE command cannot affect row a second time',
          );
        }
        return null;
      };
      await SyncService.instance.syncNow();
      expect(SyncService.instance.status, SyncStatus.synced);
      expect(SyncService.instance.rejectedRows, isEmpty);
      expect(api.tables['workout_sessions'], hasLength(250));
      expect(HiveService.getDirtySessions(), isEmpty);
      expect(conflicts, inInclusiveRange(1, 8));
      expect(
        posts('workout_sessions').length,
        lessThanOrEqualTo(ceilDiv(250, SyncService.uploadBatchRows) + 2 * 7),
      );
    });

    test(
      'a statement timeout on a heavy batch is split until the parts fit',
      () async {
        await seedSessions(250);
        api.intercept = (request) async {
          if (request.method == 'POST' &&
              request.url.path.endsWith('/workout_sessions') &&
              (jsonDecode(request.body) is List) &&
              (jsonDecode(request.body) as List).length > 30) {
            return api.failure(
              500,
              '57014',
              'canceling statement due to statement timeout',
            );
          }
          return null;
        };
        await SyncService.instance.syncNow();
        expect(SyncService.instance.status, SyncStatus.synced);
        expect(api.tables['workout_sessions'], hasLength(250));
        expect(HiveService.getDirtySessions(), isEmpty);
      },
    );

    test('which errors concern the whole request', () {
      bool whole(String? code) => SyncService.failsWholeRequest(
        PostgrestException(message: '', code: code),
      );
      for (final code in [
        null,
        'PT426',
        'PGRST000',
        'PGRST001',
        'PGRST003',
        'PGRST301',
        'PGRST303',
        'PGRST204',
        '42703',
        '42P01',
        '08006',
        '28000',
        '53300',
        '57P01',
        'XX000',
        '401',
        '403',
        '500',
        '502',
        '503',
      ]) {
        expect(whole(code), isTrue, reason: '$code');
      }
      for (final code in [
        '21000',
        '27000',
        '57014',
        '40P01',
        '23514',
        '23505',
        '22P02',
        'P0001',
        '42501',
        'PGRST102',
        '400',
        '409',
      ]) {
        expect(whole(code), isFalse, reason: code);
      }
    });

    test('parents go before children and deleted splits last, across '
        'batches', () async {
      SyncService.uploadBatchRows = 2;
      api.enforceSplitForeignKey = true;
      const gone = '00000000-0000-4000-8000-0000000000aa';
      api.tables['splits'] = [
        {
          'id': gone,
          'user_id': owner,
          'name': 'Old',
          'created_at': stamp.toIso8601String(),
          'updated_at': stamp.toIso8601String(),
          'deleted_at': null,
          'server_seq': api.nextSequence(),
        },
      ];
      await HiveService.putSplitRaw(
        Split(
          id: gone,
          name: 'Old',
          userId: owner,
          createdAt: stamp,
          updatedAt: stamp.add(const Duration(days: 1)),
          deletedAt: stamp.add(const Duration(days: 1)),
          dirty: true,
        ),
      );
      final first = HiveService.getAllTrainingBlocksRaw().single;
      for (var b = 1; b <= 3; b++) {
        final blockId = '00000000-0000-4000-8000-00000000b00$b';
        await HiveService.putTrainingBlockRaw(
          TrainingBlock(
            id: blockId,
            splitId: splitId,
            name: 'Block ${b + 1}',
            position: first.position + b,
            plannedWeekCount: 4,
            createdAt: stamp,
            updatedAt: stamp,
            userId: owner,
            dirty: true,
          ),
        );
        await HiveService.putTrainingWeekRaw(
          TrainingWeek(
            id: '00000000-0000-4000-8000-00000000c00$b',
            splitId: splitId,
            blockId: blockId,
            number: 1,
            createdAt: stamp,
            updatedAt: stamp,
            userId: owner,
            dirty: true,
          ),
        );
      }
      for (var p = 1; p <= 4; p++) {
        await HiveService.putPlanRaw(
          WorkoutPlan(
            id: '00000000-0000-4000-8000-00000000d00$p',
            name: 'Plan $p',
            splitId: splitId,
            userId: owner,
            updatedAt: stamp,
            dirty: true,
            exercises: [],
          ),
        );
      }
      await TrainingBlockMigration().normalize(ownerId: owner);
      await seedSessions(7);
      api.requests.clear();
      await SyncService.instance.syncNow();

      expect(SyncService.instance.rejectedRows, isEmpty);
      expect(SyncService.instance.status, SyncStatus.synced);
      const order = [
        'exercise_definitions',
        'splits',
        'training_blocks',
        'training_weeks',
        'workout_plans',
        'workout_sessions',
        'workout_progress',
        'split_preferences',
      ];
      final sequence = [
        for (final r in api.requests.where((r) => r.method == 'POST'))
          if (!r.url.path.contains('/rpc/'))
            (
              table: r.url.pathSegments.last,
              deleted: r.body.contains('"deleted_at":"'),
            ),
      ];
      final tombstone = sequence.lastWhere((p) => p.table == 'splits');
      expect(tombstone.deleted, isTrue);
      expect(sequence.last, tombstone, reason: '$sequence');
      final ranks = [
        for (final p in sequence.take(sequence.length - 1))
          order.indexOf(p.table),
      ];
      expect(ranks, orderedEquals([...ranks]..sort()), reason: '$sequence');
      // Several batches per table, each a parent of the next.
      expect(posts('training_blocks').length, greaterThan(1));
      expect(posts('training_weeks').length, greaterThan(1));
      expect(posts('workout_plans').length, greaterThan(1));
      expect(posts('workout_sessions').length, greaterThan(1));
      expect(posts('workout_progress').length, greaterThan(1));
      expect(
        api.tables['splits']!.singleWhere((r) => r['id'] == gone)['deleted_at'],
        isNotNull,
      );
    });

    test('blocks that send their length and blocks that leave it out never '
        'share a batch', () async {
      api.serverSchema = 4;
      await SyncService.instance.syncNow();
      final first = HiveService.getAllTrainingBlocksRaw().single;
      // Known to the server: a rename leaves the length out.
      await HiveService.putTrainingBlockRaw(
        first.copyWith(
          name: 'Renamed',
          updatedAt: (first.updatedAt ?? stamp).add(_day),
          dirty: true,
        ),
      );
      // New: it sends its length.
      for (var b = 1; b <= 2; b++) {
        await HiveService.putTrainingBlockRaw(
          TrainingBlock(
            id: '00000000-0000-4000-8000-00000000b10$b',
            splitId: splitId,
            name: 'New $b',
            position: first.position + b,
            plannedWeekCount: 6,
            createdAt: stamp,
            updatedAt: stamp,
            userId: owner,
            dirty: true,
          ),
        );
        await HiveService.putTrainingWeekRaw(
          TrainingWeek(
            id: '00000000-0000-4000-8000-00000000c10$b',
            splitId: splitId,
            blockId: '00000000-0000-4000-8000-00000000b10$b',
            number: 1,
            createdAt: stamp,
            updatedAt: stamp,
            userId: owner,
            dirty: true,
          ),
        );
      }
      api.requests.clear();
      await SyncService.instance.syncNow();
      expect(SyncService.instance.rejectedRows, isEmpty);
      for (final request in posts('training_blocks')) {
        final body = jsonDecode(request.body);
        final rows = body is List ? body : [body];
        final withLength = rows.where(
          (r) => (r as Map).containsKey('planned_week_count'),
        );
        expect(withLength.length, anyOf(0, rows.length));
      }
      final stored = {
        for (final r in api.tables['training_blocks']!) r['id']: r,
      };
      expect(stored[first.id]!['name'], 'Renamed');
      expect(stored[first.id]!['planned_week_count'], first.plannedWeekCount);
      expect(
        stored['00000000-0000-4000-8000-00000000b101']!['planned_week_count'],
        6,
      );
    });

    test(
      'acknowledged rows are applied exactly as they are one by one',
      () async {
        /// Uploads the same twenty workouts against the same server, [batch] at
        /// a time, and returns what each side ends up holding.
        Future<Map<String, Object?>> outcome(int batch) async {
          await storage.close();
          await prepare();
          api.judgesEditTimes = true;
          SyncService.uploadBatchRows = batch;
          // The server holds the account's first sync.
          await SyncService.instance.syncNow();
          final later = stamp.add(const Duration(days: 2));
          final stored = <Map<String, dynamic>>[];
          for (var i = 0; i < 15; i++) {
            final s = session(i);
            final row = serverSession(s, updated: later);
            if (i < 5) {
              // A newer version: the upload loses.
              (row['data'] as Map)['durationSeconds'] = 999;
            } else if (i < 10) {
              // A tombstone: sticky.
              row['deleted_at'] = later.toIso8601String();
            } else {
              // An older version with a key this app does not send: the
              // upload wins and the server keeps the key.
              row['updated_at'] = stamp.toIso8601String();
              (row['data'] as Map)['futureField'] = 'kept';
            }
            stored.add(row);
          }
          api.tables['workout_sessions'] = stored;
          await HiveService.putSessionsRaw({
            for (var i = 0; i < 20; i++)
              session(i).id!: session(
                i,
                updated: stamp.add(const Duration(days: 1)),
              ),
          });
          // Only the uploads: no pull before them.
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(
            'sessions_last_pulled',
            '2099-01-01T00:00:00.000000+00:00',
          );
          await SyncService.instance.syncNow();
          return {
            'status': SyncService.instance.status.name,
            'local': {
              for (final s
                  in HiveService.getAllSessionsRaw()
                    ..sort((a, b) => a.id!.compareTo(b.id!)))
                s.id: {
                  'data': s.toJson(),
                  'dirty': s.dirty,
                  'updatedAt': s.updatedAt?.toUtc().toIso8601String(),
                  'deletedAt': s.deletedAt?.toUtc().toIso8601String(),
                },
            },
            'server': {
              for (final r
                  in api.tables['workout_sessions']!
                    ..sort((a, b) => '${a['id']}'.compareTo('${b['id']}')))
                r['id']: {
                  for (final e in r.entries)
                    if (e.key != 'server_seq' && e.key != 'accepted_at')
                      e.key: e.value,
                },
            },
          };
        }

        final one = await outcome(1);
        final many = await outcome(100);
        expect(jsonEncode(many), jsonEncode(one));
        // And it is what each kind of answer should leave.
        final local = one['local'] as Map;
        expect((local['session-0000'] as Map)['data']['durationSeconds'], 999);
        expect((local['session-0005'] as Map)['deletedAt'], isNotNull);
        expect(
          (local['session-0010'] as Map)['data']['futureField'],
          isNull,
          reason: 'the model has no such field; the server keeps it',
        );
        expect(
          ((one['server'] as Map)['session-0010']
              as Map)['data']['futureField'],
          'kept',
        );
        // (Pulled versions then pick up exercise ids from the catalog at the
        // end of the cycle, and upload next time, either way.)
        expect(one['status'], many['status']);
      },
    );
  });

  group('pulls', () {
    test('against a server that orders server_seq by commit, weeks and '
        'exercises are pulled incrementally; splits and blocks in full', () async {
      api.judgesEditTimes = true;
      await SyncService.instance.syncNow();
      final block = HiveService.getAllTrainingBlocksRaw().single;
      Map<String, dynamic> weekRow(int number) => {
        'id':
            '00000000-0000-4000-8000-0000000e${number.toString().padLeft(4, '0')}',
        'user_id': owner,
        'split_id': splitId,
        'block_id': block.id,
        'number': number,
        'created_at': stamp.toIso8601String(),
        'updated_at': stamp.toIso8601String(),
        'deleted_at': null,
        'server_seq': api.nextSequence(),
      };
      Map<String, dynamic> exerciseRow(int index) {
        final id =
            '00000000-0000-4000-8000-0000000f${index.toString().padLeft(4, '0')}';
        return {
          'id': id,
          'user_id': owner,
          'data': {
            'id': id,
            'name': 'Move $index',
            'aliases': <String>[],
            'category': 'Custom',
            'builtIn': false,
            'mergedIntoId': null,
          },
          'updated_at': stamp.toIso8601String(),
          'server_seq': api.nextSequence(),
        };
      }

      api.tables['training_weeks']!.addAll([
        for (var n = 2; n <= 16; n++) weekRow(n),
      ]);
      api.tables['exercise_definitions'] = [
        for (var i = 0; i < 40; i++) exerciseRow(i),
      ];
      await SyncService.instance.syncNow();
      expect(HiveService.getAllTrainingWeeksRaw(), hasLength(16));
      // One more week and one renamed movement, from another device.
      api.tables['training_weeks']!.add(weekRow(17));
      final renamed = api.tables['exercise_definitions']![12];
      (renamed['data'] as Map)['name'] = 'Renamed';
      renamed['updated_at'] = stamp.add(_day).toIso8601String();
      renamed['server_seq'] = api.nextSequence();
      api.requests.clear();
      api.served.clear();
      await SyncService.instance.syncNow();

      expect(SyncService.instance.status, SyncStatus.synced);
      expect(HiveService.getAllTrainingWeeksRaw(), hasLength(17));
      // Only rows from the cursor on came down (the cursor's own row is read
      // again, as `gte` does), not the 17 weeks and 40 movements.
      expect(api.served['training_weeks'], lessThanOrEqualTo(3));
      expect(api.served['exercise_definitions'], lessThanOrEqualTo(3));
      for (final request in [
        ...gets('training_weeks'),
        ...gets('exercise_definitions'),
      ]) {
        expect(request.url.queryParameters['order'], startsWith('server_seq'));
      }
      // Splits and blocks are still read in full on the first pass.
      expect(
        gets('splits').first.url.queryParameters.containsKey('server_seq'),
        isFalse,
      );
      expect(
        gets(
          'training_blocks',
        ).first.url.queryParameters.containsKey('server_seq'),
        isFalse,
      );
      expect(api.served['splits'], greaterThanOrEqualTo(1));
      expect(api.served['training_blocks'], greaterThanOrEqualTo(1));
    });

    test(
      'against an older server the small tables stay full on every sync',
      () async {
        await SyncService.instance.syncNow();
        api.requests.clear();
        api.served.clear();
        await SyncService.instance.syncNow();
        for (final table in [
          'exercise_definitions',
          'splits',
          'training_blocks',
          'training_weeks',
        ]) {
          expect(
            gets(table).first.url.queryParameters.containsKey('server_seq'),
            isFalse,
            reason: table,
          );
        }
        expect(api.served['training_weeks'], greaterThanOrEqualTo(1));
      },
    );

    test(
      'an incremental pull of workouts fetches only the changed rows',
      () async {
        api.judgesEditTimes = true;
        api.tables['workout_sessions'] = [
          for (var i = 0; i < 120; i++) serverSession(session(i, dirty: false)),
        ];
        await SyncService.instance.syncNow();
        expect(HiveService.getAllSessionsRaw(), hasLength(120));
        final changed = api.tables['workout_sessions']![37];
        changed['updated_at'] = stamp.add(_day).toIso8601String();
        (changed['data'] as Map)['durationSeconds'] = 61;
        changed['server_seq'] = api.nextSequence();
        api.served.clear();
        await SyncService.instance.syncNow();
        // The changed row, and the cursor's own row read again (`gte`).
        expect(api.served['workout_sessions'], lessThanOrEqualTo(3));
        expect(HiveService.getSessionById('session-0037')!.durationSeconds, 61);
      },
    );

    test('a page of workouts decoded in a background isolate applies '
        'exactly as one decoded here', () async {
      Future<String> pulled(int isolatePageRows) async {
        await storage.close();
        await prepare();
        SyncService.isolatePageRows = isolatePageRows;
        api.judgesEditTimes = true;
        await SyncService.instance.syncNow();
        final w = week();
        api.tables['workout_sessions'] = [
          for (var i = 0; i < 700; i++)
            serverSession(session(i, dirty: false, weekId: w.id)),
          // One the server sends but that cannot be read: held, not fatal.
          {
            ...serverSession(session(700, dirty: false, weekId: w.id)),
            'data': {'id': 'session-0700', 'exercises': 'not a list'},
          },
        ];
        await SyncService.instance.syncNow();
        expect(SyncService.instance.rejectedRows.keys, [
          'workout_sessions/session-0700',
        ]);
        return jsonEncode([
          for (final s
              in HiveService.getAllSessionsRaw()
                ..sort((a, b) => a.id!.compareTo(b.id!)))
            {
              ...s.toJson(),
              'dirty': s.dirty,
              'userId': s.userId,
              'updatedAt': s.updatedAt?.toUtc().toIso8601String(),
            },
        ]);
      }

      final inIsolate = await pulled(1);
      final here = await pulled(1 << 30);
      expect(inIsolate, here);
      expect((jsonDecode(here) as List), hasLength(700));
    });

    test(
      'the daily full pull of workouts compares stamps against a server '
      'that orders by commit, and downloads only what this device lacks',
      () async {
        api.judgesEditTimes = true;
        api.tables['workout_sessions'] = [
          for (var i = 0; i < 600; i++) serverSession(session(i, dirty: false)),
        ];
        // The first full pull against this server is a full download.
        await SyncService.instance.syncNow();
        expect(HiveService.getAllSessionsRaw(), hasLength(600));
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('sync_full_pull_ordered_$owner'), isNotNull);

        // This device lost one workout, and the next full pull is due.
        await Hive.box<WorkoutSession>(
          HiveService.sessionsBox,
        ).delete('session-0123');
        await prefs.setString(
          'training_full_pull_$owner',
          DateTime.now()
              .toUtc()
              .subtract(const Duration(hours: 25))
              .toIso8601String(),
        );
        api.requests.clear();
        await SyncService.instance.syncNow();

        expect(SyncService.instance.status, SyncStatus.synced);
        expect(HiveService.getSessionById('session-0123'), isNotNull);
        final sessionGets = gets('workout_sessions');
        // Stamps only, in pages.
        final stampPages = sessionGets.where(
          (r) => !r.url.queryParameters['select']!.contains('data'),
        );
        expect(stampPages, hasLength(ceilDiv(600, 500)));
        // The one row it lacked, by id, and the ordinary incremental pull.
        final byId = sessionGets.where(
          (r) => r.url.queryParameters['id']?.startsWith('in.') ?? false,
        );
        expect(byId.single.url.queryParameters['id'], 'in.("session-0123")');
        expect(sessionGets, hasLength(stampPages.length + 2));
        final stamp24 = DateTime.parse(
          prefs.getString('training_full_pull_$owner')!,
        );
        expect(DateTime.now().difference(stamp24).inMinutes, lessThan(5));
      },
    );

    test(
      'a full pull the user asks for still downloads every workout',
      () async {
        api.judgesEditTimes = true;
        api.tables['workout_sessions'] = [
          for (var i = 0; i < 30; i++) serverSession(session(i, dirty: false)),
        ];
        await SyncService.instance.syncNow();
        api.served.clear();
        api.requests.clear();
        await SyncService.instance.syncNow(fullReconciliation: true);
        // Every row, and the cursor's own row again in the incremental pass.
        expect(api.served['workout_sessions'], greaterThanOrEqualTo(30));
        expect(
          gets('workout_sessions').first.url.queryParameters['select'],
          contains('data::text'),
        );
      },
    );

    test('every workout is downloaded again in full once a week, which '
        'repairs a copy the daily comparison cannot see is wrong', () async {
      api.judgesEditTimes = true;
      api.tables['workout_sessions'] = [
        for (var i = 0; i < 40; i++) serverSession(session(i, dirty: false)),
      ];
      await SyncService.instance.syncNow();
      final prefs = await SharedPreferences.getInstance();
      const key = 'sync_full_pull_ordered_$owner';
      final first = DateTime.parse(prefs.getString(key)!);

      // Damaged on this device without being marked changed: the stamps
      // still match the server's.
      final damaged = HiveService.getSessionById('session-0007')!;
      await HiveService.putSessionRaw(damaged.copyWith(planName: 'Damaged'));
      Future<void> dailyDue() => prefs.setString(
        'training_full_pull_$owner',
        DateTime.now()
            .toUtc()
            .subtract(const Duration(hours: 25))
            .toIso8601String(),
      );
      List<http.Request> fullDownloads() => [
        for (final r in gets('workout_sessions'))
          if (r.url.queryParameters['select']!.contains('data::text') &&
              (r.url.queryParameters['order'] ?? '').startsWith('id.asc'))
            r,
      ];

      // Within the week: the daily pull compares, and cannot see it.
      await dailyDue();
      api.requests.clear();
      await SyncService.instance.syncNow();
      expect(fullDownloads(), isEmpty);
      expect(HiveService.getSessionById('session-0007')!.planName, 'Damaged');
      expect(DateTime.parse(prefs.getString(key)!), first);

      // A week on: the daily pull is a full download again.
      await dailyDue();
      await prefs.setString(
        key,
        DateTime.now()
            .toUtc()
            .subtract(SyncService.workoutsFullPullEvery)
            .toIso8601String(),
      );
      api.requests.clear();
      await SyncService.instance.syncNow();
      expect(fullDownloads(), isNotEmpty);
      expect(HiveService.getSessionById('session-0007')!.planName, 'Push');
      expect(
        DateTime.now().difference(DateTime.parse(prefs.getString(key)!)),
        lessThan(const Duration(minutes: 5)),
      );

      // The value this branch first stored (a flag) counts as never.
      await dailyDue();
      await prefs.setBool(key, true);
      api.requests.clear();
      await SyncService.instance.syncNow();
      expect(fullDownloads(), isNotEmpty);
      expect(prefs.get(key), isA<String>());
    });

    group('the daily comparison, with stamps finer than a millisecond', () {
      // The server stamps `updated_at` to the microsecond. Hive 2.2.3 stored
      // whole milliseconds, so a row pulled and saved there never equalled the
      // server's stamp; hive_ce keeps the microseconds.
      final micros = DateTime.utc(2026, 3, 1, 10, 0, 0, 123, 456);
      final millis = DateTime.utc(2026, 3, 1, 10, 0, 0, 123);

      Future<SharedPreferences> prefs() => SharedPreferences.getInstance();

      Future<void> dailyDue() async => (await prefs()).setString(
        'training_full_pull_$owner',
        DateTime.now()
            .toUtc()
            .subtract(const Duration(hours: 25))
            .toIso8601String(),
      );

      List<http.Request> byIdDownloads() => [
        for (final r in gets('workout_sessions'))
          if (r.url.queryParameters['id']?.startsWith('in.') ?? false) r,
      ];

      Future<void> pullServerRows(int count) async {
        api.judgesEditTimes = true;
        api.tables['workout_sessions'] = [
          for (var i = 0; i < count; i++)
            serverSession(session(i, dirty: false), updated: micros),
        ];
        await SyncService.instance.syncNow();
        expect(HiveService.getAllSessionsRaw(), hasLength(count));
      }

      /// A daily comparison that ran: stamp pages, and nothing by id.
      void expectComparedAndStable() {
        expect(SyncService.instance.status, SyncStatus.synced);
        final stampPages = gets(
          'workout_sessions',
        ).where((r) => !r.url.queryParameters['select']!.contains('data'));
        expect(stampPages, isNotEmpty, reason: 'the daily comparison ran');
        expect(byIdDownloads(), isEmpty);
      }

      test('stored microseconds survive a restart, so nothing is downloaded '
          'again by id', () async {
        await pullServerRows(20);
        await storage.reopen();
        for (final s in HiveService.getAllSessionsRaw()) {
          expect(
            s.updatedAt!.microsecondsSinceEpoch,
            micros.microsecondsSinceEpoch,
          );
        }

        await dailyDue();
        api.requests.clear();
        await SyncService.instance.syncNow();
        expectComparedAndStable();

        // And on every later day.
        await dailyDue();
        api.requests.clear();
        await SyncService.instance.syncNow();
        expectComparedAndStable();
      });

      test('a copy stored with a millisecond stamp, as Hive 2.2.3 wrote it, '
          'is downloaded once and then stays equal', () async {
        await pullServerRows(20);
        // Three workouts as the old Hive would have saved them: same row,
        // stamp cut to the millisecond.
        const old = ['session-0001', 'session-0005', 'session-0011'];
        for (final id in old) {
          final saved = HiveService.getSessionById(id)!;
          await HiveService.putSessionRaw(
            saved.copyWith(updatedAt: millis, dirty: false),
          );
        }
        await storage.reopen();
        expect(HiveService.getSessionById('session-0001')!.updatedAt, millis);

        await dailyDue();
        api.requests.clear();
        await SyncService.instance.syncNow();
        expect(SyncService.instance.status, SyncStatus.synced);
        final ids = byIdDownloads();
        expect(ids, hasLength(1));
        expect(
          ids.single.url.queryParameters['id'],
          'in.(${old.map((id) => '"$id"').join(',')})',
        );
        for (final id in old) {
          expect(
            HiveService.getSessionById(id)!.updatedAt!.microsecondsSinceEpoch,
            micros.microsecondsSinceEpoch,
          );
        }

        // Stable from here on, across a restart.
        await storage.reopen();
        await dailyDue();
        api.requests.clear();
        await SyncService.instance.syncNow();
        expectComparedAndStable();
      });
    });

    test(
      'a full pull saves a cursor no later than the server clock from '
      'before it, so a row written behind it during the pull still comes',
      () async {
        api.judgesEditTimes = true;
        api.tables['workout_sessions'] = [
          for (var i = 0; i < 600; i++)
            if (i != 3) serverSession(session(i, dirty: false)),
        ];
        var injected = false;
        api.intercept = (request) async {
          final q = request.url.queryParameters;
          // Between the first and second page of the full pull of workouts,
          // another device writes c (behind the page read) and then x (ahead).
          if (!injected &&
              request.method == 'GET' &&
              request.url.path.endsWith('/workout_sessions') &&
              (q['order'] ?? '').startsWith('id.asc') &&
              (q['id']?.startsWith('gt.') ?? false)) {
            injected = true;
            api.tables['workout_sessions']!
              ..add(serverSession(session(3, dirty: false)))
              ..add(serverSession(session(900, dirty: false)));
          }
          return null;
        };
        await SyncService.instance.syncNow();
        expect(injected, isTrue);
        expect(HiveService.getSessionById('session-0900'), isNotNull);
        expect(HiveService.getSessionById('session-0003'), isNotNull);
        final prefs = await SharedPreferences.getInstance();
        expect(prefs.getString('sessions_last_pulled'), isNotNull);
      },
    );
  });

  test('the replica stores none of an array when one row is refused', () async {
    await SyncService.instance.syncNow();
    final w = week();
    final good = serverSession(session(1, weekId: w.id))..remove('server_seq');
    final bad = {
      ...serverSession(session(2, weekId: w.id))..remove('server_seq'),
      'week_number': 0,
    };
    final request =
        http.Request(
            'POST',
            Uri.parse(
              'https://example.supabase.co/rest/v1/workout_sessions?columns=${Uri.encodeQueryComponent(good.keys.map((k) => '"$k"').join(','))}',
            ),
          )
          ..headers['Prefer'] = 'resolution=merge-duplicates'
          ..headers['x-opengym-training-schema'] = '3'
          ..body = jsonEncode([good, bad]);
    final response = await api.handle(request);
    expect(response.statusCode, 400);
    expect(api.tables['workout_sessions'] ?? [], isEmpty);
  });
}

const _day = Duration(days: 1);
