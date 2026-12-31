import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gymapp/models/exercise.dart';
import 'package:gymapp/models/exercise_template.dart';
import 'package:gymapp/models/set.dart' as gym;
import 'package:gymapp/models/set_template.dart';
import 'package:gymapp/models/split.dart' as gym_split;
import 'package:gymapp/models/workout_plan.dart';
import 'package:gymapp/models/workout_session.dart';
import 'package:gymapp/providers/workout_plan_provider.dart';
import 'package:gymapp/providers/workout_session_provider.dart';
import 'package:gymapp/screens/workout_screen.dart';
import 'package:gymapp/services/hive_service.dart';
import 'package:gymapp/services/training_block_migration.dart';
import 'package:gymapp/services/tutorial_preferences.dart';
import 'package:gymapp/services/workout_today.dart';
import 'package:gymapp/theme/app_theme.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'support/hive_test_harness.dart';
import 'support/pump_with_storage.dart';
import 'support/test_fonts.dart';

gym.Set pending(double weight, int reps) =>
    gym.Set(weight: weight, reps: reps, done: false);
gym.Set done(double weight, int reps) =>
    gym.Set(weight: weight, reps: reps, done: true);

/// Today-only changes and performed rows on the workout screen.
void main() {
  setUpAll(() async {
    await loadTestFonts();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      publishableKey: 'test-key',
    );
  });
  final now = DateTime(2026);
  final storage = HiveTestHarness();
  late WorkoutPlan plan;
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await storage.open(includeSplits: true);
    await HiveService.putSplitRaw(
      gym_split.Split(id: 's', name: 'Training', createdAt: now),
    );
    plan = WorkoutPlan(
      id: 'p',
      splitId: 's',
      name: 'Push',
      exercises: [
        ExerciseTemplate(
          name: 'Squat',
          sets: 3,
          setTargets: [
            SetTemplate(reps: 5, weight: 80),
            SetTemplate(reps: 5, weight: 70),
            SetTemplate(reps: 8, weight: 60),
          ],
        ),
      ],
    );
    await HiveService.putPlanRaw(plan);
  });
  void screenTest(String name, Future<void> Function(WidgetTester) body) =>
      testWidgets(name, (tester) async {
        try {
          await body(tester);
        } finally {
          await closeStorageWithFrames(tester, storage.close);
        }
      });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider(create: (_) => WorkoutPlanProvider()),
          ChangeNotifierProvider(create: (_) => WorkoutSessionProvider()),
        ],
        child: MaterialApp(
          theme: buildTheme(const Color(0xFF008D8D), Brightness.light),
          home: WorkoutScreen(plan: plan, planIndex: 0),
        ),
      ),
    );
    await pumpWithStorage(tester);
  }

  /// The active week's id, once the blocks exist.
  Future<String> activeWeek(WidgetTester tester) async =>
      (await tester.runAsync(() async {
        await TrainingBlockMigration().normalize(ownerId: null);
        return HiveService.progressForPlan('s', 'p')!.activeWeekId;
      }))!;

  Future<void> putDraft(
    WidgetTester tester,
    String week,
    List<Exercise> exercises,
  ) => tester.runAsync(
    () => HiveService.putSessionRaw(
      WorkoutSession(
        id: 'draft',
        splitId: 's',
        planId: 'p',
        planName: 'Push',
        trainingWeekId: week,
        date: now,
        isCompleted: false,
        startedAt: now,
        durationSeconds: 60,
        exercises: exercises,
      ),
    ),
  );

  screenTest('undoing a swap can be undone', (tester) async {
    final week = await activeWeek(tester);
    await putDraft(tester, week, [
      Exercise(
        name: 'Leg Press',
        sets: [done(120, 10), pending(120, 10)],
        adjustments: {
          TodayAdjustments.swappedFrom: WorkoutToday.snapshot(
            Exercise(name: 'Squat', sets: [pending(80, 5)]),
          ),
        },
      ),
    ]);
    await open(tester);
    expect(find.text('Swapped in for Squat today'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, 'Undo'));
    await pumpWithStorage(tester);
    await tester.pumpAndSettle();
    expect(find.text('Leg Press'), findsNothing);
    expect(find.text('Squat is back'), findsOneWidget);

    await tester.tap(find.widgetWithText(SnackBarAction, 'Undo'));
    await pumpWithStorage(tester);
    await tester.pumpAndSettle();
    expect(find.text('Leg Press'), findsOneWidget);
    final saved = HiveService.getSessionById('draft')!.exercises.single;
    expect(saved.name, 'Leg Press');
    expect(saved.sets.first.done, isTrue);
    expect(tester.takeException(), isNull);
  });

  screenTest('the button under the sets marks the next waiting set done', (
    tester,
  ) async {
    // The guide's own sample number is not part of this.
    SharedPreferences.setMockInitialValues({
      TutorialPreferences.setDoneGuideKey: false,
    });
    final week = await activeWeek(tester);
    await putDraft(tester, week, [
      Exercise(name: 'Squat', sets: [done(80, 5), pending(70, 5)]),
      Exercise(name: 'Lunge', sets: [pending(20, 10)]),
    ]);
    await open(tester);
    List<bool?> saved(int exercise) =>
        HiveService.getSessionById(
          'draft',
        )!.exercises[exercise].sets.map((set) => set.done).toList();

    final squat = find.byKey(const ValueKey('set-done-button-0'));
    expect(tester.getSemantics(squat).label, 'Mark set 2 done');

    await tester.tap(squat);
    await pumpWithStorage(tester);
    await tester.pumpAndSettle();
    expect(saved(0), [true, true]);
    expect(squat, findsNothing);

    // The set's own number takes it back, and the button returns.
    await tester.tap(find.byKey(const ValueKey('set-done-1')));
    await pumpWithStorage(tester);
    await tester.pumpAndSettle();
    expect(saved(0), [true, false]);
    expect(
      find.descendant(of: squat, matching: find.text('Set 2 done')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });
}
