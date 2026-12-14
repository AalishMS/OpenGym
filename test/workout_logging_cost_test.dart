import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/navigation/workout_destination.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/tutorial_preferences.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:gymapp/utils/training_block_identity.dart';
import 'package:hive_ce/hive_ce.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';

/// The real workout screen, over 2,000 logged workouts: adding sets saves the
/// draft without reading the history again.
void main() {
  final harness = HiveTestHarness();
  setUpAll(() async {
    // The set-done guide is not what these measure, and it moves the log.
    SharedPreferences.setMockInitialValues({
      TutorialPreferences.setDoneGuideKey: false,
    });
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
  });
  setUp(() => harness.open());

  final plan = WorkoutPlan(
    id: 'cost-plan',
    name: 'Push day',
    exercises: [ExerciseTemplate(name: 'Bench Press', sets: 2)],
  );

  Exercise bench(int sets) => Exercise(
    name: 'Bench Press',
    sets: [for (var i = 0; i < sets; i++) gym.Set(weight: 70, reps: 8)],
  );

  testWidgets('adding sets does not read the logged history again', (
    tester,
  ) async {
    await tester.runAsync(() async {
      final box = Hive.box<WorkoutSession>(HiveService.sessionsBox);
      for (final week in [5, 6]) {
        await box.put(
          'week-$week',
          WorkoutSession(
            id: 'week-$week',
            planId: plan.id,
            planName: plan.name,
            date: DateTime(2026, 9, week),
            weekNumber: week,
            isCompleted: week == 5,
            exercises: [bench(2)],
          ),
        );
      }
      await harness.prepareTraining([plan]);
      // A long history of other logged workouts in the same split.
      await HiveService.putSessionsRaw({
        for (var i = 0; i < 2000; i++)
          'old-$i': WorkoutSession(
            id: 'old-$i',
            planName: 'Older workout',
            splitId: plan.splitId,
            date: DateTime(2020).add(Duration(days: i)),
            exercises: [bench(3)],
          ),
      });
    });
    final sessions = WorkoutSessionProvider();
    addTearDown(sessions.dispose);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
          ChangeNotifierProvider.value(value: sessions),
        ],
        child: MaterialApp(
          theme: buildTheme(const Color(0xFF008D8D), Brightness.light),
          home: WorkoutScreen(
            plan: plan,
            planIndex: 0,
            destination: WorkoutDestination.week(
              plan.id!,
              legacyTrainingWeekId(plan.splitId!, 6),
            ),
          ),
        ),
      ),
    );
    await pumpWithStorage(tester);
    expect(find.text('Add set'), findsWidgets);
    final scans = HiveService.sessionScans;
    final reloads = sessions.fullReloads;

    for (var added = 1; added <= 3; added++) {
      await tester.tap(find.text('Add set').first);
      await pumpWithStorage(tester);
      expect(
        HiveService.getSessionById('week-6')!.exercises.first.sets,
        hasLength(2 + added),
      );
    }

    expect(
      HiveService.sessionScans,
      scans,
      reason: 'saving a set must not read the 2,000 logged workouts',
    );
    expect(sessions.fullReloads, reloads);
    expect(sessions.rowUpdates, greaterThanOrEqualTo(3));
    expect(tester.takeException(), isNull);
    await closeStorageWithFrames(tester, harness.close);
  });
}
