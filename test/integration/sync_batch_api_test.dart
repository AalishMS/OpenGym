import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/supabase_service.dart';
import 'package:gymapp/services/sync_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../support/hive_test_harness.dart';

/// The Python API suite seeds this owner in the named, loopback-only database.
/// The JWT below is signed with its public test secret; it is not an app key.
const _owner = '00000000-0000-4000-8000-000000000011';
const _token =
    'eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIwMDAwMDAwMC0wMDAwLTQwMDAtODAwMC0wMDAwMDAwMDAwMTEiLCJyb2xlIjoiYXV0aGVudGljYXRlZCIsImV4cCI6MjA4Mjc1ODQwMH0.h6xn_q7kaQN04XEGjDbvroFjvY5fG1NxWn-9w4a1_cA';

void main() {
  test(
    'the installed SDK uploads a large history in batches through the real '
    'triggers, and a row the server refuses mid-batch is set aside alone',
    () async {
      final storage = HiveTestHarness();
      final native = http.Client();
      final posts = <String, int>{};
      final refused = <String>[];
      SharedPreferences.setMockInitialValues({});
      await storage.open(includeSplits: true);
      await Supabase.initialize(
        url: 'http://127.0.0.1:55440',
        publishableKey: 'isolated-test-key',
        httpClient: MockClient((r) async {
          if (r.url.path.endsWith('/user')) {
            return http.Response(
              jsonEncode({
                'id': _owner,
                'aud': 'authenticated',
                'role': 'authenticated',
                'email': 'test@example.com',
                'created_at': '2026-01-01T00:00:00Z',
                'app_metadata': {},
                'user_metadata': {},
              }),
              200,
              request: r,
            );
          }
          if (r.url.path.startsWith('/rest/v1/')) {
            final target = r.url.replace(
              path: r.url.path.replaceFirst('/rest/v1', ''),
            );
            final request =
                http.Request(r.method, target)
                  ..headers.addAll(r.headers)
                  ..bodyBytes = r.bodyBytes;
            final response = await http.Response.fromStream(
              await native.send(request),
            );
            final table = r.url.pathSegments.last;
            if (r.method == 'POST' && !r.url.path.contains('/rpc/')) {
              posts.update(table, (n) => n + 1, ifAbsent: () => 1);
              if (response.statusCode >= 400) refused.add(response.body);
            }
            return response;
          }
          return http.Response('{}', 200, request: r);
        }),
      );
      try {
        await SupabaseService.auth.getSessionFromUrl(
          Uri.parse(
            'io.opengym.app://callback/#access_token=$_token&refresh_token=local&expires_in=3600&token_type=bearer&type=signup',
          ),
        );
        SyncService.requirePreparedAccount = false;
        await SyncService.instance.syncNow(fullReconciliation: true);
        expect(SyncService.instance.status, SyncStatus.synced);
        final plan = HiveService.getAllPlansRaw().firstWhere(
          (p) =>
              p.deletedAt == null &&
              HiveService.getAllTrainingWeeksRaw().any(
                (w) => w.splitId == p.splitId && w.deletedAt == null,
              ),
        );
        final week = HiveService.getAllTrainingWeeksRaw().firstWhere(
          (w) => w.splitId == plan.splitId && w.deletedAt == null,
        );
        final at = DateTime.now().toUtc().subtract(const Duration(hours: 1));
        WorkoutSession session(String id, int index) => WorkoutSession(
          id: id,
          date: at.add(Duration(seconds: index)),
          planName: plan.name,
          planId: plan.id,
          splitId: week.splitId,
          userId: _owner,
          trainingWeekId: week.id,
          weekNumber: week.number,
          updatedAt: at,
          dirty: true,
          exercises: [
            Exercise(name: 'Bench', sets: [gym.Set(reps: 5, weight: 80)]),
          ],
        );
        const count = 250;
        // The server's id column is a uuid: this one is refused as invalid
        // input (22P02), which fails the statement it is in.
        const bad = 'not-a-uuid';
        final ids = [
          for (var i = 0; i < count; i++)
            i == count ~/ 2 ? bad : const Uuid().v4(),
        ];
        await HiveService.putSessionsRaw({
          for (var i = 0; i < count; i++) ids[i]: session(ids[i], i),
        });
        posts.clear();
        refused.clear();
        await SyncService.instance.syncNow();

        expect(SyncService.instance.rejectedRows.keys, [
          'workout_sessions/$bad',
        ]);
        expect(
          SyncService.instance.rejectedRows['workout_sessions/$bad'],
          startsWith('22'),
        );
        expect(SyncService.instance.status, SyncStatus.notAllSynced);
        expect(HiveService.getDirtySessions().map((s) => s.id), [bad]);
        for (final id in ids.where((id) => id != bad)) {
          expect(HiveService.getSessionById(id)!.dirty, isFalse);
        }
        final client = http.Client();
        final stored = jsonDecode(
          (await client.get(
            Uri.parse(
              'http://127.0.0.1:55440/workout_sessions?select=id&id=in.(${ids.where((id) => id != bad).join(',')})',
            ),
            headers: {
              'Authorization': 'Bearer $_token',
              'x-opengym-training-schema':
                  '${SupabaseService.client.headers['x-opengym-training-schema']}',
            },
          )).body,
        );
        client.close();
        expect(stored, hasLength(count - 1));
        // ceil(250 / 100) batches, plus the halving that found the bad row.
        final batches = (count / SyncService.uploadBatchRows).ceil();
        expect(
          posts['workout_sessions'],
          lessThanOrEqualTo(batches + 2 * 7 + 1),
        );
        expect(refused, isNotEmpty);
      } finally {
        await Supabase.instance.dispose();
        native.close();
        await storage.close();
      }
    },
    skip: !const bool.fromEnvironment('OPENGYM_LOCAL_API_TESTS'),
  );
}
