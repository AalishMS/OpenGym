import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/workout_controller.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/services/hive_service.dart';

import 'support/hive_test_harness.dart';

/// The session provider's list is kept a row at a time, so a structure change
/// that tombstones workouts must reload it however the change ends.
void main() {
  final harness = HiveTestHarness();
  final plan = WorkoutPlan(
    id: 'reload-plan',
    name: 'Push day',
    exercises: [ExerciseTemplate(name: 'Bench Press', sets: 1)],
  );

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
  });
  setUp(() async {
    await harness.open();
    final box = Hive.box<WorkoutSession>(HiveService.sessionsBox);
    for (final week in [1, 2]) {
      await box.put(
        'week-$week',
        WorkoutSession(
          id: 'week-$week',
          planId: plan.id,
          planName: plan.name,
          date: DateTime(2026, 9, week),
          weekNumber: week,
          exercises: [
            Exercise(name: 'Bench Press', sets: [gym.Set(weight: 60, reps: 5)]),
          ],
        ),
      );
    }
    await harness.prepareTraining([plan]);
  });
  tearDown(() => harness.close());

  WorkoutController controllerFor(WorkoutSessionProvider sessions) =>
      WorkoutController(
        plan: HiveService.getAllPlansRaw().single,
        sessions: () => sessions,
        showMessage: (_) {},
        confirmPauseOther: (_) async => false,
      );

  test(
    'a write that fails after tombstoning still refreshes the list',
    () async {
      final sessions = WorkoutSessionProvider();
      addTearDown(sessions.dispose);
      final controller = controllerFor(sessions);
      addTearDown(controller.dispose);
      expect(sessions.sessions.map((s) => s.id), contains('week-2'));

      await expectLater(
        controller.structureMutation(() async {
          // As removeWeek does: tombstone the week's logs, then a later step
          // (the progress write) throws.
          await HiveService.softDeleteSession('week-2');
          throw StateError('progress write failed');
        }),
        throwsStateError,
      );

      expect(sessions.sessions.map((s) => s.id), isNot(contains('week-2')));
      expect(sessions.sessions.map((s) => s.id), contains('week-1'));
    },
  );

  test('a change that finishes after the screen closed still refreshes the '
      'list', () async {
    final sessions = WorkoutSessionProvider();
    addTearDown(sessions.dispose);
    final controller = controllerFor(sessions);
    final release = Completer<void>();

    final pending = controller.structureMutation(() async {
      await HiveService.softDeleteSession('week-2');
      await release.future;
    });
    await Future<void>.delayed(Duration.zero);
    controller.dispose();
    release.complete();
    await pending;

    expect(sessions.sessions.map((s) => s.id), isNot(contains('week-2')));
  });
}
