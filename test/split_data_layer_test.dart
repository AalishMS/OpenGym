import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/set.dart';
import 'package:gymapp/models/split.dart';
import 'package:gymapp/models/split_preference.dart';
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/services/backup_service.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/utils/split_identity.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/hive_test_harness.dart';

void main() {
  final hiveHarness = HiveTestHarness();

  setUpAll(() async {
    await hiveHarness.open(includeSplits: true);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await HiveService.clearTrainingData();
    SharedPreferences.setMockInitialValues({});
    await Hive.box<WorkoutPlan>(HiveService.plansBox).clear();
    await Hive.box<WorkoutSession>(HiveService.sessionsBox).clear();
    await Hive.box<Split>(HiveService.splitsBox).clear();
    await Hive.box<SplitPreference>(HiveService.splitPreferencesBox).clear();
  });

  tearDownAll(() async {
    await hiveHarness.close();
  });

  test('legacy split assignment preserves existing edit timestamps', () async {
    final original = DateTime.utc(2025, 1, 1);
    await HiveService.putPlanRaw(
      WorkoutPlan(
        id: 'legacy-plan',
        name: 'Push',
        exercises: [],
        updatedAt: original,
      ),
    );
    await HiveService.putSessionRaw(
      WorkoutSession(
        id: 'legacy-session',
        date: original,
        planName: 'Push',
        planId: 'legacy-plan',
        exercises: [],
        updatedAt: original,
      ),
    );
    await HiveService.ensureSplitWorkspace('user-1');
    expect(HiveService.getPlanById('legacy-plan')!.updatedAt, original);
    expect(HiveService.getSessionById('legacy-session')!.updatedAt, original);
  });

  test('legacy rows are assigned to the deterministic My Split', () async {
    const userId = '00000000-0000-0000-0000-000000000001';
    final plan = WorkoutPlan(id: 'plan-1', name: 'Legacy', exercises: []);
    final session = WorkoutSession(
      id: 'session-1',
      planId: plan.id,
      date: DateTime(2026),
      planName: plan.name,
      exercises: [],
    );
    await HiveService.putPlanRaw(plan);
    await HiveService.putSessionRaw(session);

    await HiveService.ensureSplitWorkspace(userId);

    final expected = defaultSplitIdForUser(userId);
    expect(HiveService.getSplits().single.id, expected);
    expect(HiveService.getSplitPreference(userId)?.activeSplitId, expected);
    expect(HiveService.getPlanById(plan.id!)?.splitId, expected);
    expect(HiveService.getSessionById(session.id!)?.splitId, expected);
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('split_scope_backup_plans_$userId'), isNotNull);
    expect(prefs.getString('split_scope_backup_sessions_$userId'), isNotNull);
  });

  test('plans, sessions, and stats cannot cross split boundaries', () async {
    const userId = 'user-1';
    final now = DateTime(2026);
    for (final split in [
      Split(id: 'ppl', name: 'PPL', createdAt: now, userId: userId),
      Split(id: 'ul', name: 'UL', createdAt: now, userId: userId),
    ]) {
      await HiveService.putSplitRaw(split);
    }
    await HiveService.putPlanRaw(
      WorkoutPlan(id: 'p1', splitId: 'ppl', name: 'Push', exercises: []),
    );
    await HiveService.putPlanRaw(
      WorkoutPlan(id: 'p2', splitId: 'ul', name: 'Upper', exercises: []),
    );
    await HiveService.putSessionRaw(_session('s1', 'ppl', 100));
    await HiveService.putSessionRaw(_session('s2', 'ul', 60));

    expect(HiveService.getPlans(splitId: 'ppl').single.name, 'Push');
    expect(HiveService.getSessions(splitId: 'ul').single.id, 's2');
    expect(HiveService.getExercisePR('Bench Press', 'ppl'), 100);
    expect(HiveService.getExercisePR('Bench Press', 'ul'), 60);
  });

  test('deleting a split tombstones only its descendants', () async {
    const userId = 'user-1';
    final now = DateTime(2026);
    await HiveService.putSplitRaw(
      Split(id: 'ppl', name: 'PPL', createdAt: now, userId: userId),
    );
    await HiveService.putSplitRaw(
      Split(id: 'ul', name: 'UL', createdAt: now, userId: userId),
    );
    await HiveService.putSplitPreferenceRaw(
      SplitPreference(userId: userId, activeSplitId: 'ppl'),
    );
    await HiveService.putPlanRaw(
      WorkoutPlan(id: 'p1', splitId: 'ppl', name: 'Push', exercises: []),
    );
    await HiveService.putPlanRaw(
      WorkoutPlan(id: 'p2', splitId: 'ul', name: 'Upper', exercises: []),
    );
    await HiveService.putSessionRaw(_session('s1', 'ppl', 100));
    await HiveService.putSessionRaw(_session('s2', 'ul', 60));

    await HiveService.softDeleteSplit(
      userId: userId,
      splitId: 'ppl',
      replacementSplitId: 'ul',
    );

    expect(HiveService.getSplitPreference(userId)?.activeSplitId, 'ul');
    expect(HiveService.getSplitById('ppl')?.deletedAt, isNotNull);
    expect(HiveService.getPlanById('p1')?.deletedAt, isNotNull);
    expect(HiveService.getSessionById('s1')?.deletedAt, isNotNull);
    expect(HiveService.getPlanById('p2')?.deletedAt, isNull);
    expect(HiveService.getSessionById('s2')?.deletedAt, isNull);
  });

  test('v2 backups with unknown provenance copy into one new split', () {
    const userId = '00000000-0000-0000-0000-000000000002';
    final backup = jsonEncode({
      'version': 2,
      'settings': <String, dynamic>{},
      'workoutPlans': [
        WorkoutPlan(id: 'p1', name: 'Legacy', exercises: []).toJson(),
      ],
      'workoutSessions': [
        WorkoutSession(
          id: 's1',
          planId: 'p1',
          date: DateTime(2026),
          planName: 'Legacy',
          exercises: [],
        ).toJson(),
      ],
    });

    final result = BackupService.importData(backup, userId: userId);

    expect(result.success, isTrue);
    expect(result.splits?.single.name, 'My Split');
    expect(result.activeSplitId, isNot(defaultSplitIdForUser(userId)));
    expect(result.sessions?.single.planId, result.plans?.single.id);
    expect(result.plans?.single.splitId, result.activeSplitId);
    expect(result.sessions?.single.splitId, result.activeSplitId);
  });

  test(
    'v4 copies preserve all split relationships and the active selection',
    () {
      final createdAt = DateTime(2026);
      final splits = [
        Split(id: 'ppl', name: 'PPL', createdAt: createdAt),
        Split(id: 'ul', name: 'UL', createdAt: createdAt),
      ];
      final exported = BackupService.exportData(
        splits: splits,
        activeSplitId: 'ul',
        plans: [
          WorkoutPlan(id: 'p1', splitId: 'ppl', name: 'Push', exercises: []),
          WorkoutPlan(id: 'p2', splitId: 'ul', name: 'Upper', exercises: []),
        ],
        sessions: [_session('s1', 'ul', 60)],
        settings: const {'themeMode': 0},
      );

      final imported = BackupService.importData(
        exported.jsonString,
        userId: 'user-1',
      );

      expect(imported.success, isTrue);
      expect(imported.splits?.map((split) => split.name), ['PPL', 'UL']);
      final copied = imported.splits!;
      expect(imported.activeSplitId, copied.last.id);
      expect(
        imported.plans?.map((plan) => plan.splitId),
        copied.map((s) => s.id),
      );
      expect(imported.sessions?.single.splitId, copied.last.id);
      expect(copied.map((s) => s.id), isNot(contains('ul')));
    },
  );

  test(
    'drafts persist for sync but are excluded from history and stats',
    () async {
      final completed = _session('complete', 'ppl', 80);
      final running = _session('draft', 'ppl', 120).copyWith(
        isCompleted: false,
        startedAt: DateTime(2026, 9, 5, 10),
        timerStartedAt: DateTime(2026, 9, 5, 10),
        durationSeconds: 15,
      );
      await HiveService.putSessionRaw(completed);
      await HiveService.putSessionRaw(running);

      expect(HiveService.getSessions(splitId: 'ppl'), hasLength(2));
      expect(
        HiveService.getCompletedSessions(splitId: 'ppl').single.id,
        'complete',
      );
      expect(HiveService.getExercisePR('Bench Press', 'ppl'), 80);
      expect(HiveService.getRunningSession()?.id, 'draft');
    },
  );
}

WorkoutSession _session(String id, String splitId, double weight) =>
    WorkoutSession(
      id: id,
      splitId: splitId,
      date: DateTime(2026),
      planName: 'Plan',
      exercises: [
        Exercise(name: 'Bench Press', sets: [Set(reps: 5, weight: weight)]),
      ],
    );
