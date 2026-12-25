import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/repositories/training_block_repository.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/patient_client.dart';
import 'package:gymapp/services/supabase_service.dart';
import 'package:gymapp/services/sync_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/services/workout_progression_service.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/replica_api.dart';

/// A connection that stops answering in the middle of a sync, against the
/// app's real Supabase options.
void main() {
  final storage = HiveTestHarness();
  final stamp = DateTime.utc(2026, 11, 1);
  final answerWithin = PatientClient.answerWithin;
  late ReplicaApi api;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SyncService.requirePreparedAccount = false;
    PatientClient.answerWithin = const Duration(milliseconds: 300);
    SharedPreferences.setMockInitialValues({});
    api =
        ReplicaApi()
          ..serverSchema = 5
          ..judgesEditTimes = true;
    await SupabaseService.init(
      httpClient: MockClient((request) async {
        if (request.url.path.endsWith('/token')) {
          final user = await api.handle(
            http.Request('GET', Uri(path: '/user')),
          );
          return http.Response(
            '{"access_token":"token","token_type":"bearer","expires_in":3600,'
            '"refresh_token":"refresh","user":${user.body}}',
            200,
            request: request,
          );
        }
        final response = await api.handle(request);
        return http.Response(
          response.body,
          response.statusCode,
          headers: {'content-type': 'application/json', ...response.headers},
          request: request,
        );
      }),
    );
    await SupabaseService.signIn('me@example.com', 'password123');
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
  });
  tearDown(() async {
    api.intercept = null;
    PatientClient.answerWithin = answerWithin;
    await SupabaseService.signOut();
    await Supabase.instance.dispose();
    await storage.close();
  });

  test('Finish goes on once the stalled request is given up on', () async {
    await SyncService.instance.syncNow();
    expect(SyncService.instance.status, SyncStatus.synced);
    final progress =
        TrainingBlockRepository(
          ownerId: () => owner,
        ).progressForPlan(splitId, planId)!;
    final session = WorkoutSession(
      planId: planId,
      planName: 'Push',
      splitId: splitId,
      userId: owner,
      trainingWeekId: progress.activeWeekId,
      weekNumber: 1,
      date: DateTime.now(),
      isCompleted: false,
      startedAt: DateTime.now(),
      timerStartedAt: DateTime.now(),
      durationSeconds: 0,
      exercises: [],
    );
    await HiveService.upsertSession(session);

    final asked = Completer<void>();
    api.intercept = (request) {
      if (!request.url.path.endsWith('/workout_plans')) {
        return Future.value();
      }
      if (!asked.isCompleted) asked.complete();
      return Completer<http.Response?>().future;
    };
    unawaited(SyncService.instance.syncNow());
    await asked.future;
    final result = await WorkoutProgressionService(
      ownerId: () => owner,
    ).complete(session.id!);
    expect(result.session.isCompleted, isTrue);
    expect(HiveService.getSessionById(session.id!)!.isCompleted, isTrue);

    // Nothing is lost by giving up: the next sync sends the workout.
    api.intercept = null;
    await SyncService.instance.syncNow();
    expect(HiveService.getSessionById(session.id!)!.dirty, isFalse);
  }, timeout: const Timeout(Duration(seconds: 15)));
}
