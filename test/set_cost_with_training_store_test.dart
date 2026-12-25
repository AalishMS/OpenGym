import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/navigation/workout_destination.dart';
import 'package:gymapp/providers/training_block_provider.dart';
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

/// Counts reads of the whole history.
class _Training extends TrainingBlockProvider {
  int reloads = 0;
  _Training() : super(splitIdProvider: () => 'test-split', ownerId: () => null);
  @override
  void reload() {
    reloads++;
    super.reload();
  }
}

/// Logging a set must not read the logged history, with the providers the app
/// itself has: the workout screen shares one training store, and the pages of
/// the split's other plans are built too. `workout_logging_cost_test.dart`
/// checks the same for a screen on its own.
void main() {
  final harness = HiveTestHarness();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({
      TutorialPreferences.setDoneGuideKey: false,
    });
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
  });
  setUp(() => harness.open());

  for (final planCount in [1, 5]) {
    testWidgets('a saved set reads no history, $planCount plan(s)', (
      tester,
    ) async {
      final plans = [
        for (var p = 0; p < planCount; p++)
          WorkoutPlan(
            id: 'plan-$p',
            name: 'Day $p',
            exercises: [ExerciseTemplate(name: 'Bench Press', sets: 2)],
          ),
      ];
      final plan = plans.first;
      Exercise bench(int sets) => Exercise(
        name: 'Bench Press',
        sets: [for (var i = 0; i < sets; i++) gym.Set(weight: 70, reps: 8)],
      );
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
        await harness.prepareTraining(plans);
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
      final training = _Training();
      addTearDown(sessions.dispose);
      addTearDown(training.dispose);
      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<TrainingBlockProvider>.value(
              value: training,
            ),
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
      await tester.pump(const Duration(seconds: 2));
      await pumpWithStorage(tester);
      final read = <({int scans, int reloads})>[];
      for (var added = 1; added <= 3; added++) {
        final scans = HiveService.sessionScans;
        final reloads = training.reloads;
        await tester.tap(find.text('Add set').first);
        await pumpWithStorage(tester);
        await tester.pump(const Duration(seconds: 1));
        await pumpWithStorage(tester);
        read.add((
          scans: HiveService.sessionScans - scans,
          reloads: training.reloads - reloads,
        ));
      }
      final held = training.sessionById['week-6'];
      final saved = HiveService.getSessionById('week-6');
      // A save from elsewhere, such as the timer's notification, still reaches
      // the workout on screen.
      expect(find.text('81'), findsNothing);
      unawaited(
        sessions.upsertSession(
          saved!.copyWith(
            exercises: [
              Exercise(
                name: 'Bench Press',
                sets: [gym.Set(weight: 81, reps: 8)],
              ),
            ],
          ),
        ),
      );
      await pumpWithStorage(tester);
      final shownElsewhere = find.text('81').evaluate().length;
      await closeStorageWithFrames(tester, harness.close);
      // Asserted once storage is closed: failing earlier leaves it open, and the
      // next test waits on it.
      expect(
        read,
        everyElement((scans: 0, reloads: 0)),
        reason: 'saving a draft must not read the history or reload the store',
      );
      expect(saved!.exercises.single.sets, hasLength(5));
      expect(held, same(saved), reason: 'the store holds the saved draft');
      expect(shownElsewhere, 1, reason: 'the open workout shows the change');
    });
  }
}
