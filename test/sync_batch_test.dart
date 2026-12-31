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

/// Batched uploads and incremental pulls of a large history.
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
    test('many changed workouts go up in batches, not one by one', () async {
      await seedSessions(300);
      await SyncService.instance.syncNow();

      expect(SyncService.instance.status, SyncStatus.synced);
      expect(
        posts('workout_sessions'),
        hasLength(ceilDiv(300, SyncService.uploadBatchRows)),
      );
      expect(api.tables['workout_sessions'], hasLength(300));
      expect(HiveService.getDirtySessions(), isEmpty);
    });

    test('a batch stops at the byte cap, and a workout larger than the cap '
        'goes alone', () async {
      await seedSessions(30);
      // About four workouts fit.
      SyncService.uploadBatchBytes = 4 * 900;
      await SyncService.instance.syncNow();
      expect(HiveService.getDirtySessions(), isEmpty);
      expect(api.tables['workout_sessions'], hasLength(30));
      for (final request in posts('workout_sessions')) {
        expect(
          utf8.encode(request.body).length,
          lessThanOrEqualTo(SyncService.uploadBatchBytes + 100),
        );
      }

      SyncService.uploadBatchBytes = 10;
      await HiveService.putSessionsRaw({
        for (var i = 30; i < 33; i++) session(i).id!: session(i),
      });
      api.requests.clear();
      await SyncService.instance.syncNow();
      expect(posts('workout_sessions'), hasLength(3));
      expect(HiveService.getDirtySessions(), isEmpty);
    });

    test('a workout the server refuses is set aside alone, and the rest '
        'upload', () async {
      await seedSessions(300);
      const bad = 'session-0150';
      api.intercept = (request) async {
        if (request.method == 'POST' &&
            request.url.path.endsWith('/workout_sessions') &&
            request.body.contains('"id":"$bad"')) {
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

      // Once the server takes it, the next sync uploads it alone.
      api.intercept = null;
      api.requests.clear();
      await SyncService.instance.syncNow();
      expect(SyncService.instance.status, SyncStatus.synced);
      expect(posts('workout_sessions'), hasLength(1));
      expect(api.tables['workout_sessions'], hasLength(300));
    });

    test('an outage stops the sync and sets nothing aside', () async {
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
      api.intercept = (request) async {
        // A trigger on one row touches the other: in one statement Postgres
        // refuses the pair, alone each is fine.
        if (request.method == 'POST' &&
            request.url.path.endsWith('/workout_sessions') &&
            request.body.contains('"id":"$first"') &&
            request.body.contains('"id":"$second"')) {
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
    });

    test('an error about the connection, the account or the schema stops the '
        'sync; one about the data is narrowed down to its row', () {
      bool whole(String? code) => SyncService.failsWholeRequest(
        PostgrestException(message: '', code: code),
      );
      for (final code in [
        null,
        'PT426',
        'PGRST000',
        'PGRST301',
        'PGRST204',
        '42703',
        '08006',
        '57P01',
        '401',
        '503',
      ]) {
        expect(whole(code), isTrue, reason: '$code');
      }
      for (final code in [
        '21000',
        '57014',
        '23514',
        '22P02',
        'P0001',
        '42501',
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

    test('each workout of a batch ends as the server judged it', () async {
      api.judgesEditTimes = true;
      // The server holds the account's first sync.
      await SyncService.instance.syncNow();
      final later = stamp.add(const Duration(days: 2));
      final newer = serverSession(session(0), updated: later);
      (newer['data'] as Map)['durationSeconds'] = 999;
      final deleted = serverSession(session(1), updated: later)
        ..['deleted_at'] = later.toIso8601String();
      final older = serverSession(session(2));
      (older['data'] as Map)['futureField'] = 'kept';
      api.tables['workout_sessions'] = [newer, deleted, older];
      await HiveService.putSessionsRaw({
        for (var i = 0; i < 4; i++)
          session(i).id!: session(i, updated: stamp.add(_day)),
      });
      // Only the uploads: no pull before them.
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'sessions_last_pulled',
        '2099-01-01T00:00:00.000000+00:00',
      );
      api.requests.clear();
      await SyncService.instance.syncNow();
      expect(jsonDecode(posts('workout_sessions').first.body), hasLength(4));

      WorkoutSession local(int i) =>
          HiveService.getSessionById(session(i).id!)!;
      Map<String, dynamic> stored(int i) => api.tables['workout_sessions']!
          .singleWhere((r) => r['id'] == session(i).id);
      expect(local(0).durationSeconds, 999);
      expect(local(1).deletedAt, isNotNull);
      expect(stored(1)['deleted_at'], isNotNull);
      final accepted = DateTime.parse(stored(2)['updated_at'] as String);
      expect(accepted.isAfter(stamp), isTrue);
      expect((stored(2)['data'] as Map)['futureField'], 'kept');
      expect(local(3).dirty, isFalse);
      expect(stored(3)['deleted_at'], isNull);
    });
  });

  group('pulls', () {
    test('a sync downloads only the workouts that changed', () async {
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
    });

    test('a page decoded in a background isolate reads the same, and a '
        'workout that cannot be read is held', () async {
      Future<String> pulled(int isolatePageRows) async {
        await storage.close();
        await prepare();
        SyncService.isolatePageRows = isolatePageRows;
        api.judgesEditTimes = true;
        await SyncService.instance.syncNow();
        final w = week();
        api.tables['workout_sessions'] = [
          for (var i = 0; i < 40; i++)
            serverSession(session(i, dirty: false, weekId: w.id)),
          // One the server sends but that cannot be read: held, not fatal.
          {
            ...serverSession(session(40, dirty: false, weekId: w.id)),
            'data': {'id': 'session-0040', 'exercises': 'not a list'},
          },
        ];
        await SyncService.instance.syncNow();
        expect(SyncService.instance.rejectedRows.keys, [
          'workout_sessions/session-0040',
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
      expect((jsonDecode(here) as List), hasLength(40));
    });

    test(
      'a workout this device lost comes back with the daily full pull',
      () async {
        api.judgesEditTimes = true;
        api.tables['workout_sessions'] = [
          for (var i = 0; i < 600; i++) serverSession(session(i, dirty: false)),
        ];
        // The first full pull against this server is a full download.
        await SyncService.instance.syncNow();
        expect(HiveService.getAllSessionsRaw(), hasLength(600));
        final prefs = await SharedPreferences.getInstance();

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
        // By id, the one row it lacked.
        final byId = gets(
          'workout_sessions',
        ).where((r) => r.url.queryParameters['id']?.startsWith('in.') ?? false);
        expect(byId.single.url.queryParameters['id'], 'in.("session-0123")');
      },
    );

    test('the weekly full download repairs a damaged workout', () async {
      api.judgesEditTimes = true;
      api.tables['workout_sessions'] = [
        for (var i = 0; i < 40; i++) serverSession(session(i, dirty: false)),
      ];
      await SyncService.instance.syncNow();
      final prefs = await SharedPreferences.getInstance();
      const key = 'sync_full_pull_ordered_$owner';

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
    });

    test(
      'a workout another device adds during a full pull is not missed',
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
      },
    );
  });
}

const _day = Duration(days: 1);
